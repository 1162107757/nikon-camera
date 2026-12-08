package cc.huevia.sharedapp;

import android.content.Context;
import android.graphics.Bitmap;
import cc.huevia.album.PhotoPersonAnalysis;
import cc.huevia.album.PhotoPortraitDetection;
import cc.huevia.album.PhotoFaceLandmarks;
import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.shared.SharedRuntime;
import java.io.*;
import java.util.*;
import java.util.function.BooleanSupplier;

/** Person/skin inference stays on device. Sky is a top-connected colour selection. */
final class NativeWorkflowMask {
    static Map<String,Object> culling(Context context,Bitmap image,BooleanSupplier cancel)throws IOException{
        List<PhotoPortrait.Face> faces=PhotoPortraitDetection.detect(image,cancel);
        if(!faces.isEmpty())faces=PhotoFaceLandmarks.refine(context,image,faces,cancel);
        int checked=0,closed=0;
        for(PhotoPortrait.Face face:faces){check(cancel);if(face.landmarks==null)continue;checked++;
            double left=eye(face,image,33,160,158,133,153,144),right=eye(face,image,362,385,387,263,373,380);
            if(left<.15&&right<.15)closed++;
        }
        return SharedRuntime.map("faces",faces.size(),"checkedEyes",checked,"closedEyes",closed);
    }
    private static double distance(PhotoPortrait.Face face,Bitmap image,int a,int b){double x=(face.landmarks.x(a)-face.landmarks.x(b))*face.rx*image.getWidth(),y=(face.landmarks.y(a)-face.landmarks.y(b))*face.ry*image.getHeight();return Math.sqrt(x*x+y*y);}
    private static double eye(PhotoPortrait.Face face,Bitmap image,int a,int b,int c,int d,int e,int f){return (distance(face,image,b,f)+distance(face,image,c,e))/(2*Math.max(1e-8,distance(face,image,a,d)));}
    static Map<String,Object> analyze(Context context,Bitmap image,String region,BooleanSupplier cancel)throws IOException{
        final int n=PhotoPortrait.BodySkinMask.SIZE;byte[] coverage;
        if(region.equals("person")||region.equals("skin")||region.equals("background")){
            PhotoPersonAnalysis.Result found=PhotoPersonAnalysis.analyze(context,image,cancel);
            coverage=(region.equals("skin")?found.skin:found.person).copyCoverage();
            if(region.equals("background"))for(int i=0;i<coverage.length;i++)coverage[i]=(byte)(255-(coverage[i]&255));
        }else if(region.equals("sky")){
            coverage=new byte[n*n];boolean[] candidate=new boolean[n*n],seen=new boolean[n*n];int[] queue=new int[n*n];int head=0,tail=0;
            for(int y=0;y<n;y++){
                check(cancel);
                for(int x=0;x<n;x++){
                    int pixel=image.getPixel(Math.min(image.getWidth()-1,(int)((x+.5)*image.getWidth()/n)),Math.min(image.getHeight()-1,(int)((y+.5)*image.getHeight()/n)));
                    int r=(pixel>>>16)&255,g=(pixel>>>8)&255,b=pixel&255,max=Math.max(r,Math.max(g,b)),min=Math.min(r,Math.min(g,b));
                    candidate[y*n+x]=y<n*.8&&((b>r*1.08&&b>g*.95&&b>90)||(min>190&&max-min<35));
                    if(y<3&&candidate[y*n+x]){seen[y*n+x]=true;queue[tail++]=y*n+x;}
                }
            }
            while(head<tail){check(cancel);int p=queue[head++],x=p%n,y=p/n;coverage[p]=(byte)255;for(int next:new int[]{x>0?p-1:-1,x<n-1?p+1:-1,y>0?p-n:-1,y<n-1?p+n:-1})if(next>=0&&!seen[next]&&candidate[next]){seen[next]=true;queue[tail++]=next;}}
            // Soft boundary, not a rectangular gradient.
            byte[] soft=coverage.clone();for(int y=1;y<n-1;y++)for(int x=1;x<n-1;x++){int sum=0;for(int yy=-1;yy<=1;yy++)for(int xx=-1;xx<=1;xx++)sum+=coverage[(y+yy)*n+x+xx]&255;soft[y*n+x]=(byte)(sum/9);}coverage=soft;
        }else throw new IOException("请选择人物、皮肤、天空或背景。");
        check(cancel);int pixels=0;for(byte b:coverage)if((b&255)>32)pixels++;
        if(pixels<32)throw new IOException(region.equals("sky")?"未找到与照片顶部连通的天空，请使用局部画笔选择。":"未识别到此区域，请选择其他区域或使用局部画笔。");
        return SharedRuntime.map("coverage",Base64.getEncoder().encodeToString(coverage),"size",n,"region",region,"pixels",pixels);
    }
    private static void check(BooleanSupplier cancel)throws InterruptedIOException{if(cancel.getAsBoolean()||Thread.currentThread().isInterrupted())throw new InterruptedIOException("区域识别已取消。");}
}
