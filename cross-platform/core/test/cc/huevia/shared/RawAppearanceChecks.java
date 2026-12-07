package cc.huevia.shared;

import cc.huevia.album.PhotoEditStore;
import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PhotoAdjustments;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Map;

/** Camera bytes, explicit RAW controls and immutable saved versions have separate identities. */
public final class RawAppearanceChecks {
    private static int checks;
    private RawAppearanceChecks(){}
    public static void run()throws Exception {
        yes(SharedRawAppearance.original("{}"),"new default is camera-original");
        yes(SharedRawAppearance.original(SharedRawAppearance.settings()),"canonical camera mode roundtrips");
        yes(!SharedRawAppearance.original("{\"colorMode\":\"NEUTRAL\"}"),"explicit legacy RAW controls remain RAW");
        yes(!SharedRawAppearance.original(SharedRawAppearance.rawSettings("{\"exposure\":-10}")),"explicit new RAW mode roundtrips");
        invalid(()->SharedRawAppearance.original("{\"appearance\":\"UNKNOWN\"}"));
        invalid(()->SharedRawAppearance.original("{\"appearance\":17}"));
        invalid(()->SharedRawAppearance.original("{\"appearanceVersion\":2}"));
        SharedRawAppearance.complete(6064,4040,6048,4024);
        SharedRawAppearance.complete(4040,6064,6048,4024);
        invalid(()->SharedRawAppearance.complete(6064,4040,640,426));
        invalid(()->SharedRawAppearance.complete(6064,4040,6048,1800));
        invalid(()->SharedRawAppearance.complete(6064,4040,0,4024));
        File root=Files.createTempDirectory("camera-original-version-").toFile().getCanonicalFile();
        try {
            File source=new File(root,"source.jpg");Files.write(source.toPath(),new byte[]{(byte)255,(byte)216,1,2,3,(byte)255,(byte)217});
            String sha=PhotoEditStore.hashFile(source);
            PhotoEditStore.Draft plain=new PhotoEditStore.Draft(sha,null,"",100,false);
            PhotoEditStore.Draft changed=new PhotoEditStore.Draft(sha,null,"",100,PhotoAdjustments.NONE.with(PhotoAdjustments.Parameter.EXPOSURE,5),false);
            yes(SharedRawAppearance.unchanged(plain),"neutral recipe may retain compressed source");
            yes(!SharedRawAppearance.unchanged(changed),"edited recipe never bypasses rendering");
            String spec=SharedRawAppearance.exportSpec(6048,4024,"");
            String gps=SharedRawAppearance.exportSpec(6048,4024,"a".repeat(64));
            yes(gps.length()<=128&&!gps.equals(spec),"GPS policy has a bounded, separate identity");
            String model=SharedRawAppearance.exportModel(plain.profile(),spec);
            Map<String,Object> details=SharedRuntime.map("width",6048,"height",4024,"exportSpec",spec,"model",model);
            File exports=new File(root,"exports");yes(exports.mkdir(),"owned export directory");
            File rendered=new File(exports,"rendered.jpg");Files.copy(source.toPath(),rendered.toPath());
            SharedVersions versions=new SharedVersions(root);
            invalid(()->versions.commit(source,"",plain,rendered,details,()->false));
            File index=new File(root,"camera-jpeg-index");yes(index.mkdir(),"owned camera index");
            Files.writeString(new File(index,sha+".txt").toPath(),SharedRawAppearance.MODEL,StandardCharsets.UTF_8);
            Map<String,Object> committed=versions.commit(source,"",plain,rendered,details,()->false);
            yes(sha.equals(committed.get("sha256")),"camera-original commit retains exact bytes");
            Map<String,Object> opened=versions.open("",(String)committed.get("id"),()->false);
            yes(model.equals(opened.get("model"))&&spec.equals(opened.get("exportSpec")),"camera saved version reopens under its actual source-encoding model");
            Files.copy(source.toPath(),rendered.toPath());
            Map<String,Object> wrong=SharedJson.object(SharedJson.encode(details));wrong.put("model",SharedRawAppearance.exportModel(changed.profile(),spec));
            invalid(()->versions.commit(source,"",changed,rendered,wrong,()->false));
            wrong.put("model","export-jpeg-v1:"+PhotoEditStore.hash((changed.profile().modelVersion()+":full-jpeg95-srgb-v1\n"+spec).getBytes(StandardCharsets.UTF_8)));
            invalid(()->versions.commit(source,"",changed,rendered,wrong,()->false));
            yes(sha.equals(PhotoEditStore.hashFile(source)),"source bytes untouched by acceptance and rejection");
        } finally {try(java.util.stream.Stream<java.nio.file.Path> paths=Files.walk(root.toPath())){paths.sorted(java.util.Comparator.reverseOrder()).forEach(path->{try{Files.delete(path);}catch(IOException e){throw new RuntimeException(e);}});}}
        System.out.println("PASS camera-original appearance "+checks+" checks; exact source, complete JPEG, explicit RAW and version guards");
        ReferenceRawChecks.run();
    }
    private interface Task{void run()throws Exception;}
    private static void invalid(Task task)throws Exception{boolean rejected=false;try{task.run();}catch(IOException|IllegalArgumentException expected){rejected=true;}yes(rejected,"invalid camera-original request rejected");}
    private static void yes(boolean value,String label){checks++;if(!value)throw new AssertionError(label);}
}
