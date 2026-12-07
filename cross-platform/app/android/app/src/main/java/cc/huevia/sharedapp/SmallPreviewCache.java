package cc.huevia.sharedapp;

import android.graphics.Bitmap;
import java.io.File;
import java.io.IOException;
import java.util.LinkedHashMap;

/** Unmodified sampled pixels only. Every effect receives its own mutable copy. */
final class SmallPreviewCache {
    private static final LinkedHashMap<String,Bitmap> IMAGES=new LinkedHashMap<>(8,.75f,true);
    private static long bytes;
    private SmallPreviewCache(){}

    static String key(File source,int edge)throws IOException {
        if(edge<1||edge>256)return null;
        return source.getCanonicalPath()+"\0"+source.length()+"-"+source.lastModified()+"-"+edge;
    }
    static synchronized Bitmap read(String key) {
        Bitmap image=key==null?null:IMAGES.get(key);
        return image==null?null:image.copy(Bitmap.Config.ARGB_8888,true);
    }
    static void remember(String key,File source,int edge,Bitmap image)throws IOException {
        if(key==null||!key.equals(key(source,edge))||image.getWidth()>257||image.getHeight()>257)return;
        Bitmap unmodified=image.copy(Bitmap.Config.ARGB_8888,false);
        if(unmodified==null)return;
        synchronized(SmallPreviewCache.class){
            Bitmap old=IMAGES.put(key,unmodified);
            if(old!=null){bytes-=old.getAllocationByteCount();old.recycle();}
            bytes+=unmodified.getAllocationByteCount();
            while(IMAGES.size()>4||bytes>2L*1024*1024){
                String expired=IMAGES.keySet().iterator().next();Bitmap removed=IMAGES.remove(expired);
                bytes-=removed.getAllocationByteCount();removed.recycle();
            }
        }
    }
}
