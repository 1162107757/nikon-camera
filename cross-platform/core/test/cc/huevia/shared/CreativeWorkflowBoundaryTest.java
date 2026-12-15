package cc.huevia.shared;

import cc.huevia.account.AccountRepository;
import cc.huevia.album.PhotoEditStore;
import cc.huevia.library.*;
import cc.huevia.ncp.*;
import java.io.*;
import java.nio.file.*;
import java.util.*;

/** Real renderer/codec/owner boundaries, independent of a Flutter mock. */
public final class CreativeWorkflowBoundaryTest {
    private static int checks;
    private static void yes(boolean value){checks++;if(!value)throw new AssertionError("Creative workflow check "+checks);}
    private interface Work{void run()throws Exception;}
    private static void rejects(Work work)throws Exception{checks++;try{work.run();}catch(IOException expected){return;}throw new AssertionError("Invalid creative payload accepted");}
    private static Map<String,Object> call(SharedRuntime runtime,String op,Map<String,Object> value)throws IOException{return SharedJson.object(runtime.request(op,SharedJson.encode(value)));}
    private static final class Store implements AccountRepository.Store{public byte[] read(){return null;}public void write(byte[] b){}public void clear(){}}
    private static final class Pixels implements SpatialPreviewFilter.Pixels{
        final int[] values=new int[32*16];Pixels(){Arrays.fill(values,0xff646464);}public int width(){return 32;}public int height(){return 16;}
        public void read(int[] out,int first,int rows){System.arraycopy(values,first*32,out,0,rows*32);}public void write(int[] in,int first,int rows){System.arraycopy(in,0,values,first*32,rows*32);}
    }
    public static void main(String[] args)throws Exception{
        byte[] coverage=new byte[128*128];for(int y=0;y<128;y++)for(int x=0;x<64;x++)coverage[y*128+x]=(byte)255;
        Map<String,Object> empty=SharedLocalEdits.request("local.describe",SharedRuntime.map("localData",""),()->false);
        List<Integer> values=new ArrayList<>(Collections.nCopies(17,0));values.set(1,20);
        Map<String,Object> region=SharedRuntime.map("id","auto_person_test","name","自动人物","coverage",Base64.getEncoder().encodeToString(coverage),"adjustments",SharedRuntime.map("values",values));
        Map<String,Object> local=SharedLocalEdits.request("local.change",SharedRuntime.map("localData","","expectedSha",empty.get("sha256"),"action","addRegion","value",region),()->false);
        if(args.length>1){Path fixture=Path.of(args[1]);Files.createDirectories(fixture.getParent());Files.writeString(fixture,SharedJson.encode(local));}
        SharedRecipe recipe=new SharedRecipe(SharedJson.encode(SharedRuntime.map("localData",local.get("localData"))));
        AdjustmentRegion automatic=recipe.local.regions().get(0);yes(automatic.automatic());yes(automatic.hasSelection());yes(automatic.hasEffect());
        yes(automatic.compileBrush(4000,6000).weight(.25,.5)>.99);yes(automatic.compileBrush(4000,6000).weight(.75,.5)==0);
        Pixels pixels=new Pixels();AdjustmentRegionRenderer.apply(pixels,recipe.local.regions(),1,()->false,null);
        yes(pixels.values[8*32+5]!=0xff646464);yes(pixels.values[8*32+26]==0xff646464);
        yes(!automatic.clearSelection().hasSelection());yes(!AdjustmentRegion.create("手动画笔").withSkinMask(new PhotoPortrait.BodySkinMask(coverage)).hasSelection());
        Map<String,Object> described=SharedLocalEdits.request("local.describe",SharedRuntime.map("localData",local.get("localData")),()->false);
        yes(Boolean.TRUE.equals(((Map<?,?>)((List<?>)described.get("regions")).get(0)).get("automatic")));
        rejects(()->SharedLocalEdits.request("local.change",SharedRuntime.map("localData","","expectedSha",empty.get("sha256"),"action","addRegion","value",SharedRuntime.map("id","ordinary","name","错误","coverage",region.get("coverage"))),()->false));
        rejects(()->SharedLocalEdits.request("local.change",SharedRuntime.map("localData","","expectedSha",empty.get("sha256"),"action","addRegion","value",SharedRuntime.map("id","auto_empty","name","空","coverage",Base64.getEncoder().encodeToString(new byte[16384]))),()->false));
        PhotoBorder signature=new PhotoBorder(4,false,"","My name",new String[5],0,0,100,100,0,0);yes(Arrays.equals(signature.dimensions(4000,6000),new int[]{4000,6000}));

        Path root=Files.createTempDirectory("huevia-creative-boundary-");
        try{
            SharedRuntime runtime=new SharedRuntime(root.toString(),new Store(),(method,path,token,body)->{throw new AssertionError("Offline workflow contacted network");});
            Path source=root.resolve("first.jpg"),target=root.resolve("second.jpg");Files.write(source,new byte[]{1,2,3});Files.write(target,new byte[]{4,5,6});
            String preset=new PresetLibrary(root.toFile()).importFile("reference.NP2",Files.readAllBytes(Path.of(args[0]))).record.id;
            runtime.request("library.list","{}");
            Map<String,Object> base=SharedRuntime.map("presetId",preset,"strength",61,"values",values,"localData",local.get("localData"));
            Map<String,Object> packed=call(runtime,"recipe.pack",SharedRuntime.map("owner","","path",source.toString(),"recipe",base,"name","Portable colour"));
            Map<String,Object> bundle=SharedRuntime.object(packed.get("bundle"));yes(bundle.get("kind").equals("huevia.recipe"));yes(!((String)bundle.get("preset")).isEmpty());
            yes(call(runtime,"draft.load",SharedRuntime.map("owner","","path",source.toString())).get("recipe")==null);
            Map<String,Object> received=call(runtime,"recipe.unpack",SharedRuntime.map("owner","","path",target.toString(),"recipe",SharedRuntime.map("geometry",SharedRuntime.map("left",1000,"top",0,"right",10000,"bottom",10000)),"bundle",bundle));
            Map<String,Object> receivedRecipe=SharedRuntime.object(received.get("recipe"));yes(preset.equals(receivedRecipe.get("presetId")));yes(new java.math.BigDecimal("61").equals(receivedRecipe.get("strength")));
            yes(((Number)SharedRuntime.object(receivedRecipe.get("geometry")).get("left")).intValue()==1000);
            yes(new SharedRecipe(SharedJson.encode(receivedRecipe)).local.regions().get(0).automatic());
            yes(call(runtime,"draft.load",SharedRuntime.map("owner","","path",target.toString())).get("recipe")==null);
            rejects(()->call(runtime,"recipe.unpack",SharedRuntime.map("owner","other-owner","path",target.toString(),"recipe",SharedRuntime.map(),"bundle",bundle)));
            Map<String,Object> corrupt=new LinkedHashMap<>(bundle);corrupt.put("schema",2);rejects(()->call(runtime,"recipe.unpack",SharedRuntime.map("owner","","path",target.toString(),"recipe",SharedRuntime.map(),"bundle",corrupt)));
            yes(Arrays.equals(Files.readAllBytes(source),new byte[]{1,2,3}));yes(Arrays.equals(Files.readAllBytes(target),new byte[]{4,5,6}));
        }finally{try(java.util.stream.Stream<Path> paths=Files.walk(root)){for(Path path:paths.sorted(Comparator.reverseOrder()).collect(java.util.stream.Collectors.toList()))Files.deleteIfExists(path);}}
        System.out.println("Creative workflow native boundary: "+checks+" checks passed");
    }
}
