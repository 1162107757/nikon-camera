package cc.huevia.shared;

import cc.huevia.ncp.AdjustmentRegion;
import cc.huevia.ncp.PhotoBodyShape;
import cc.huevia.ncp.PhotoLocalEdits;
import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.ncp.PortraitZoneFilter;
import cc.huevia.ncp.PortraitZones;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.List;
import java.util.Map;

/** Wire validation and photo-bound state for the existing portrait workbench. */
final class SharedPortraitZones {
    private SharedPortraitZones() {}

    static void validateSource(PhotoLocalEdits local,String sha) throws IOException {
        validateSource(local.portrait,sha);
        for (AdjustmentRegion region:local.regions()) validateSource(region.portrait,sha);
    }
    private static void validateSource(PhotoPortrait portrait,String sha) throws IOException {
        for (PhotoPortrait.Face face:portrait.faces()) if (!face.zones.matchesSource(sha))
            throw new IOException("精修结果与当前照片不符，请重新选择区域。");
    }

    static PhotoLocalEdits withoutZones(PhotoLocalEdits local) {
        return withoutZones(local,false);
    }
    static PhotoLocalEdits withoutZones(PhotoLocalEdits local,boolean beforeBody) {
        PhotoPortrait global=withoutZones(local.portrait,beforeBody);
        if (global!=local.portrait) local=local.withPortrait(global);
        for (int i=0;i<local.regions().size();i++) {
            AdjustmentRegion region=local.regions().get(i);
            PhotoPortrait target=withoutZones(region.portrait,beforeBody);
            if (target!=region.portrait) local=local.withRegion(i,region.withPortrait(target));
        }
        return local;
    }
    private static PhotoPortrait withoutZones(PhotoPortrait portrait,boolean beforeBody) {
        PhotoPortrait result=portrait.withoutZones();
        return beforeBody && !result.bodyShape.isNeutral()?result.withBodyShape(PhotoBodyShape.NONE):result;
    }
    static List<Object> describe(PhotoPortrait.Face face,double aspect) {
        List<Object> result=new ArrayList<>();
        // Both native hosts infer the semantic mask on a square crop. Its local frame
        // preserves the exact image aspect even for a fallback face detector box.
        if (aspect<=0) {
            PhotoPortrait.SkinMask m=face.skinMask;
            double ratio=m==null?.95/1.35:(m.bottom-m.top)/(m.right-m.left);
            aspect=Math.max(.01,Math.min(100,ratio*face.ry/face.rx));
        }
        for (int i=0;i<PortraitZones.COUNT;i++) {
            PortraitZones.Zone z=face.zones.get(i);
            PortraitZoneFilter.Bounds box=PortraitZoneFilter.bounds(face,i,aspect);
            boolean hasAddition=false;
            for (PhotoPortrait.Stroke stroke:z.strokes) {
                if (!stroke.erase) { hasAddition=true;break; }
            }
            result.add(SharedRuntime.map("cx",box.cx,"cy",box.cy,"rx",box.rx,"ry",box.ry,
                    "hasAddition",hasAddition,
                    "automatic",box.automatic,"values",Arrays.asList(z.value(0),z.value(1),z.value(2),z.value(3)),
                    "enabled",z.enabled,"hasPatch",z.patch!=null,"strokeCount",z.strokes.size()));
        }
        return result;
    }
    static int[] selected(Map<String,Object> request) throws IOException {
        Object raw=request.get("zones");
        if (!(raw instanceof List)) throw new IOException("请选择精修区域。");
        List<?> zones=(List<?>)raw;
        if (zones.isEmpty() || zones.size()>PortraitZones.COUNT) throw new IOException("请选择精修区域。");
        int[] result=new int[zones.size()];
        boolean[] seen=new boolean[PortraitZones.COUNT];
        for (int i=0;i<result.length;i++) {
            double value=number(zones.get(i));
            int index=(int)value;
            if (index!=value || index<0 || index>=seen.length || seen[index]) throw new IOException("精修区域无效。");
            result[i]=index;
            seen[index]=true;
        }
        return result;
    }
    static PhotoPortrait.Face change(PhotoPortrait.Face face,Map<String,Object> v,String sha) throws IOException {
        int[] selected=selected(v);
        PortraitZones zones=face.zones;
        boolean clear=flag(v,"clear"),reset=flag(v,"resetStrokes"),toggle=v.containsKey("enabled");
        PhotoPortrait.Stroke stroke=v.containsKey("stroke")?stroke(SharedRuntime.object(v.get("stroke"))):null;
        boolean adjust=v.containsKey("effect") || v.containsKey("amount") || v.containsKey("patch");
        int actions=(clear?1:0)+(reset?1:0)+(toggle?1:0)+(stroke!=null?1:0)+(adjust?1:0);
        if (actions!=1) throw new IOException("请选择一项分区操作。");
        int effect=SharedRuntime.integer(v,"effect",-1),amount=SharedRuntime.integer(v,"amount",-1);
        PortraitZones.Patch patch=v.containsKey("patch")?patch(SharedRuntime.object(v.get("patch")),sha):null;
        if (patch!=null && selected.length>1 && !(selected.length==2 &&
                (Math.min(selected[0],selected[1])==0 && Math.max(selected[0],selected[1])==1 ||
                 Math.min(selected[0],selected[1])==3 && Math.max(selected[0],selected[1])==4)))
            throw new IOException("同一张精修图只能用于一组眼睛或耳朵。");
        for (int index:selected) {
            PortraitZones.Zone z=zones.get(index);
            if (clear) z=PortraitZones.Zone.NONE;
            else if (reset) z=z.clearStrokes();
            else if (toggle) z=z.withEnabled(flag(v,"enabled"));
            else if (stroke!=null) z=z.addStroke(stroke);
            else z=z.withValue(effect,amount,patch);
            zones=zones.with(index,z);
        }
        return face.withZones(zones);
    }
    private static PhotoPortrait.Stroke stroke(Map<String,Object> value) throws IOException {
        Object raw=value.get("points");
        if (!(raw instanceof List) || ((List<?>)raw).size()>PhotoPortrait.MAX_STROKE_POINTS*2)
            throw new IOException("分区笔触无效。");
        List<?> list=(List<?>)raw;
        double[] points=new double[list.size()];
        for (int i=0;i<points.length;i++) points[i]=number(list.get(i));
        double radius=number(value.get("radius"));
        if (radius<.0001 || radius>.25) throw new IOException("分区画笔大小无效。");
        return new PhotoPortrait.Stroke(points,radius,.65,flag(value,"erase"));
    }
    private static PortraitZones.Patch patch(Map<String,Object> value,String sha) throws IOException {
        int side=PortraitZones.MAX_SIDE;
        String encoded=SharedRuntime.text(value,"rgb",side*side*4);
        byte[] rgb;
        try { rgb=Base64.getDecoder().decode(encoded); }
        catch (IllegalArgumentException invalid) { throw new IOException("精修图像编码无效。",invalid); }
        return new PortraitZones.Patch(sha,number(value.get("left")),number(value.get("top")),
                number(value.get("right")),number(value.get("bottom")),
                SharedRuntime.integer(value,"width",0),SharedRuntime.integer(value,"height",0),rgb);
    }
    private static boolean flag(Map<String,Object> value,String key) throws IOException {
        if (!value.containsKey(key)) return false;
        if (!(value.get(key) instanceof Boolean)) throw new IOException("分区开关无效。");
        return Boolean.TRUE.equals(value.get(key));
    }
    private static double number(Object raw) throws IOException {
        if (!(raw instanceof Number) || !Double.isFinite(((Number)raw).doubleValue())) throw new IOException("分区数值无效。");
        return ((Number)raw).doubleValue();
    }
}
