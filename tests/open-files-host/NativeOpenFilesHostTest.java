package cc.huevia.sharedapp;
import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import io.flutter.plugin.common.*;
import java.io.*;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;

/** Exercises the real receiver/copy code. Android/grant dispatch and Flutter
 * messenger are host doubles; this is not a device resolver test. */
public final class NativeOpenFilesHostTest {
 static int checks;
 static void yes(boolean value){checks++;if(!value)throw new AssertionError("Open files check "+checks);}
 static final class Document {String name;byte[] bytes;long size;boolean closed;int maximumRead,opens;Document(String name,byte[] bytes){this.name=name;this.bytes=bytes;size=bytes.length;}}
 static final class Resolver extends ContentResolver {
  final Map<Uri,Document> docs=new HashMap<>();
  Uri add(String id,String name,byte[] bytes){Uri uri=Uri.parse("content://test.documents/"+id);docs.put(uri,new Document(name,bytes));return uri;}
  public Cursor query(Uri uri,String[] columns,String where,String[] args,String order){Document doc=docs.get(uri);return new Cursor(){public boolean moveToFirst(){return doc!=null;}public int getColumnIndex(String column){return column.equals("_display_name")?0:1;}public String getString(int i){return doc.name;}public boolean isNull(int i){return false;}public long getLong(int i){return doc.size;}public void close(){}};}
  public InputStream openInputStream(Uri uri)throws IOException {Document doc=docs.get(uri);if(doc==null)throw new IOException("权限已失效");doc.opens++;return new ByteArrayInputStream(doc.bytes){public synchronized int read(byte[] b,int offset,int length){doc.maximumRead=Math.max(doc.maximumRead,length);return super.read(b,offset,length);}public void close(){doc.closed=true;}};}
 }
 static Map<String,Object> batch(MethodChannel channel)throws Exception{yes(channel.available.tryAcquire(4,TimeUnit.SECONDS));return (Map<String,Object>)channel.take();}
 static List<Map<String,Object>> items(Map<String,Object> batch){yes(batch.get("id") instanceof String);return (List<Map<String,Object>>)batch.get("items");}
 public static void main(String[] args)throws Exception{
  Path directory=Paths.get(args[0]);Files.createDirectories(directory);Resolver resolver=new Resolver();
  Context context=new Context(){public File getFilesDir(){return directory.toFile();}public ContentResolver getContentResolver(){return resolver;}};
  NativeOpenFiles receiver=new NativeOpenFiles(context);
  try{
   receiver.bind(new BinaryMessenger(){});MethodChannel channel=MethodChannel.last;
   byte[] photo=new byte[180000];Arrays.fill(photo,(byte)7);
   Uri nef=resolver.add("1","中文原片.NEF",photo);
   receiver.receive(new Intent(Intent.ACTION_VIEW).setData(nef));
   Map<String,Object> item=items(batch(channel)).get(0);yes(item.get("kind").equals("photo"));yes(item.get("name").equals("中文原片.NEF"));
   yes(item.get("bytes") instanceof Long);yes(((Long)item.get("bytes"))==photo.length);yes(Boolean.TRUE.equals(item.get("created")));
   yes(Arrays.equals(Files.readAllBytes(Paths.get((String)item.get("path"))),photo));yes(resolver.docs.get(nef).closed&&resolver.docs.get(nef).maximumRead==65536);
   Uri preset=resolver.add("2","胶片.NP2",new byte[]{1,2,3,4});
   receiver.receive(new Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM,preset));
   item=items(batch(channel)).get(0);yes(item.get("kind").equals("preset"));yes(item.get("name").equals("胶片.NP2"));yes(((String)item.get("path")).endsWith(".np2"));
   yes(item.get("bytes") instanceof Long);yes(((Long)item.get("bytes"))==4L);
   for(String extension:Arrays.asList("NCP","NP3")){
    Uri control=resolver.add("preset-"+extension,"外部预设."+extension,new byte[]{1,2,3});
    receiver.receive(new Intent(Intent.ACTION_VIEW).setData(control));
    item=items(batch(channel)).get(0);yes(item.get("kind").equals("preset"));yes(item.get("bytes") instanceof Long);yes(((Long)item.get("bytes"))==3L);
   }
   Uri jpg=resolver.add("3","另一张.jpg",new byte[]{4,5,6});
   receiver.receive(new Intent(Intent.ACTION_SEND_MULTIPLE).putExtra(Intent.EXTRA_STREAM,new ArrayList<>(Arrays.asList(nef,jpg))).setClipData(new ClipData(nef,jpg)));
   yes(items(batch(channel)).size()==2);yes(channel.take()==null);
   receiver.receive(new Intent(Intent.ACTION_VIEW).setData(Uri.parse("file:///private/not-a-photo.nef")));
   yes(items(batch(channel)).get(0).get("error") instanceof String);
   Uri huge=resolver.add("4","large.ncp",new byte[]{1});resolver.docs.get(huge).size=1048577;
   receiver.receive(new Intent(Intent.ACTION_VIEW).setData(huge));yes(items(batch(channel)).get(0).get("error") instanceof String);yes(resolver.docs.get(huge).opens==0);
   Uri wrong=resolver.add("5","malicious.exe",new byte[]{1});receiver.receive(new Intent(Intent.ACTION_VIEW).setData(wrong));yes(items(batch(channel)).get(0).get("error") instanceof String);yes(resolver.docs.get(wrong).closed);
   receiver.receive(new Intent(Intent.ACTION_VIEW).setData(Uri.parse("https://example.org/photo.jpg")));yes(items(batch(channel)).get(0).get("error") instanceof String);
   receiver.receive(new Intent(Intent.ACTION_VIEW).setData(nef));yes(channel.available.tryAcquire(4,TimeUnit.SECONDS));receiver.bind(new BinaryMessenger(){});yes(items((Map<String,Object>)MethodChannel.last.take()).size()==1);yes(MethodChannel.last.take()==null);
   receiver.receive(new Intent("android.intent.action.MAIN"));yes(!MethodChannel.last.available.tryAcquire(100,TimeUnit.MILLISECONDS));
   receiver.receive(new Intent(Intent.ACTION_VIEW).setData(nef));channel=MethodChannel.last;yes(channel.available.tryAcquire(4,TimeUnit.SECONDS));
   channel.failNextReply=true;
   try{channel.take();throw new AssertionError("Reply failure was not simulated");}catch(IllegalStateException expected){yes(expected.getMessage().equals("test reply transport failure"));}
   item=items((Map<String,Object>)channel.take()).get(0);yes(item.get("name").equals("中文原片.NEF"));yes(Boolean.FALSE.equals(item.get("created")));yes(channel.take()==null);
   int boundaries=cc.huevia.shared.ImportBoundaryTest.run(directory.resolve("boundaries"));
   System.out.println("PASS Native external open: "+checks+" checks; shared streaming/import boundaries: "+boundaries);
  }finally{receiver.close();}
 }
}
