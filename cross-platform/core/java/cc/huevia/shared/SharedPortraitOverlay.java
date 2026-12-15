package cc.huevia.shared;

import cc.huevia.library.SharedJson;
import cc.huevia.ncp.*;
import java.io.*;
import java.util.*;
import java.util.function.BooleanSupplier;

/** The original dialog's selection overlay, rendered from real masks and source pixels. */
public final class SharedPortraitOverlay {
    private SharedPortraitOverlay() {}
    public static String render(String json,int[] pixels,int width,int height,BooleanSupplier cancel)throws IOException {
        check(cancel);
        if(pixels==null||width<2||height<2||width>1280||height>1280||pixels.length!=width*height)throw new IOException("人物分析像素无效。");
        Map<String,Object> p=SharedJson.object(json);PhotoLocalEdits local=SharedRetouch.local(p);PhotoPortrait portrait=SharedRetouch.portrait(local,p);
        Map<String,Object> result=SharedJson.object(SharedRetouch.resultFor(local,p,cancel));result.put("selectionOverlay",null);
        if("hitFace".equals(p.get("mode"))){
            double x=coordinate(p,"x"),y=coordinate(p,"y"),best=Double.POSITIVE_INFINITY;int found=-1;
            for(int i=0;i<portrait.faces().size();i++){check(cancel);PhotoPortrait.Face face=portrait.faces().get(i);double dx=(x-face.cx)*width,dy=(y-face.cy)*height,a=Math.toRadians(face.roll),lx=dx*Math.cos(a)+dy*Math.sin(a),ly=-dx*Math.sin(a)+dy*Math.cos(a),distance=Math.hypot(lx/(face.rx*width),ly/(face.ry*height));
                if(PortraitPreviewFilter.faceContains(face,x,y,width,height)&&distance<best){best=distance;found=i;}}
            result.put("hitFace",found);check(cancel);return SharedJson.encode(result);
        }
        AdjustmentRegion.Brush brush=null;String regionId=SharedRuntime.text(p,"regionId",64);
        if(!regionId.isEmpty())for(AdjustmentRegion region:local.regions())if(region.id.equals(regionId)){brush=region.compileBrush(width,height);break;}
        Object flag=p.get("global");if(flag!=null&&!(flag instanceof Boolean))throw new IOException("选区显示范围无效。");boolean global=Boolean.TRUE.equals(flag);
        String appearance=SharedRuntime.text(p,"appearance",16);
        if(!appearance.isEmpty()&&!appearance.equals("selection")&&!appearance.equals("edge"))throw new IOException("选区预览模式无效。");
        int w,h;byte[] rgba;
        if(global){
            if(portrait.globalSkinMask==null)return SharedJson.encode(result);
            w=h=PhotoPortrait.BodySkinMask.SIZE;rgba=new byte[w*h*4];byte[] coverage=portrait.globalSkinMask.copyCoverage();
            for(int y=0;y<h;y++){check(cancel);for(int x=0;x<w;x++){
                double selected=brush==null?1:brush.weight((x+.5)/w,(y+.5)/h);
                int at=y*w+x,value=coverage[at]&255;
                if(appearance.isEmpty())put(rgba,at,(int)Math.round(value*38.0/255*selected));
                else {
                    int low=value,high=value;
                    if(x>0){int c=coverage[at-1]&255;low=Math.min(low,c);high=Math.max(high,c);}
                    if(x+1<w){int c=coverage[at+1]&255;low=Math.min(low,c);high=Math.max(high,c);}
                    if(y>0){int c=coverage[at-w]&255;low=Math.min(low,c);high=Math.max(high,c);}
                    if(y+1<h){int c=coverage[at+w]&255;low=Math.min(low,c);high=Math.max(high,c);}
                    boolean edge=appearance.equals("edge");
                    double fill=value*(edge?5:26)/255.0;
                    double line=value>12&&(x+y)%5<3?(high-low)*(edge?.66:.31):0;
                    putWarm(rgba,at,(int)Math.round(Math.max(fill,line)*selected),edge);
                }
            }}
        }else{
            int index=SharedRuntime.integer(p,"index",0);if(portrait.faces().isEmpty()&&index==-1)return SharedJson.encode(result);
            if(index<0||index>=portrait.faces().size())throw new IOException("请先选择一张人脸。");
            PhotoPortrait.Face face=portrait.faces().get(index);
            PortraitZoneFilter.Mask zones=p.containsKey("zones")
                    ? new PortraitZoneFilter.Mask(portrait,face,width,height,SharedPortraitZones.selected(p)):null;
            PortraitPreviewFilter.Mask mask=zones==null?PortraitPreviewFilter.mask(face,width,height):null;
            w=240;h=Math.max(1,(int)Math.round(height*240.0/width));if(h>320){w=Math.max(1,(int)Math.round(w*320.0/h));h=320;}
            rgba=new byte[w*h*4];
            for(int y=0;y<h;y++){check(cancel);double ny=(y+.5)/h;for(int x=0;x<w;x++){
                double nx=(x+.5)/w;int source=pixels[Math.min(height-1,(int)(ny*height))*width+Math.min(width-1,(int)(nx*width))];
                double cover=zones==null?mask.weight(source,nx,ny):zones.weight(source,nx,ny);
                int alpha=(int)Math.round(cover*(zones==null?38:105)*(brush==null?1:brush.weight(nx,ny)));
                if(zones==null)put(rgba,y*w+x,alpha);else putWarm(rgba,y*w+x,alpha,false);
            }}
        }
        // Flutter's rgba8888 raw decoder uses premultiplied channels, as Android's bitmap does.
        result.put("selectionOverlay",SharedRuntime.map("width",w,"height",h,"rgba",Base64.getEncoder().encodeToString(rgba),"premultiplied",true));
        check(cancel);return SharedJson.encode(result);
    }
    private static void put(byte[] rgba,int index,int alpha){int at=index*4;rgba[at]=(byte)alpha;rgba[at+1]=(byte)Math.round(241.0*alpha/255);rgba[at+2]=(byte)Math.round(228.0*alpha/255);rgba[at+3]=(byte)alpha;}
    private static void putWarm(byte[] rgba,int index,int alpha,boolean edge){int at=index*4;rgba[at]=(byte)alpha;rgba[at+1]=(byte)Math.round((edge?247.0:230.0)*alpha/255);rgba[at+2]=(byte)Math.round((edge?234.0:208.0)*alpha/255);rgba[at+3]=(byte)alpha;}
    private static double coordinate(Map<String,Object> p,String key)throws IOException{Object raw=p.get(key);if(!(raw instanceof Number))throw new IOException("选脸坐标无效。");double value=((Number)raw).doubleValue();if(!Double.isFinite(value)||value<0||value>1)throw new IOException("选脸坐标无效。");return value;}
    private static void check(BooleanSupplier cancel)throws InterruptedIOException{if(cancel.getAsBoolean()||Thread.currentThread().isInterrupted())throw new InterruptedIOException("选区已关闭。");}
}
