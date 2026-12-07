package cc.huevia.shared;

import cc.huevia.album.PhotoEditStore;
import cc.huevia.ncp.PhotoAdjustments;
import java.io.*;
import java.nio.file.*;
import java.util.*;

public final class ReferenceRawChecks {
    private static int checks;
    public static void run()throws Exception {
        yes(SharedReferenceRaw.selected("{}"),"new API default retains sensor RAW");
        yes(SharedReferenceRaw.selected(SharedReferenceRaw.settings()),"RAW reference settings roundtrip");
        yes(!SharedReferenceRaw.selected(SharedRawAppearance.settings()),"old JPEG-only mode remains explicit legacy");
        invalid(()->SharedReferenceRaw.selected("{\"appearance\":\"RAW_CAMERA_REFERENCE\",\"appearanceVersion\":2}"));
        File root=Files.createTempDirectory("reference-raw-").toFile().getCanonicalFile();
        try {
            File raw=new File(root,"source.NEF"),jpeg=new File(root,"camera.jpg"),carrier=new File(root,"carrier.jpg");
            Files.write(raw.toPath(),new byte[]{11,12,13,14});byte[] reference={(byte)255,(byte)216,3,4,5,(byte)255,(byte)217};Files.write(jpeg.toPath(),reference);
            String original=PhotoEditStore.hashFile(raw),proxy=SharedReferenceRaw.create(root,raw,jpeg,carrier,()->false);
            yes(!proxy.equals(PhotoEditStore.hashFile(jpeg)),"new RAW source identity cannot reuse JPEG-only edits");
            byte[] bytes=Files.readAllBytes(carrier.toPath());int length=((bytes[4]&255)<<8)|(bytes[5]&255);
            yes(Arrays.equals(Arrays.copyOfRange(bytes,4+length,bytes.length),Arrays.copyOfRange(reference,2,reference.length)),"carrier preserves compressed JPEG payload");
            yes(SharedReferenceRaw.lookup(root,proxy,()->false).contains(original),"binding identifies immutable sensor source");
            PhotoAdjustments a=PhotoAdjustments.NONE.with(PhotoAdjustments.Parameter.EXPOSURE,-20).with(PhotoAdjustments.Parameter.HIGHLIGHTS,-100).with(PhotoAdjustments.Parameter.SATURATION,20);
            PhotoEditStore.Draft draft=new PhotoEditStore.Draft(proxy,null,"",100,a,false),remaining=SharedReferenceRaw.remaining(draft);
            yes(SharedReferenceRaw.active(draft),"RAW latitude edits detected");yes(!SharedReferenceRaw.active(remaining),"RAW adjustments applied only once");
            yes(remaining.adjustments.get(PhotoAdjustments.Parameter.SATURATION)==20,"later effects preserved");
            yes(draft.adjustments.equals(a),"frozen recipe remains immutable");
            yes(SharedReferenceRaw.controls(draft)[0]==-20&&SharedReferenceRaw.controls(draft)[1]==-100,"control order stable across native hosts");
            Files.write(raw.toPath(),new byte[]{1,2,3,4});invalid(()->SharedReferenceRaw.lookup(root,proxy,()->false));
            Files.delete(raw.toPath());invalid(()->SharedReferenceRaw.lookup(root,proxy,()->false));
            yes(SharedReferenceRaw.lookup(root,"a".repeat(64),()->false).isEmpty(),"ordinary JPEG has no RAW binding");
            invalid(()->SharedReferenceRaw.lookup(root,"../bad",()->false));
        }finally{try(java.util.stream.Stream<Path> paths=Files.walk(root.toPath())){paths.sorted(Comparator.reverseOrder()).forEach(path->{try{Files.delete(path);}catch(IOException e){throw new RuntimeException(e);}});}}
        System.out.println("PASS RAW reference "+checks+" checks; source binding, true RAW controls, immutable recipe and missing-sensor guard");
    }
    private interface Task{void run()throws Exception;}
    private static void invalid(Task task)throws Exception{boolean rejected=false;try{task.run();}catch(IOException|IllegalArgumentException expected){rejected=true;}yes(rejected,"invalid RAW request rejected");}
    private static void yes(boolean ok,String message){checks++;if(!ok)throw new AssertionError(message);}
}
