package cc.huevia.shared;

import cc.huevia.album.PhotoEditStore;
import cc.huevia.album.PhotoExportSpec;
import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PresetPreviewProfile;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;

/** Exact camera appearance is a JPEG editing base with its RAW retained separately. */
public final class SharedRawAppearance {
    public static final String ORIGINAL="CAMERA_ORIGINAL", RAW="RAW_RENDER", MODEL="camera-original-jpeg-v1";
    private SharedRawAppearance() {}

    public static boolean original(String json)throws IOException {
        Map<String,Object> p=SharedJson.object(json);
        if(p.containsKey("appearanceVersion")&&SharedRuntime.integer(p,"appearanceVersion",1)!=1)
            throw new IOException("机内效果设置版本不支持。");
        String mode=SharedRuntime.text(p,"appearance",24);
        if(mode.isEmpty())return p.isEmpty(); // explicit legacy RAW controls retain their meaning
        if(mode.equals(ORIGINAL))return true;
        if(mode.equals(RAW))return false;
        throw new IOException("未知的 RAW 打开方式。");
    }
    public static String settings(){return SharedJson.encode(SharedRuntime.map("appearance",ORIGINAL,"appearanceVersion",1));}
    public static String rawSettings(String json)throws IOException {
        Map<String,Object> p=SharedJson.object(json);p.put("appearance",RAW);p.put("appearanceVersion",1);return SharedJson.encode(p);
    }
    public static void complete(int rawWidth,int rawHeight,int jpegWidth,int jpegHeight)throws IOException {
        if(rawWidth<1||rawHeight<1||jpegWidth<1||jpegHeight<1||jpegWidth>65535||jpegHeight>65535
                ||(long)jpegWidth*jpegHeight>100_000_000)throw new IOException("机内 JPEG 尺寸无效。");
        double sourceAspect=Math.max(rawWidth,rawHeight)/(double)Math.min(rawWidth,rawHeight);
        double jpegAspect=Math.max(jpegWidth,jpegHeight)/(double)Math.min(jpegWidth,jpegHeight);
        if((long)jpegWidth*jpegHeight<(long)rawWidth*rawHeight*.85||Math.abs(Math.log(jpegAspect/sourceAspect))>.08)
            throw new IOException("此 RAW 仅包含小尺寸预览，无法作为完整机内效果编辑底图。可选择 RAW 重新显影。");
    }
    public static boolean unchanged(PhotoEditStore.Draft draft){
        return (draft.presetSha.isEmpty()||draft.strength==0)&&draft.adjustments.isNeutral()
            &&draft.geometry.isNeutral()&&draft.border.isNone()&&draft.localEdits.isNeutral();
    }
    public static String exportSpec(int width,int height,String location){
        return SharedExportModel.specification("camera-jpeg-v1:"+width+"x"+height+":original:"+PhotoExportSpec.METADATA_POLICY,location);
    }
    public static String exportModel(PresetPreviewProfile profile,String specification){
        return MODEL+":"+PhotoEditStore.hash((profile.modelVersion()+"\n"+specification).getBytes(StandardCharsets.UTF_8));
    }
}
