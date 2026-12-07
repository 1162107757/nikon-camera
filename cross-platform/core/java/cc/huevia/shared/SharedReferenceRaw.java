package cc.huevia.shared;

import cc.huevia.album.PhotoEditStore;
import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PhotoAdjustments;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.function.BooleanSupplier;

/** The JPEG is a display reference. All latitude controls use the linked sensor data. */
public final class SharedReferenceRaw {
    public static final String APPEARANCE="RAW_CAMERA_REFERENCE", MODEL="raw-camera-reference-v1";
    public static final String EDITING_BASE="RAW_LINEAR_16";
    private static final PhotoAdjustments.Parameter[] CONTROLS={
        PhotoAdjustments.Parameter.EXPOSURE,PhotoAdjustments.Parameter.HIGHLIGHTS,
        PhotoAdjustments.Parameter.SHADOWS,PhotoAdjustments.Parameter.WHITES,
        PhotoAdjustments.Parameter.BLACKS,PhotoAdjustments.Parameter.TEMPERATURE,
        PhotoAdjustments.Parameter.TINT};
    private SharedReferenceRaw(){}
    public static String settings(){return SharedJson.encode(SharedRuntime.map("appearance",APPEARANCE,"appearanceVersion",1));}
    public static boolean selected(String json)throws IOException {
        Map<String,Object> p=SharedJson.object(json);
        if(p.isEmpty())return true;
        if(!APPEARANCE.equals(p.get("appearance")))return false;
        if(SharedRuntime.integer(p,"appearanceVersion",1)!=1)throw new IOException("RAW 机内基准设置版本不支持。");
        return true;
    }
    public static int[] controls(PhotoEditStore.Draft draft){
        int[] result=new int[CONTROLS.length];for(int i=0;i<result.length;i++)result[i]=draft.adjustments.get(CONTROLS[i]);return result;
    }
    public static boolean active(PhotoEditStore.Draft draft){for(int v:controls(draft))if(v!=0)return true;return false;}
    public static PhotoEditStore.Draft remaining(PhotoEditStore.Draft draft)throws IOException {
        PhotoAdjustments a=draft.adjustments;for(PhotoAdjustments.Parameter p:CONTROLS)a=a.with(p,0);
        return new PhotoEditStore.Draft(draft.sourceSha,draft.presetBytes(),draft.name,draft.strength,a,draft.geometry,draft.border,draft.localEdits,draft.exported);
    }
    private static void check(BooleanSupplier cancel)throws IOException {
        if(cancel.getAsBoolean()||Thread.currentThread().isInterrupted())throw new InterruptedIOException("RAW 处理已取消。");
    }
    private static File directory(File root,String name)throws IOException {
        File folder=new File(root,name);if(!folder.getCanonicalFile().equals(folder)||Files.isSymbolicLink(folder.toPath())||!folder.isDirectory()&&!folder.mkdirs())throw new IOException("RAW 工作目录不可用。");return folder;
    }
    /** Adds a COM identity, without decoding/re-encoding JPEG pixels or overwriting old copies. */
    public static String create(File root,File raw,File camera,File proxy,BooleanSupplier cancel)throws IOException {
        root=root.getCanonicalFile();raw=raw.getCanonicalFile();camera=camera.getCanonicalFile();
        if(!raw.toPath().startsWith(root.toPath())||!camera.toPath().startsWith(root.toPath())||!proxy.getCanonicalFile().equals(proxy)||!proxy.toPath().startsWith(root.toPath())||proxy.equals(raw)||proxy.equals(camera))throw new IOException("RAW 图像来源无效。");
        check(cancel);String rawSha=PhotoEditStore.hashFile(raw),cameraSha=PhotoEditStore.hashFile(camera);
        byte[] comment=(MODEL+":"+rawSha).getBytes(StandardCharsets.US_ASCII);
        try(InputStream in=new FileInputStream(camera);FileOutputStream out=new FileOutputStream(proxy)){
            if(in.read()!=255||in.read()!=216)throw new IOException("机内预览不是 JPEG。");
            out.write(new byte[]{(byte)255,(byte)216,(byte)255,(byte)254,(byte)((comment.length+2)>>8),(byte)(comment.length+2)});out.write(comment);
            byte[] buffer=new byte[65536];int n;while((n=in.read(buffer))!=-1){check(cancel);out.write(buffer,0,n);}out.getFD().sync();
        }
        check(cancel);if(!rawSha.equals(PhotoEditStore.hashFile(raw)))throw new IOException("RAW 原图发生变化。");
        String proxySha=PhotoEditStore.hashFile(proxy);File folder=directory(root,"reference-raw-index"),record=new File(folder,proxySha+".json"),temp=File.createTempFile("reference-",".part",folder);
        try {
            byte[] data=SharedJson.encode(SharedRuntime.map("model",MODEL,"raw",raw.getPath(),"rawSha",rawSha,"proxySha",proxySha,"cameraSha",cameraSha)).getBytes(StandardCharsets.UTF_8);
            try(FileOutputStream out=new FileOutputStream(temp)){out.write(data);out.getFD().sync();}
            check(cancel);Files.move(temp.toPath(),record.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
            // Unchanged original-size export may preserve the reference JPEG encoding.
            File identity=directory(root,"camera-jpeg-index"),marker=new File(identity,proxySha+".txt");
            if(!marker.getCanonicalFile().equals(marker)||Files.isSymbolicLink(marker.toPath()))throw new IOException("RAW 工作图标识路径无效。");
            Files.write(marker.toPath(),SharedRawAppearance.MODEL.getBytes(StandardCharsets.UTF_8));
            return proxySha;
        }finally{Files.deleteIfExists(temp.toPath());}
    }
    public static String lookup(File root,String proxySha,BooleanSupplier cancel)throws IOException {
        if(!proxySha.matches("[a-f0-9]{64}"))throw new IOException("RAW 工作图身份无效。");
        File file=new File(new File(root,"reference-raw-index"),proxySha+".json");
        if(!file.exists())return "";
        if(!file.getCanonicalFile().equals(file)||Files.isSymbolicLink(file.toPath())||file.length()<32||file.length()>8192)throw new IOException("RAW 工作图关联损坏。");
        Map<String,Object> p=SharedJson.object(new String(Files.readAllBytes(file.toPath()),StandardCharsets.UTF_8));
        if(!MODEL.equals(p.get("model"))||!proxySha.equals(p.get("proxySha")))throw new IOException("RAW 工作图关联不匹配。");
        File raw=new File(SharedRuntime.text(p,"raw",32768));String expected=SharedRuntime.text(p,"rawSha",64);
        if(!raw.getCanonicalFile().equals(raw)||!raw.toPath().startsWith(root.getCanonicalFile().toPath())||!raw.isFile()||Files.isSymbolicLink(raw.toPath())||!expected.matches("[a-f0-9]{64}"))throw new IOException("RAW 原图已缺失，无法继续 RAW 编辑。请重新导入 NEF。");
        check(cancel);if(!expected.equals(PhotoEditStore.hashFile(raw)))throw new IOException("RAW 原图校验失败，未使用旧预览代替。");check(cancel);
        return SharedJson.encode(p);
    }
}
