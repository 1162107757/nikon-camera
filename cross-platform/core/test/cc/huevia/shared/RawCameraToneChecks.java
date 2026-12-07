package cc.huevia.shared;

import cc.huevia.ncp.RawJpegColorMatch;
import java.io.InterruptedIOException;
import java.util.Arrays;
import java.util.Random;
import java.util.concurrent.atomic.AtomicInteger;

/** Dark, scene-limited RAW colours must not force an otherwise aligned JPEG to be discarded. */
public final class RawCameraToneChecks {
    private static int checks;
    private RawCameraToneChecks() {}

    public static void run() throws Exception {
        int width=192,height=128;
        int[][] pair=scene(width,height);
        int[] source=pair[0],target=pair[1],before=source.clone(),reference=target.clone();
        RawJpegColorMatch.Fit fit=RawJpegColorMatch.fit(source,width,height,target,width,height,null);
        yes(fit.accepted&&"MATCHED_TONE".equals(fit.reason),"unsafe cubic extrapolation has a validated monotone alternative");
        yes(fit.correlation>.95&&fit.orientation==0,"same-frame registration stays mandatory");
        yes(fit.afterError<.015&&fit.afterError<fit.beforeError*.05,"held-out camera tone error is reduced");
        double error=0;
        for(int i=0;i<source.length;i++) {
            int p=fit.applyArgb(source[i]);
            for(int c=0;c<3;c++){double d=((p>>>(c*8)&255)-(target[i]>>>(c*8)&255))/255.;error+=d*d;}
        }
        yes(Math.sqrt(error/(source.length*3.))<.02,"independent raster, not training error, agrees with camera tone");
        yes(fit.applyArgb(0x73ffffff)==0x73ffffff,"display white and alpha are exact");
        yes(fit.applyArgb(0x73000000)==0x73000000,"display black and alpha are exact");
        yes(fit.applyArgb(0x73ff00ff)==0x73ff00ff,"real saturated magenta stays magenta");
        int[] previous={-1,-1,-1};
        for(int n=0;n<=255;n++) {
            int p=fit.applyArgb(0x65000000|n<<16|n<<8|n);
            yes(p>>>24==0x65,"every ramp value retains alpha");
            for(int c=0;c<3;c++) {
                int value=p>>>(c*8)&255;
                yes(value>=previous[c],"channel curve never reverses tone");previous[c]=value;
            }
            if(n>=220)yes(Math.min(p>>>16&255,p&255)-(p>>>8&255)<=3,"white highlight cannot become magenta");
        }
        for(float value:fit.table())yes(Float.isFinite(value)&&value>=0&&value<=1,"bounded finite LUT");
        yes(Arrays.equals(source,before)&&Arrays.equals(target,reference),"analysis does not mutate RAW or JPEG");
        int[] unrelated=new int[source.length];Random random=new Random(271828);
        for(int i=0;i<unrelated.length;i++)unrelated[i]=0xff000000|random.nextInt(0x1000000);
        RawJpegColorMatch.Fit wrong=RawJpegColorMatch.fit(source,width,height,unrelated,width,height,null);
        yes(!wrong.accepted&&"UNRELIABLE_ALIGNMENT".equals(wrong.reason),"tone fallback cannot bypass same-frame checks");
        AtomicInteger calls=new AtomicInteger();
        RawJpegColorMatch.fit(source,width,height,target,width,height,()->{calls.incrementAndGet();return false;});
        int lastPhase=calls.get()-8;calls.set(0);boolean cancelled=false;
        try{RawJpegColorMatch.fit(source,width,height,target,width,height,()->calls.incrementAndGet()>lastPhase);}
        catch(InterruptedIOException stopped){cancelled=true;}
        yes(cancelled,"monotone table construction remains cancellable");
        yes("same-raw-jpeg-crop-ridge-cubic-lut17-monotone-tone-white-v3".equals(RawJpegColorMatch.MODEL),
                "changed pixels invalidate older Android development and reference caches");
        System.out.println("PASS RAW camera tone "+checks+" checks; heldout "+fit.beforeError+" -> "+fit.afterError);
    }

    private static int[][] scene(int width,int height) {
        int[] source=new int[width*height],target=new int[source.length];
        for(int y=0;y<height;y++)for(int x=0;x<width;x++) {
            double u=x/(double)(width-1),v=y/(double)(height-1);
            double p=.23+.10*Math.sin(u*9+v*3)+.07*Math.cos(u*13-v*7)+.04*Math.sin(u*35+v*29);
            double[] rgb={p*1.18+.03*Math.sin(u*4),p*.92+.012*Math.cos(v*6),p*.61+.012*Math.sin(u*7+v*3)};
            int a=0xff000000,b=0xff000000;
            for(int c=0;c<3;c++) {
                int s=channel(rgb[c]);double t=1-Math.pow(1-s/255.,5*(1+c*.08));
                a|=s<<(16-c*8);b|=channel(t)<<(16-c*8);
            }
            source[y*width+x]=a;target[y*width+x]=b;
        }
        return new int[][]{source,target};
    }
    private static int channel(double x){return Math.max(0,Math.min(255,(int)Math.round(x*255)));}
    private static void yes(boolean value,String message){checks++;if(!value)throw new AssertionError(message);}
}
