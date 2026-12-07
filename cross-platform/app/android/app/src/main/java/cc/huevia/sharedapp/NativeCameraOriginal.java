package cc.huevia.sharedapp;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.ExifInterface;
import cc.huevia.album.PhotoEditStore;
import cc.huevia.album.RawDeveloper;
import cc.huevia.library.SharedJson;
import cc.huevia.shared.SharedRawAppearance;
import cc.huevia.shared.SharedRuntime;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.Map;
import java.util.function.BooleanSupplier;

/** The largest camera JPEG is kept byte-for-byte. No sensor render, fit, LUT or recompression. */
final class NativeCameraOriginal {
    private NativeCameraOriginal() {}
    static File source(SharedRuntime runtime,File raw,BooleanSupplier cancel)throws IOException {
        check(cancel);String sourceSha=runtime.sourceIdentity(raw.getPath(),true);
        File directory=directory(runtime,"camera-originals"),target=new File(directory,sourceSha+"-v1.jpg"),receipt=new File(directory,sourceSha+"-v1.json");
        safe(target);safe(receipt);
        if(target.isFile()&&receipt.isFile()) {
            try{
                Map<String,Object> record=SharedJson.object(read(receipt));
                String jpegSha=(String)record.get("jpegSha");
                if(sourceSha.equals(record.get("sourceSha"))&&SharedRawAppearance.MODEL.equals(record.get("model"))
                        &&jpegSha!=null&&jpegSha.equals(PhotoEditStore.hashFile(target))) {
                    runtime.validateSource(raw.getPath(),sourceSha);check(cancel);register(runtime,jpegSha,cancel);return target;
                }
            }catch(IOException|RuntimeException invalid){/* Rebuild only our disposable cache. */}
        }
        RawDeveloper.Info info=RawDeveloper.inspect(raw);
        byte[] bytes=NativeRawThumbnail.embeddedJpeg(raw.getPath(),new NativeRawThumbnail.Callbacks(cancel));check(cancel);
        if(bytes==null||bytes.length<4)throw new IOException("此 RAW 没有可用的内嵌机内 JPEG，无法保持相册效果。可选择 RAW 重新显影。");
        BitmapFactory.Options bounds=new BitmapFactory.Options();bounds.inJustDecodeBounds=true;BitmapFactory.decodeByteArray(bytes,0,bytes.length,bounds);
        if(!"image/jpeg".equals(bounds.outMimeType))throw new IOException("内嵌机内图像不是有效 JPEG。");
        SharedRawAppearance.complete(info.width,info.height,bounds.outWidth,bounds.outHeight);
        File temporary=File.createTempFile("camera-original-",".part",directory);
        try{
            try(FileOutputStream out=new FileOutputStream(temporary)){out.write(bytes);out.getFD().sync();}
            // Preserve the embedded ICC/EXIF. If orientation is absent, supply the
            // RAW orientation without touching the JPEG compressed image data.
            ExifInterface metadata=new ExifInterface(temporary.getPath());
            if(metadata.getAttribute(ExifInterface.TAG_ORIENTATION)==null&&info.exifOrientation>=2&&info.exifOrientation<=8){
                metadata.setAttribute(ExifInterface.TAG_ORIENTATION,String.valueOf(info.exifOrientation));metadata.saveAttributes();
            }
            String jpegSha=PhotoEditStore.hashFile(temporary);
            check(cancel);runtime.validateSource(raw.getPath(),sourceSha);
            Files.move(temporary.toPath(),target.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
            write(receipt,SharedJson.encode(SharedRuntime.map("model",SharedRawAppearance.MODEL,"sourceSha",sourceSha,"jpegSha",jpegSha)),cancel);
            register(runtime,jpegSha,cancel);check(cancel);return target;
        }finally{Files.deleteIfExists(temporary.toPath());}
    }
    static boolean registered(SharedRuntime runtime,String sourceSha,BooleanSupplier cancel)throws IOException {
        check(cancel);if(sourceSha==null||!sourceSha.matches("[a-f0-9]{64}"))return false;
        File parent=new File(runtime.root(),"camera-jpeg-index");safe(parent);if(!parent.isDirectory())return false;
        File marker=new File(parent,sourceSha+".txt");safe(marker);
        return marker.isFile()&&SharedRawAppearance.MODEL.equals(read(marker));
    }
    static void copy(File source,File target,BooleanSupplier cancel)throws IOException {
        try(InputStream in=new FileInputStream(source);FileOutputStream out=new FileOutputStream(target)) {
            byte[] buffer=new byte[128*1024];for(int n;(n=in.read(buffer))>=0;){check(cancel);out.write(buffer,0,n);}out.getFD().sync();
        }
        check(cancel);
    }
    private static void register(SharedRuntime runtime,String jpegSha,BooleanSupplier cancel)throws IOException {
        File marker=new File(directory(runtime,"camera-jpeg-index"),jpegSha+".txt");safe(marker);
        if(!marker.isFile()||!SharedRawAppearance.MODEL.equals(read(marker)))write(marker,SharedRawAppearance.MODEL,cancel);
    }
    private static File directory(SharedRuntime runtime,String name)throws IOException {
        File file=new File(runtime.root(),name);safe(file);if(!file.isDirectory()&&!file.mkdir())throw new IOException("无法创建机内效果缓存。");return file;
    }
    private static void safe(File file)throws IOException{if(Files.isSymbolicLink(file.toPath())||!file.getCanonicalFile().equals(file.getAbsoluteFile()))throw new IOException("机内效果缓存路径无效。");}
    private static String read(File file)throws IOException{if(file.length()>4096)throw new IOException("机内效果记录无效。");return new String(Files.readAllBytes(file.toPath()),StandardCharsets.UTF_8);}
    private static void write(File target,String text,BooleanSupplier cancel)throws IOException {
        safe(target);File temporary=File.createTempFile("camera-record-",".part",target.getParentFile());
        try{try(FileOutputStream out=new FileOutputStream(temporary)){out.write(text.getBytes(StandardCharsets.UTF_8));out.getFD().sync();}check(cancel);Files.move(temporary.toPath(),target.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);}
        finally{Files.deleteIfExists(temporary.toPath());}
    }
    static void check(BooleanSupplier cancel)throws InterruptedIOException{if(Thread.currentThread().isInterrupted()||cancel.getAsBoolean())throw new InterruptedIOException("机内效果读取已取消。");}
}
