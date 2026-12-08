package cc.huevia.sharedapp;

import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.provider.OpenableColumns;
import cc.huevia.library.SharedJson;
import cc.huevia.shared.SharedImport;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;

/** Owns URI grants immediately; never shares the camera's serial transport queue. */
final class NativeOpenFiles {
    private final Context context;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final AtomicBoolean closed=new AtomicBoolean();
    private final ThreadPoolExecutor worker=new ThreadPoolExecutor(1,1,30,TimeUnit.SECONDS,new ArrayBlockingQueue<>(8));
    private final ArrayDeque<Map<String,Object>> pending=new ArrayDeque<>();
    private MethodChannel channel;
    NativeOpenFiles(Context context){this.context=context.getApplicationContext();}
    void bind(BinaryMessenger messenger){
        channel=new MethodChannel(messenger,"cc.huevia/open-files");
        channel.setMethodCallHandler((call,reply)->{
            if(!call.method.equals("take")){reply.notImplemented();return;}
            Map<String,Object> batch=pending.peekFirst();
            // Encoding is synchronous. Keep the receipt if encoding/delivery throws.
            reply.success(batch);
            if(batch!=null)pending.removeFirst();
        });
    }
    void receive(Intent intent){
        if(intent==null||closed.get())return;
        String action=intent.getAction();
        if(!Intent.ACTION_VIEW.equals(action)&&!Intent.ACTION_SEND.equals(action)&&!Intent.ACTION_SEND_MULTIPLE.equals(action))return;
        LinkedHashSet<Uri> urls=new LinkedHashSet<>();
        try{
            if(Intent.ACTION_VIEW.equals(action)&&intent.getData()!=null)urls.add(intent.getData());
            else if(Intent.ACTION_SEND.equals(action)){
                Uri uri=intent.getParcelableExtra(Intent.EXTRA_STREAM);if(uri!=null)urls.add(uri);
            }else if(Intent.ACTION_SEND_MULTIPLE.equals(action)){
                ArrayList<Uri> values=intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);if(values!=null)urls.addAll(values);
            }
            ClipData clips=intent.getClipData();
            if(clips!=null)for(int i=0;i<clips.getItemCount()&&urls.size()<=32;i++){
                Uri uri=clips.getItemAt(i).getUri();if(uri!=null)urls.add(uri);
            }
        }catch(RuntimeException invalid){enqueue(Collections.singletonList(error("无法读取外部文件，请从原软件重新选择打开方式。")));return;}
        if(urls.isEmpty())return;
        if(urls.size()>32){enqueue(Collections.singletonList(error("一次最多打开 32 个文件。")));return;}
        try{worker.execute(()->{
            ArrayList<Map<String,Object>> items=new ArrayList<>();
            for(Uri uri:urls){
                if(closed.get())return;
                try{items.add(copy(uri));}catch(Exception failure){items.add(error("文件打开失败："+(failure.getMessage()==null?"请重新选择文件。":failure.getMessage())));}
            }
            enqueue(items);
        });}catch(RejectedExecutionException busy){enqueue(Collections.singletonList(error("待打开文件较多，请稍后重试。")));}
    }
    private Map<String,Object> copy(Uri uri)throws Exception{
        if(!"content".equals(uri.getScheme())&&!"file".equals(uri.getScheme()))throw new IOException("请选择本地照片或预设文件。");
        String name=null;long declared=-1;
        if("content".equals(uri.getScheme())){
            try(Cursor cursor=context.getContentResolver().query(uri,new String[]{OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE},null,null,null)){
                if(cursor!=null&&cursor.moveToFirst()){
                    int n=cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME),s=cursor.getColumnIndex(OpenableColumns.SIZE);
                    if(n>=0)name=cursor.getString(n);if(s>=0&&!cursor.isNull(s))declared=cursor.getLong(s);
                }
            }
        }else{
            File file=new File(uri.getPath()).getCanonicalFile();
            String storage=android.os.Environment.getExternalStorageDirectory().getCanonicalPath()+File.separator;
            if(!file.getPath().startsWith(storage)&&!file.getPath().startsWith("/storage/"))throw new IOException("请选择共享存储中的文件。");
            name=file.getName();declared=file.length();
        }
        if(name==null||name.trim().isEmpty())name=uri.getLastPathSegment();
        if(name==null||name.trim().isEmpty())throw new IOException("无法确认文件名称。");
        String extension=name.substring(name.lastIndexOf('.')+1).toLowerCase(Locale.ROOT);
        boolean preset=Arrays.asList("ncp","np2","np3").contains(extension);
        if(declared>(preset?1024L*1024:1024L*1024*1024))throw new IOException("文件大小超出允许范围。");
        InputStream input=context.getContentResolver().openInputStream(uri);
        if(input==null)throw new IOException("文件不可读或访问权限已失效。");
        String root=new File(context.getFilesDir(),"huevia-shared").getCanonicalPath();
        Map<String,Object> receipt=SharedJson.object(SharedImport.copy(input,name,preset,root,closed::get));
        // The strict JSON parser uses BigDecimal, which StandardMessageCodec
        // rejects. File size is an exact, bounded integer on the channel.
        Object bytes=receipt.get("bytes");
        long size;
        if(bytes instanceof java.math.BigDecimal)size=((java.math.BigDecimal)bytes).longValueExact();
        else if(bytes instanceof Integer||bytes instanceof Long)size=((Number)bytes).longValue();
        else throw new IOException("无法确认文件大小。");
        receipt.put("bytes",size);
        receipt.put("kind",preset?"preset":"photo");return receipt;
    }
    private static Map<String,Object> error(String message){return new LinkedHashMap<>(Collections.singletonMap("error",message));}
    private void enqueue(List<Map<String,Object>> items){main.post(()->{
        if(closed.get())return;
        Map<String,Object> batch=new LinkedHashMap<>();batch.put("id",UUID.randomUUID().toString());batch.put("items",items);pending.addLast(batch);
        if(channel!=null)channel.invokeMethod("available",null);
    });}
    void close(){closed.set(true);worker.shutdownNow();}
}
