package cc.huevia.sharedapp;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Intent;
import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ColorSpace;
import android.graphics.ImageDecoder;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.media.ExifInterface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.OperationCanceledException;
import android.os.ParcelFileDescriptor;
import android.os.ext.SdkExtensions;
import android.provider.MediaStore;
import android.print.PageRange;
import android.print.PrintAttributes;
import android.print.PrintDocumentAdapter;
import android.print.PrintDocumentInfo;
import android.print.PrintManager;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.BufferedOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.ref.WeakReference;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Executor;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Pattern;
import java.util.function.Consumer;

final class NativePhotoPrint implements MethodChannel.MethodCallHandler {
    static final int PICK_REQUEST = 49332;

    private static final long CACHE_AGE = TimeUnit.HOURS.toMillis(24);
    private static final int MAX_EDGE = 3508;
    private static final int MAX_PIXELS = 8_000_000;
    private static final String IMAGE_FAILURE = "无法读取所选照片，请重新选择后重试。";
    private static final String PRINT_FAILURE = "无法准备打印文件，请重新选择照片重试。";
    private static final Pattern PHONE_IMAGE = Pattern.compile("content://media/(?:external|external_primary)/images/media/[0-9]+");
    private static final Executor FILE_WORKER = Executors.newSingleThreadExecutor(r -> new Thread(r, "HueviaPhotoPrint"));
    private static final Map<File, Integer> ACTIVE_BATCHES = new HashMap<>();

    private final WeakReference<Activity> host;
    private final ContentResolver resolver;
    private final File originals;
    private final File cache;
    private final Context application;
    private final SharedPreferences layoutPreferences;
    private MethodChannel channel;
    private final Handler main = new Handler(Looper.getMainLooper());
    private MethodChannel.Result pickReply;
    private boolean preparingSelection;

    NativePhotoPrint(Activity activity) {
        host = new WeakReference<>(activity);
        application = activity.getApplicationContext();
        layoutPreferences = application.getSharedPreferences("photo-print-layout-v1", Context.MODE_PRIVATE);
        resolver = activity.getApplicationContext().getContentResolver();
        originals = new File(activity.getFilesDir(), "huevia-shared");
        cache = new File(activity.getCacheDir(), "photo-print");
    }

    void bindChannel(MethodChannel channel) { this.channel = channel; }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result reply) {
        switch (call.method) {
            case "lastPrintLayout":
                PrintLayoutState last=lastLayout();reply.success(last==null?null:last.description());
                return;
            case "previewLayout":
                previewLayout(call,reply);
                return;
            case "pickPhotos":
                pickPhotos(reply);
                return;
            case "preparePhotos":
                preparePhotos(call, reply);
                return;
            case "printPhotos":
                printPhotos(call, reply);
                return;
            default:
                reply.notImplemented();
        }
    }

    @SuppressWarnings("deprecation")
    private void pickPhotos(MethodChannel.Result reply) {
        if (pickReply != null) {
            reply.error("PRINT_PICK_ACTIVE", "请先完成当前选片。", null);
            return;
        }
        Activity activity = availableHost();
        if (activity == null) {
            reply.error("PRINT_NOT_AVAILABLE", "无法打开系统相册，请返回后重试。", null);
            return;
        }
        pickReply = reply;
        try {
            int photoPickerExtension = Build.VERSION.SDK_INT >= 30 ? SdkExtensions.getExtensionVersion(30) : 0;
            if (Build.VERSION.SDK_INT >= 33 || photoPickerExtension >= 2) {
                Intent intent = new Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*")
                        .putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MediaStore.getPickImagesMaxLimit())
                        .putExtra(Intent.EXTRA_LOCAL_ONLY, true);
                if (Build.VERSION.SDK_INT >= 35 || photoPickerExtension >= 12) {
                    intent.putExtra(MediaStore.EXTRA_PICK_IMAGES_IN_ORDER, true);
                }
                try {
                    activity.startActivityForResult(intent, PICK_REQUEST);
                    return;
                } catch (android.content.ActivityNotFoundException unavailable) {
                    // The system document picker also grants access only to the selected images.
                }
            }
            Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("image/*")
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            activity.startActivityForResult(intent, PICK_REQUEST);
        } catch (RuntimeException unavailable) {
            pickReply = null;
            reply.error("PRINT_PICK_UNAVAILABLE", "无法打开系统相册，请稍后重试。", null);
        }
    }

    void onPickerResult(int result, Intent data) {
        MethodChannel.Result reply = pickReply;
        if (reply == null || preparingSelection) return;
        if (result != Activity.RESULT_OK || data == null) {
            pickReply = null;
            reply.success(Collections.emptyList());
            return;
        }
        preparingSelection = true;
        List<Uri> sources = new ArrayList<>();
        if (data.getClipData() != null) {
            for (int i = 0; i < data.getClipData().getItemCount(); i++) {
                Uri uri = data.getClipData().getItemAt(i).getUri();
                if (uri != null) sources.add(uri);
            }
        } else if (data.getData() != null) {
            sources.add(data.getData());
        }
        FILE_WORKER.execute(() -> {
            try {
                for (Uri source : sources) {
                    if (!ContentResolver.SCHEME_CONTENT.equals(source.getScheme())) {
                        throw new IOException("Not a selected image");
                    }
                }
                List<String> paths = cacheSelection(sources);
                main.post(() -> {
                    if (pickReply != reply) return;
                    preparingSelection = false;
                    pickReply = null;
                    reply.success(paths);
                });
            } catch (IOException | RuntimeException | OutOfMemoryError failure) {
                main.post(() -> {
                    if (pickReply != reply) return;
                    preparingSelection = false;
                    pickReply = null;
                    reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
                });
            }
        });
    }

    private void preparePhotos(MethodCall call, MethodChannel.Result reply) {
        if (!(call.arguments instanceof Map)) {
            reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
            return;
        }
        Map<?, ?> args = (Map<?, ?>) call.arguments;
        Object requested = args.get("sources"), kind = args.get("phone");
        if (!(requested instanceof List) || !(kind instanceof Boolean)) {
            reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
            return;
        }
        List<?> values = new ArrayList<>((List<?>) requested);
        boolean phone = (Boolean) kind;
        FILE_WORKER.execute(() -> {
            try {
                List<Uri> sources = new ArrayList<>(values.size());
                File originalsRoot = originals.getCanonicalFile();
                File cacheRoot = cache.getParentFile().getCanonicalFile();
                for (Object value : values) {
                    if (!(value instanceof String)) throw new IOException("Invalid print image");
                    String path = (String) value;
                    if (phone) {
                        if (!PHONE_IMAGE.matcher(path).matches()) throw new IOException("Invalid MediaStore image");
                        // Opening the item through MediaStore rechecks the system's current grant.
                        sources.add(Uri.parse(path));
                    } else {
                        sources.add(Uri.fromFile(ownedPhoto(path, originalsRoot, cacheRoot)));
                    }
                }
                List<String> paths = cacheSelection(sources);
                main.post(() -> reply.success(paths));
            } catch (IOException | RuntimeException | OutOfMemoryError failure) {
                main.post(() -> reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null));
            }
        });
    }

    private static File ownedPhoto(String path, File originalsRoot, File cacheRoot) throws IOException {
        File source = new File(path);
        if (!source.isAbsolute()) throw new IOException("Invalid local photo path");
        File canonical = source.getCanonicalFile();
        if ((!canonical.toPath().startsWith(originalsRoot.toPath()) && !canonical.toPath().startsWith(cacheRoot.toPath()))
                || !canonical.isFile()) {
            throw new IOException("Photo is outside the app library");
        }
        return canonical;
    }

    void closePicker() {
        channel = null;
        MethodChannel.Result reply = pickReply;
        pickReply = null;
        preparingSelection = false;
        if (reply != null) reply.success(Collections.emptyList());
    }

    private Activity availableHost() {
        Activity activity = host.get();
        return activity == null || activity.isFinishing() || activity.isDestroyed() ? null : activity;
    }

    private List<String> cacheSelection(List<Uri> sources) throws IOException {
        if (sources.isEmpty()) return Collections.emptyList();
        File root = cache.getCanonicalFile();
        Files.createDirectories(root.toPath());
        cleanCache(root);
        File batch = Files.createTempDirectory(root.toPath(), "batch-").toFile();
        boolean ready = false;
        try {
            List<String> paths = new ArrayList<>(sources.size());
            for (int i = 0; i < sources.size(); i++) {
                File target = new File(batch, (i + 1) + ".jpg");
                cachePhoto(sources.get(i), target);
                paths.add(target.getAbsolutePath());
            }
            batch.setLastModified(System.currentTimeMillis());
            ready = true;
            return paths;
        } finally {
            if (!ready) deleteBatch(batch);
        }
    }

    private void cachePhoto(Uri uri, File target) throws IOException {
        Bitmap decoded;
        int orientation = ExifInterface.ORIENTATION_NORMAL;
        if (Build.VERSION.SDK_INT >= 28) {
            ImageDecoder.Source source = ContentResolver.SCHEME_FILE.equals(uri.getScheme())
                    ? ImageDecoder.createSource(new File(uri.getPath()))
                    : ImageDecoder.createSource(resolver, uri);
            decoded = ImageDecoder.decodeBitmap(source, (decoder, info, ignored) -> {
                int width = info.getSize().getWidth();
                int height = info.getSize().getHeight();
                double scale = limitScale(width, height);
                decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
                decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB));
                if (scale < 1) decoder.setTargetSize(targetSize(width, scale), targetSize(height, scale));
            });
        } else {
            BitmapFactory.Options bounds = new BitmapFactory.Options();
            bounds.inJustDecodeBounds = true;
            try (InputStream input = openImage(uri)) {
                BitmapFactory.decodeStream(input, null, bounds);
            }
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw new IOException("Invalid image");
            BitmapFactory.Options options = new BitmapFactory.Options();
            options.inPreferredConfig = Bitmap.Config.ARGB_8888;
            options.inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB);
            double scale = limitScale(bounds.outWidth, bounds.outHeight);
            options.inSampleSize = 1;
            while (1.0 / options.inSampleSize > scale) options.inSampleSize *= 2;
            try (InputStream input = openImage(uri)) {
                orientation = new ExifInterface(input)
                        .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL);
            } catch (IOException noOrientation) {
                // Formats without an EXIF header still print at their decoded orientation.
            }
            try (InputStream input = openImage(uri)) {
                decoded = BitmapFactory.decodeStream(input, null, options);
            }
        }
        if (decoded == null) throw new IOException("Undecodable image");
        Bitmap prepared = decoded;
        try {
            prepared = makeUprightOpaque(decoded, orientation);
            try (OutputStream output = new BufferedOutputStream(Files.newOutputStream(target.toPath()))) {
                if (!prepared.compress(Bitmap.CompressFormat.JPEG, 96, output)) {
                    throw new IOException("Unable to prepare printable image");
                }
            }
        } finally {
            if (prepared != decoded) prepared.recycle();
            decoded.recycle();
        }
    }

    private InputStream openImage(Uri uri) throws IOException {
        InputStream input = resolver.openInputStream(uri);
        if (input == null) throw new IOException("Selected image is unavailable");
        return input;
    }

    private static double limitScale(int width, int height) {
        return Math.min(1d, Math.min((double) MAX_EDGE / Math.max(width, height),
                Math.sqrt((double) MAX_PIXELS / ((double) width * height))));
    }

    private static int targetSize(int original, double scale) {
        return Math.max(1, (int) Math.floor(original * scale));
    }

    private static Bitmap makeUprightOpaque(Bitmap source, int orientation) {
        int width = source.getWidth(), height = source.getHeight();
        Matrix rotation = new Matrix();
        switch (orientation) {
            case ExifInterface.ORIENTATION_FLIP_HORIZONTAL:
                rotation.setScale(-1, 1);
                break;
            case ExifInterface.ORIENTATION_ROTATE_180:
                rotation.setRotate(180);
                break;
            case ExifInterface.ORIENTATION_FLIP_VERTICAL:
                rotation.setScale(1, -1);
                break;
            case ExifInterface.ORIENTATION_TRANSPOSE:
                rotation.setRotate(90);
                rotation.postScale(-1, 1);
                break;
            case ExifInterface.ORIENTATION_ROTATE_90:
                rotation.setRotate(90);
                break;
            case ExifInterface.ORIENTATION_TRANSVERSE:
                rotation.setRotate(270);
                rotation.postScale(-1, 1);
                break;
            case ExifInterface.ORIENTATION_ROTATE_270:
                rotation.setRotate(270);
                break;
            default:
                if (!source.hasAlpha()) return source;
        }
        android.graphics.RectF rect = new android.graphics.RectF(0, 0, width, height);
        rotation.mapRect(rect);
        rotation.postTranslate(-rect.left, -rect.top);
        Bitmap oriented = Bitmap.createBitmap(Math.round(rect.width()), Math.round(rect.height()), Bitmap.Config.ARGB_8888);
        oriented.setHasAlpha(false);
        Canvas canvas = new Canvas(oriented);
        canvas.drawColor(Color.WHITE);
        canvas.drawBitmap(source, rotation, new Paint(Paint.FILTER_BITMAP_FLAG));
        return oriented;
    }

    private PrintLayoutState lastLayout() {
        try {
            return new PrintLayoutState(layoutPreferences.getString("label", "系统纸张"),
                    layoutPreferences.getInt("width", 0), layoutPreferences.getInt("height", 0),
                    layoutPreferences.getInt("left", 0), layoutPreferences.getInt("top", 0),
                    layoutPreferences.getInt("right", 0), layoutPreferences.getInt("bottom", 0));
        } catch (IllegalArgumentException | ClassCastException invalid) { return null; }
    }

    private void rememberLayout(PrintAttributes attributes, String requestId) {
        PrintAttributes.MediaSize media = attributes.getMediaSize();
        PrintAttributes.Margins margins = attributes.getMinMargins();
        if (media == null || margins == null) return;
        final PrintLayoutState state;
        try {
            state = new PrintLayoutState(media.getLabel(application.getPackageManager()),
                    media.getWidthMils(), media.getHeightMils(), margins.getLeftMils(),
                    margins.getTopMils(), margins.getRightMils(), margins.getBottomMils());
        } catch (IllegalArgumentException invalid) { return; }
        layoutPreferences.edit().putString("label", state.label)
                .putInt("width", state.width).putInt("height", state.height)
                .putInt("left", state.left).putInt("top", state.top)
                .putInt("right", state.right).putInt("bottom", state.bottom).apply();
        main.post(() -> {
            if (channel == null || requestId.isEmpty()) return;
            Map<String, Object> event = new HashMap<>();
            event.put("requestId", requestId);
            event.put("layout", state.description());
            channel.invokeMethod("printLayoutChanged", event);
        });
    }

    private void previewLayout(MethodCall call, MethodChannel.Result reply) {
        if (!(call.arguments instanceof Map)) {
            reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
            return;
        }
        Map<?, ?> args = (Map<?, ?>) call.arguments;
        FILE_WORKER.execute(() -> {
            try {
                Object path = args.get("path");
                if (!(path instanceof String)) throw new IOException("Invalid image path");
                File file = new File((String) path).getCanonicalFile();
                File parent = file.getParentFile();
                if (parent == null || !cache.getCanonicalFile().equals(parent.getParentFile())
                        || !parent.getName().startsWith("batch-") || !file.isFile()) {
                    throw new IOException("Missing print image");
                }
                BitmapFactory.Options info = new BitmapFactory.Options();
                info.inJustDecodeBounds = true;
                BitmapFactory.decodeFile(file.getPath(), info);
                if (info.outWidth <= 0 || info.outHeight <= 0) throw new IOException("Invalid image");
                PrintAttributes.MediaSize requested = defaultMediaSize(args.get("paper"), Boolean.TRUE.equals(args.get("landscape")));
                PrintLayoutState last = lastLayout();
                boolean known = last != null && last.matches(requested);
                PrintLayoutState state = known ? last : new PrintLayoutState("所选纸张", requested.getWidthMils(), requested.getHeightMils(), 0, 0, 0, 0);
                PhotoPrintPdf.Paper paper = state.paper();
                boolean centerOnPaper = Boolean.TRUE.equals(args.get("centerOnPaper"));
                boolean fill = Boolean.TRUE.equals(args.get("fill"));
                if (centerOnPaper && !fill && !paper.canCenterOnPaper()) {
                    main.post(() -> reply.error("PRINT_CENTER_UNAVAILABLE", "当前打印机边距无法整张纸居中，请改用可打印区域居中。", null));
                    return;
                }
                PhotoPrintPdf.Placement image = paper.place(info.outWidth, info.outHeight, fill, centerOnPaper);
                Map<String, Object> plan = state.description();
                plan.put("marginsKnown", known);
                plan.put("paperWidth", paper.width); plan.put("paperHeight", paper.height);
                plan.put("contentLeft", paper.left); plan.put("contentTop", paper.top);
                plan.put("contentWidth", paper.printWidth); plan.put("contentHeight", paper.printHeight);
                plan.put("imageLeft", image.x); plan.put("imageTop", paper.height - image.y - image.height);
                plan.put("imageWidth", image.width); plan.put("imageHeight", image.height);
                main.post(() -> reply.success(plan));
            } catch (IOException | RuntimeException failure) {
                main.post(() -> reply.error("PRINT_PREVIEW_UNAVAILABLE", "无法准备打印预览，请重新选择照片。", null));
            }
        });
    }

    private static final class PrintLayoutState {
        final String label;
        final int width, height, left, top, right, bottom;
        PrintLayoutState(String label, int width, int height, int left, int top, int right, int bottom) {
            this.label = label == null || label.isEmpty() ? "系统纸张" : label;
            this.width = width; this.height = height; this.left = left; this.top = top;
            this.right = right; this.bottom = bottom;
            if (width > 200000 || height > 200000 || !paper().isPrintable()) throw new IllegalArgumentException("Invalid paper");
        }
        PhotoPrintPdf.Paper paper() { return new PhotoPrintPdf.Paper(width, height, left, top, right, bottom); }
        PrintAttributes.MediaSize media() { return new PrintAttributes.MediaSize("HUEVIA_SYSTEM_PAPER", label, width, height); }
        boolean matches(PrintAttributes.MediaSize media) {
            return Math.abs(width - media.getWidthMils()) <= 40 && Math.abs(height - media.getHeightMils()) <= 40;
        }
        Map<String, Object> description() {
            Map<String, Object> result = new HashMap<>();
            int shortEdge = Math.min(width, height), longEdge = Math.max(width, height);
            String preset = "printer";
            if (Math.abs(shortEdge - 8268) <= 40 && Math.abs(longEdge - 11693) <= 40) preset = "a4";
            else if (Math.abs(shortEdge - 3504) <= 40 && Math.abs(longEdge - 5000) <= 40) preset = "photo5";
            else if (Math.abs(shortEdge - 4000) <= 40 && Math.abs(longEdge - 6000) <= 40) preset = "photo6";
            else if (Math.abs(shortEdge - 5000) <= 40 && Math.abs(longEdge - 7000) <= 40) preset = "photo7";
            result.put("paper", preset); result.put("landscape", width > height);
            result.put("label", label); result.put("widthMils", width); result.put("heightMils", height);
            return result;
        }
    }

    private void printPhotos(MethodCall call, MethodChannel.Result reply) {
        if (!(call.arguments instanceof Map)) {
            reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
            return;
        }
        Map<?, ?> arguments = (Map<?, ?>) call.arguments;
        Object raw = arguments.get("paths");
        if (!(raw instanceof List) || ((List<?>) raw).isEmpty()) {
            reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
            return;
        }
        List<File> files = new ArrayList<>();
        Set<File> batches = new HashSet<>();
        try {
            File root = cache.getCanonicalFile();
            synchronized (ACTIVE_BATCHES) {
                for (Object value : (List<?>) raw) {
                    if (!(value instanceof String)) throw new IOException("Invalid print image path");
                    File file = new File((String) value).getCanonicalFile();
                    File parent = file.getParentFile();
                    if (parent == null || !root.equals(parent.getParentFile())
                            || !parent.getName().startsWith("batch-") || !file.isFile()) {
                        throw new IOException("Missing print image");
                    }
                    files.add(file);
                    batches.add(parent);
                }
                for (File batch : batches) ACTIVE_BATCHES.put(batch, ACTIVE_BATCHES.getOrDefault(batch, 0) + 1);
            }
        } catch (IOException | SecurityException unavailable) {
            reply.error("PRINT_IMAGE_UNAVAILABLE", IMAGE_FAILURE, null);
            return;
        }
        boolean fill = Boolean.TRUE.equals(arguments.get("fill"));
        boolean centerOnPaper = Boolean.TRUE.equals(arguments.get("centerOnPaper"));
        String requestId=arguments.get("requestId") instanceof String?(String)arguments.get("requestId"):"";
        if(requestId.length()>128)requestId="";
        final String token=requestId;
        PhotoDocument document = new PhotoDocument(files, batches, fill, centerOnPaper, attributes -> rememberLayout(attributes,token));
        boolean handedOff = false;
        try {
            Activity activity = availableHost();
            PrintManager manager = activity == null ? null : activity.getSystemService(PrintManager.class);
            if (manager != null) {
                PrintAttributes defaults = new PrintAttributes.Builder()
                        .setMediaSize(defaultMediaSize(arguments.get("paper"), Boolean.TRUE.equals(arguments.get("landscape"))))
                        .setColorMode(PrintAttributes.COLOR_MODE_COLOR).build();
                handedOff = manager.print("Huevia 照片", document, defaults) != null;
            }
        } catch (RuntimeException unavailable) {
            // Some Android editions omit or disable their system printing service.
        } finally {
            if (!handedOff) document.release();
        }
        if (handedOff) reply.success("opened");
        else reply.error("PRINT_NOT_AVAILABLE", "无法打开系统打印，请检查手机设置中的打印服务。", null);
    }

    private PrintAttributes.MediaSize defaultMediaSize(Object requested, boolean landscape) {
        String paper = requested instanceof String ? (String) requested : "a4";
        PrintAttributes.MediaSize size;
        switch (paper) {
            case "printer":
                PrintLayoutState last=lastLayout();size=last==null?PrintAttributes.MediaSize.ISO_A4:last.media();
                break;
            case "photo5":
                size = Build.VERSION.SDK_INT >= 31 ? PrintAttributes.MediaSize.JPN_OE_PHOTO_L
                        : new PrintAttributes.MediaSize("HUEVIA_PHOTO_L", "5 寸（89 × 127 毫米）", 3504, 5000);
                break;
            case "photo6":
                size = PrintAttributes.MediaSize.NA_INDEX_4X6;
                break;
            case "photo7":
                size = new PrintAttributes.MediaSize("HUEVIA_PHOTO_5X7", "7 寸（5 × 7 英寸）", 5000, 7000);
                break;
            default:
                size = PrintAttributes.MediaSize.ISO_A4;
        }
        return landscape ? size.asLandscape() : size.asPortrait();
    }

    private static void cleanCache(File root) {
        File[] children = root.listFiles();
        if (children == null) return;
        long cutoff = System.currentTimeMillis() - CACHE_AGE;
        synchronized (ACTIVE_BATCHES) {
            for (File child : children) {
                if (child.getName().startsWith("batch-") && child.isDirectory()
                        && child.lastModified() < cutoff && !ACTIVE_BATCHES.containsKey(child)) deleteBatch(child);
            }
        }
    }

    private static void deleteBatch(File batch) {
        File[] files = batch.listFiles();
        if (files != null) for (File file : files) file.delete();
        batch.delete();
    }

    private static void releaseBatches(Set<File> batches) {
        synchronized (ACTIVE_BATCHES) {
            for (File batch : batches) {
                int count = ACTIVE_BATCHES.getOrDefault(batch, 0);
                if (count > 1) ACTIVE_BATCHES.put(batch, count - 1);
                else ACTIVE_BATCHES.remove(batch);
                batch.setLastModified(System.currentTimeMillis());
            }
        }
    }

    private static final class PhotoDocument extends PrintDocumentAdapter {
        private final List<File> sources;
        private final Set<File> batches;
        private final boolean fill;
        private final boolean centerOnPaper;
        private final AtomicBoolean released = new AtomicBoolean();
        private PhotoPrintPdf.Paper paper;
        private final Consumer<PrintAttributes> layoutChanged;

        PhotoDocument(List<File> sources, Set<File> batches, boolean fill, boolean centerOnPaper, Consumer<PrintAttributes> layoutChanged) {
            this.sources = sources;
            this.batches = batches;
            this.fill = fill;
            this.centerOnPaper = centerOnPaper;
            this.layoutChanged = layoutChanged;
        }

        @Override public void onLayout(PrintAttributes oldAttributes, PrintAttributes attributes,
                                       CancellationSignal cancellation, LayoutResultCallback callback, Bundle extras) {
            if (cancellation.isCanceled()) {
                callback.onLayoutCancelled();
                return;
            }
            PrintAttributes.MediaSize size = attributes.getMediaSize();
            PrintAttributes.Margins margins = attributes.getMinMargins();
            if (size == null || margins == null) {
                callback.onLayoutFailed("所选打印机没有提供纸张尺寸。");
                return;
            }
            paper = new PhotoPrintPdf.Paper(size.getWidthMils(), size.getHeightMils(),
                    margins.getLeftMils(), margins.getTopMils(), margins.getRightMils(), margins.getBottomMils());
            if (!paper.isPrintable()) {
                callback.onLayoutFailed("所选纸张没有可打印的区域。");
                return;
            }
            layoutChanged.accept(attributes);
            if (centerOnPaper && !fill && !paper.canCenterOnPaper()) {
                callback.onLayoutFailed("当前打印机边距无法整张纸居中，请改用可打印区域居中。");
                return;
            }
            PrintDocumentInfo info = new PrintDocumentInfo.Builder("Huevia 照片.pdf")
                    .setContentType(PrintDocumentInfo.CONTENT_TYPE_PHOTO)
                    .setPageCount(sources.size()).build();
            callback.onLayoutFinished(info, !attributes.equals(oldAttributes));
        }

        @Override public void onWrite(PageRange[] requests, ParcelFileDescriptor destination,
                                      CancellationSignal cancellation, WriteResultCallback callback) {
            PhotoPrintPdf.Paper currentPaper = paper;
            BitSet selected = new BitSet(sources.size());
            for (PageRange request : requests) {
                int end = Math.min(request.getEnd(), sources.size() - 1);
                if (request.getStart() <= end) selected.set(request.getStart(), end + 1);
            }
            FILE_WORKER.execute(() -> {
                try (OutputStream output = new BufferedOutputStream(new ParcelFileDescriptor.AutoCloseOutputStream(destination))) {
                    cancellation.throwIfCanceled();
                    if (currentPaper == null || selected.isEmpty()) throw new IOException("No printable pages");
                    PhotoPrintPdf pdf = new PhotoPrintPdf(output, currentPaper, selected.cardinality());
                    for (int page = selected.nextSetBit(0); page >= 0; page = selected.nextSetBit(page + 1)) {
                        cancellation.throwIfCanceled();
                        File file = sources.get(page);
                        BitmapFactory.Options info = new BitmapFactory.Options();
                        info.inJustDecodeBounds = true;
                        BitmapFactory.decodeFile(file.getPath(), info);
                        if (info.outWidth <= 0 || info.outHeight <= 0) throw new IOException("Print photo is unavailable");
                        pdf.writePhoto(file, info.outWidth, info.outHeight, fill, centerOnPaper, cancellation::throwIfCanceled);
                    }
                    cancellation.throwIfCanceled();
                    pdf.finish();
                } catch (OperationCanceledException canceled) {
                    callback.onWriteCancelled();
                    return;
                } catch (IOException | RuntimeException | OutOfMemoryError failure) {
                    if (cancellation.isCanceled()) callback.onWriteCancelled();
                    else callback.onWriteFailed(PRINT_FAILURE);
                    return;
                }
                if (cancellation.isCanceled()) {
                    callback.onWriteCancelled();
                    return;
                }
                List<PageRange> written = new ArrayList<>();
                for (int first = selected.nextSetBit(0); first >= 0; ) {
                    int next = selected.nextClearBit(first);
                    written.add(new PageRange(first, next - 1));
                    first = selected.nextSetBit(next);
                }
                callback.onWriteFinished(written.toArray(new PageRange[0]));
            });
        }

        @Override public void onFinish() {
            release();
        }

        private void release() {
            if (released.compareAndSet(false, true)) releaseBatches(batches);
        }
    }
}
