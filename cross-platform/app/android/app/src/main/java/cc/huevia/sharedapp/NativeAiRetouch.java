package cc.huevia.sharedapp;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ColorSpace;
import android.graphics.ImageDecoder;
import android.media.ExifInterface;
import android.os.Build;

import cc.huevia.album.PhotoComposition;
import cc.huevia.album.PhotoEditStore;
import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PhotoGeometry;
import cc.huevia.shared.SharedRuntime;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.util.Map;
import java.util.function.BooleanSupplier;
import java.util.function.DoubleConsumer;

/** Only locally rendered or re-encoded pixels leave the private preview workspace. */
final class NativeAiRetouch {
    private static final long MAX_BYTES = 16L * 1024 * 1024;
    private static final int MAX_EDGE = 8192;
    private NativeAiRetouch() {}

    static String request(Context context, SharedRuntime runtime, String operation, Map<String,Object> p,
                          File source, boolean raw, BooleanSupplier cancel, DoubleConsumer progress) throws IOException {
        String owner = SharedRuntime.text(p,"owner",64);
        String expected = SharedRuntime.text(p,"expectedSourceSha",64);
        String token = SharedRuntime.text(p,"token",32);
        if (!token.matches("[a-f0-9]{32}") || !expected.matches("[a-f0-9]{64}"))
            throw new IOException("照片校验信息缺失，请重新打开照片。");
        check(cancel);
        runtime.guardOwner(owner);
        runtime.validateSource(source.getPath(),expected);
        File previews = directory(runtime,"previews");
        File jpeg = new File(previews,"ai-"+token+".jpg");
        if (operation.equals("media.aiSave"))
            return save(runtime,source,owner,expected,p,jpeg,cancel);
        boolean render = operation.equals("media.aiRender");
        int edge = render ? SharedRuntime.integer(p,"maxEdge",0) : MAX_EDGE;
        if (render && edge != 1280 && edge != 2048) throw new IOException("不支持的 AI 预览尺寸。");
        if (!jpeg.createNewFile()) throw new IOException("照片预览已存在，请重试。");
        boolean complete = false;
        try {
            BitmapFactory.Options bounds;
            if (render) {
                PhotoEditStore.Draft frozen = freeze(runtime,source,owner,expected,p);
                NativeReferenceRaw reference = NativeReferenceRaw.resolve(runtime,expected,cancel);
                File pixels = raw ? NativeCameraOriginal.source(runtime,source,cancel) : source;
                bounds = NativeRaster.renderForAi(context,pixels,jpeg,frozen,edge,cancel,progress,reference);
                if (jpeg.length()<12 || jpeg.length()>MAX_BYTES) throw new IOException("AI 图像无效或超过 16 MB。");
                checkSize(bounds.outWidth,bounds.outHeight);
            } else {
                File input = runtime.privateFile(new File(previews,"ai-"+token+".input").getPath());
                decodeAndClean(input,jpeg,cancel);
                bounds = inspect(jpeg,true);
            }
            check(cancel);
            if (Math.max(bounds.outWidth,bounds.outHeight)>edge) throw new IOException("AI 照片尺寸超过限制。");
            String digest = PhotoEditStore.hashFile(jpeg);
            runtime.guardOwner(owner);
            runtime.validateSource(source.getPath(),expected);
            check(cancel);
            String result = SharedJson.encode(SharedRuntime.map("width",bounds.outWidth,"height",bounds.outHeight,
                    "bytes",jpeg.length(),"sha256",digest,"sourceSha",expected,"path",jpeg.getPath()));
            complete = true;
            return result;
        } finally {
            if (!complete) Files.deleteIfExists(jpeg.toPath());
        }
    }

    private static PhotoEditStore.Draft freeze(SharedRuntime runtime, File source, String owner, String expected,
                                               Map<String,Object> p) throws IOException {
        PhotoEditStore.Draft draft = runtime.reviewView(source.getPath(),owner,SharedJson.encode(SharedRuntime.object(p.get("recipe"))));
        if (!expected.equals(draft.sourceSha)) throw new IOException("原图已变化，请重新打开。");
        return draft;
    }

    private static String save(SharedRuntime runtime, File source, String owner, String expected, Map<String,Object> p,
                               File jpeg, BooleanSupplier cancel) throws IOException {
        PhotoEditStore.Draft frozen = freeze(runtime,source,owner,expected,p);
        File preview = runtime.privateFile(jpeg.getPath());
        String digest = SharedRuntime.text(p,"generatedSha",64);
        if (!digest.matches("[a-f0-9]{64}")) throw new IOException("生成结果校验信息缺失。");
        File export = File.createTempFile("ai-copy-",".jpg",directory(runtime,"exports"));
        try {
            if (preview.length()<4 || preview.length()>MAX_BYTES) throw new IOException("生成结果已变化。");
            Files.copy(preview.toPath(),export.toPath(),java.nio.file.StandardCopyOption.REPLACE_EXISTING);
            if (!digest.equals(PhotoEditStore.hashFile(export))) throw new IOException("生成结果已变化，请重新生成。");
            check(cancel);
            BitmapFactory.Options info = inspect(export,true);
            int w = info.outWidth, h = info.outHeight;
            String details = SharedJson.encode(SharedRuntime.map("width",w,"height",h,
                    "model","ai-image-v1:"+digest,"exportSpec","ai-jpeg-v1:"+w+"x"+h+":q95:no-exif"));
            return runtime.commitVersion(source.getPath(),owner,frozen,export.getPath(),details,cancel);
        } finally {
            Files.deleteIfExists(export.toPath());
        }
    }

    private static File directory(SharedRuntime runtime,String name) throws IOException {
        File dir = new File(runtime.root(),name);
        if (!dir.equals(dir.getCanonicalFile()) || Files.isSymbolicLink(dir.toPath()) ||
                (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()))
            throw new IOException("照片临时目录不可用。");
        return dir;
    }

    private static BitmapFactory.Options inspect(File file, boolean jpegOnly) throws IOException {
        if (file.length()<12 || file.length()>MAX_BYTES) throw new IOException("AI 图像无效或超过 16 MB。");
        BitmapFactory.Options options = new BitmapFactory.Options();
        options.inJustDecodeBounds = true;
        BitmapFactory.decodeFile(file.getPath(),options);
        String type = options.outMimeType;
        if (!"image/jpeg".equals(type) && (jpegOnly || !("image/png".equals(type) || "image/webp".equals(type))))
            throw new IOException("请使用 JPEG、PNG 或 WebP 格式的生成结果。");
        checkSize(options.outWidth,options.outHeight);
        return options;
    }

    private static void checkSize(int w,int h) throws IOException {
        if (w<1 || h<1 || w>MAX_EDGE || h>MAX_EDGE || (long)w*h>16_777_216)
            throw new IOException("生成图片尺寸无效或过大，请降低模型输出分辨率。");
    }

    private static void decodeAndClean(File input, File output, BooleanSupplier cancel) throws IOException {
        Bitmap image = null;
        try {
            BitmapFactory.Options shape = inspect(input,false);
            check(cancel);
            if (Build.VERSION.SDK_INT>=28) {
                image = ImageDecoder.decodeBitmap(ImageDecoder.createSource(input), (decoder,info,source)->{
                    int w = info.getSize().getWidth(), h = info.getSize().getHeight();
                    if ((long)w*h>16_777_216 || w>MAX_EDGE || h>MAX_EDGE || info.isAnimated())
                        throw new IllegalArgumentException("不支持的生成图片。");
                    decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
                    decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB));
                    decoder.setOnPartialImageListener(error->false);
                });
            } else {
                // Legacy BitmapFactory accepts a partial stream. Check its closing marker first.
                try (RandomAccessFile data = new RandomAccessFile(input,"r")) {
                    boolean valid;
                    if ("image/jpeg".equals(shape.outMimeType)) {
                        data.seek(input.length()-2); valid = data.readUnsignedShort()==0xffd9;
                    } else if ("image/png".equals(shape.outMimeType)) {
                        data.seek(input.length()-8); valid = data.readLong()==0x49454e44ae426082L;
                    } else {
                        data.seek(4); valid = Integer.reverseBytes(data.readInt())==input.length()-8;
                    }
                    if (!valid) throw new IOException("生成结果不完整，请重试。");
                }
                shape.inJustDecodeBounds = false;
                shape.inPreferredConfig = Bitmap.Config.ARGB_8888;
                shape.inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB);
                image = BitmapFactory.decodeFile(input.getPath(),shape);
                if (image==null) throw new IOException("生成结果无法解码。");
                if ("image/jpeg".equals(shape.outMimeType)) {
                    int orientation = new ExifInterface(input.getPath()).getAttributeInt(ExifInterface.TAG_ORIENTATION,1);
                    if (orientation>=2 && orientation<=8) {
                        Bitmap upright = PhotoComposition.apply(image,PhotoGeometry.NONE,orientation);
                        if (upright!=image) image.recycle();
                        image = upright;
                    }
                }
            }
            check(cancel);
            checkSize(image.getWidth(),image.getHeight());
            if (image.hasAlpha()) {
                Bitmap flat = Bitmap.createBitmap(image.getWidth(),image.getHeight(),Bitmap.Config.ARGB_8888);
                Canvas canvas = new Canvas(flat);
                canvas.drawColor(Color.WHITE);
                canvas.drawBitmap(image,0,0,null);
                image.recycle();
                image = flat;
            }
            try (FileOutputStream out = new FileOutputStream(output)) {
                if (!image.compress(Bitmap.CompressFormat.JPEG,95,out)) throw new IOException("生成结果无法保存。");
            }
        } catch (IllegalArgumentException malformed) {
            throw new IOException("生成结果无法解码，请检查模型输出。",malformed);
        } catch (OutOfMemoryError exhausted) {
            throw new IOException("图像内存不足，请降低生成分辨率。",exhausted);
        } finally {
            if (image!=null) image.recycle();
        }
    }

    private static void check(BooleanSupplier cancel) throws IOException {
        if (cancel.getAsBoolean() || Thread.currentThread().isInterrupted())
            throw new InterruptedIOException("AI 修图已取消。");
    }
}
