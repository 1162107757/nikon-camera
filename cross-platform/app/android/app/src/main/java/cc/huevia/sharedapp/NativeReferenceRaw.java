package cc.huevia.sharedapp;

import android.graphics.*;
import cc.huevia.album.*;
import cc.huevia.library.SharedJson;
import cc.huevia.shared.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.function.*;

/** A display carrier bound to immutable RAW sensor data, not a JPEG editing source. */
final class NativeReferenceRaw {
    private static final Object LOCK=new Object();
    private static final LinkedHashMap<String,String> VERIFIED=new LinkedHashMap<>(8,.75f,true);
    private static native void prepare(String raw,String cache,NativeRawThumbnail.Callbacks callbacks)throws IOException;
    private static native void apply(String cache,Bitmap calibration,Bitmap output,int referenceWidth,int referenceHeight,int[] controls,NativeRawThumbnail.Callbacks callbacks)throws IOException;
    final SharedRuntime runtime;final File raw;final String sha;final BooleanSupplier cancel;
    private NativeReferenceRaw(SharedRuntime runtime,File raw,String sha,BooleanSupplier cancel){this.runtime=runtime;this.raw=raw;this.sha=sha;this.cancel=cancel;}
    static NativeReferenceRaw resolve(SharedRuntime runtime,String proxySha,BooleanSupplier cancel)throws IOException {
        String json=SharedReferenceRaw.lookup(runtime.root(),proxySha,cancel);if(json.isEmpty())return null;
        Map<String,Object> link=SharedJson.object(json);return new NativeReferenceRaw(runtime,runtime.privateFile((String)link.get("raw")),(String)link.get("rawSha"),cancel);
    }
    private File cache()throws IOException {
        synchronized(LOCK){
            NativeCameraOriginal.check(cancel);File dir=new File(runtime.root(),"reference-raw-workspaces");
            if(!dir.getCanonicalFile().equals(dir)||Files.isSymbolicLink(dir.toPath())||!dir.isDirectory()&&!dir.mkdirs())throw new IOException("RAW 工作目录不可用。");
            File cache=new File(dir,sha+"-v1.h16"),receipt=new File(dir,sha+"-v1.json");
            if(Files.isSymbolicLink(cache.toPath())||Files.isSymbolicLink(receipt.toPath()))throw new IOException("RAW 工作图路径无效。");
            if(cache.isFile()&&receipt.isFile()&&receipt.length()<8192){
                Map<String,Object> data=SharedJson.object(new String(Files.readAllBytes(receipt.toPath()),StandardCharsets.UTF_8));
                String signature=cache.length()+":"+cache.lastModified(),expected=(String)data.get("sha256");
                if(sha.equals(data.get("rawSha"))&&SharedReferenceRaw.MODEL.equals(data.get("model"))&&expected!=null&&expected.matches("[a-f0-9]{64}")
                    &&cache.length()>=72&&cache.length()<=480000072L&&
                    (signature.equals(VERIFIED.get(cache.getPath()+":"+expected))||expected.equals(PhotoEditStore.hashFile(cache)))){
                    VERIFIED.put(cache.getPath()+":"+expected,signature);while(VERIFIED.size()>8)VERIFIED.remove(VERIFIED.keySet().iterator().next());NativeCameraOriginal.check(cancel);return cache;
                }
            }
            RawDeveloper.Info info=RawDeveloper.inspect(raw);long required=(long)info.width*info.height*8+64L*1024*1024;
            if(dir.getUsableSpace()>0&&dir.getUsableSpace()<required)throw new IOException("存储空间不足，无法建立高精度 RAW 工作图。原始 NEF 已保留。");
            File temp=File.createTempFile("sensor-",".part",dir),record=File.createTempFile("receipt-",".part",dir);
            try{
                prepare(raw.getPath(),temp.getPath(),new NativeRawThumbnail.Callbacks(cancel));NativeCameraOriginal.check(cancel);
                if(!sha.equals(PhotoEditStore.hashFile(raw)))throw new IOException("RAW 原图发生变化。");
                String hash=PhotoEditStore.hashFile(temp);String json=SharedJson.encode(SharedRuntime.map("model",SharedReferenceRaw.MODEL,"rawSha",sha,"sha256",hash));
                Files.write(record.toPath(),json.getBytes(StandardCharsets.UTF_8));
                Files.move(temp.toPath(),cache.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
                Files.move(record.toPath(),receipt.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
                VERIFIED.put(cache.getPath()+":"+hash,cache.length()+":"+cache.lastModified());return cache;
            }finally{Files.deleteIfExists(temp.toPath());Files.deleteIfExists(record.toPath());}
        }
    }
    void render(File displayReference,Bitmap pixels,PhotoEditStore.Draft draft)throws IOException {
        synchronized(LOCK){renderLocked(displayReference,pixels,draft);}
    }
    private void renderLocked(File displayReference,Bitmap pixels,PhotoEditStore.Draft draft)throws IOException {
        if(!SharedReferenceRaw.active(draft))return;File cache=cache();
        Bitmap calibration=null;
        try{
            BitmapFactory.Options bounds=new BitmapFactory.Options();bounds.inJustDecodeBounds=true;BitmapFactory.decodeFile(displayReference.getPath(),bounds);
            BitmapFactory.Options options=new BitmapFactory.Options();options.inSampleSize=1;options.inScaled=false;options.inPreferredConfig=Bitmap.Config.ARGB_8888;options.inPreferredColorSpace=ColorSpace.get(ColorSpace.Named.SRGB);
            // Fixed calibration decode for previews, detail and exports alike.
            while(Math.max(bounds.outWidth,bounds.outHeight)/options.inSampleSize>768)options.inSampleSize*=2;
            calibration=BitmapFactory.decodeFile(displayReference.getPath(),options);if(calibration==null)throw new IOException("无法读取 RAW 的机内显示基准。");
            apply(cache.getPath(),calibration,pixels,bounds.outWidth,bounds.outHeight,SharedReferenceRaw.controls(draft),new NativeRawThumbnail.Callbacks(cancel));
            NativeCameraOriginal.check(cancel);runtime.validateSource(raw.getPath(),sha);
            trim(cache);
        }catch(OutOfMemoryError memory){throw new IOException("RAW 处理内存不足，原始 NEF 已保留。",memory);}
        finally{if(calibration!=null)calibration.recycle();}
    }
    private static void trim(File current)throws IOException {
        File dir=current.getParentFile(),receipt=new File(dir,current.getName().replace(".h16",".json"));receipt.setLastModified(System.currentTimeMillis());
        File[] files=dir.listFiles((d,name)->name.matches("[a-f0-9]{64}-v1\\.h16"));if(files==null)return;
        Arrays.sort(files,Comparator.comparingLong(f->new File(dir,f.getName().replace(".h16",".json")).lastModified()));
        long bytes=0;int count=0;for(File f:files)if(!Files.isSymbolicLink(f.toPath())){bytes+=f.length();count++;}
        for(File f:files){if(bytes<=1024L*1024*1024&&count<=4)break;if(f.equals(current)||Files.isSymbolicLink(f.toPath()))continue;
            long size=f.length();if(Files.deleteIfExists(f.toPath())){bytes-=size;count--;File meta=new File(dir,f.getName().replace(".h16",".json"));if(!Files.isSymbolicLink(meta.toPath()))Files.deleteIfExists(meta.toPath());}
        }
    }
}
