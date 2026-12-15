package cc.huevia.ncp;

import java.io.IOException;
import java.io.InterruptedIOException;
import java.util.ArrayList;
import java.util.List;
import java.util.function.BooleanSupplier;
import java.util.function.DoubleConsumer;

import static cc.huevia.ncp.PortraitZones.*;

/** Oriented, pre-composition geometry shared by the editor overlay and full-resolution renderer. */
public final class PortraitZoneFilter {
    private PortraitZoneFilter() {}

    private static final class Shape {
        final double x,y,rx,ry;
        Shape(double x,double y,double rx,double ry) {
            this.x=x;this.y=y;this.rx=rx;this.ry=ry;
        }
        double coverage(double u,double v) {
            double dx=(u-x)/rx,dy=(v-y)/ry;
            return 1-smooth(.47,1,dx*dx+dy*dy);
        }
    }

    private static final class Frame {
        final PhotoPortrait.Face face;
        final double aspect,cos,sin;
        Frame(PhotoPortrait.Face face,double aspect) {
            this.face=face;
            this.aspect=aspect;
            double angle=Math.toRadians(face.roll);
            cos=Math.cos(angle);sin=Math.sin(angle);
        }
        double u(double x,double y) { return ((x-face.cx)*cos+(y-face.cy)*sin/aspect)/face.rx; }
        double v(double x,double y) { return ((y-face.cy)*cos-(x-face.cx)*sin*aspect)/face.ry; }
        double x(double u,double v) { return face.cx+cos*u*face.rx-sin*v*face.ry/aspect; }
        double y(double u,double v) { return face.cy+sin*u*face.rx*aspect+cos*v*face.ry; }
        double distance(double x,double y) {
            double u=u(x,y),v=v(x,y);
            return u*u+v*v;
        }
    }

    /** The exclusive projected extents also include positive brush strokes for the AI crop. */
    public static final class Bounds {
        public final double cx,cy,rx,ry;
        public final boolean automatic;
        private final Shape shape;
        private final double left,top,right,bottom;
        private Bounds(Frame frame,int part) {
            Shape s=shape=shape(frame,part);
            PhotoPortrait.Face f=frame.face;
            double x=frame.x(s.x,s.y),y=frame.y(s.x,s.y);
            double w=Math.hypot(s.rx*f.rx*frame.cos,s.ry*f.ry*frame.sin/frame.aspect);
            double h=Math.hypot(s.rx*f.rx*frame.sin*frame.aspect,s.ry*f.ry*frame.cos);
            double l=x-w,t=y-h,r=x+w,b=y+h;
            automatic=r>0 && b>0 && l<1 && t<1 && reliable(frame,part,s);
            boolean firstAddition=true;
            for (PhotoPortrait.Stroke stroke:f.zones.get(part).strokes) if (!stroke.erase) {
                // When recognition failed, crop only the user's selection. The tentative
                // geometry remains useful for a thumbnail until the first positive stroke.
                if (!automatic && firstAddition) { l=1;t=1;r=0;b=0; }
                firstAddition=false;
                double dx=stroke.radius*Math.min(1,1/frame.aspect),dy=stroke.radius*Math.min(1,frame.aspect);
                double[] p=stroke.points();
                for (int i=0;i<p.length;i+=2) {
                    l=Math.min(l,p[i]-dx);t=Math.min(t,p[i+1]-dy);
                    r=Math.max(r,p[i]+dx);b=Math.max(b,p[i+1]+dy);
                }
            }
            left=clamp(l);top=clamp(t);right=clamp(r);bottom=clamp(b);
            cx=(left+right)/2;cy=(top+bottom)/2;rx=(right-left)/2;ry=(bottom-top)/2;
        }
        private static boolean reliable(Frame frame,int part,Shape s) {
            if (part!=HAIR && part!=LEFT_EAR && part!=RIGHT_EAR) return true;
            PhotoPortrait.SkinMask mask=part==HAIR?frame.face.zones.hair:frame.face.skinMask;
            if (mask==null) return false;
            // A missing ear or a covered head must not select the background.
            int count=0;
            for (int iy=-7;iy<=7;iy++) for (int ix=-7;ix<=7;ix++) {
                if (ix*ix+iy*iy>49) continue;
                double u=s.x+ix*s.rx/8,v=s.y+iy*s.ry/8;
                if (part!=HAIR && (u-s.x)*Math.signum(s.x)<-.03) continue;
                double x=frame.x(u,v),y=frame.y(u,v);
                if (x>=0 && x<=1 && y>=0 && y<=1 && mask.weight(u,v)>.35 && ++count>=4) return true;
            }
            return false;
        }
    }

    public static Bounds bounds(PhotoPortrait.Face face,int part,double aspect) {
        return new Bounds(new Frame(face,aspect),part);
    }
    private static Shape eye(PhotoPortrait.Landmarks p,boolean left) {
        if (p!=null) {
            int a=left?33:263,b=left?133:362,top=left?159:386,bottom=left?145:374;
            double span=Math.abs(p.x(a)-p.x(b)),height=Math.abs(p.y(top)-p.y(bottom));
            if (span>.035 && span<1.2 && height<.5) {
                double radius=Math.max(.095,span*.71),vertical=Math.max(.09,height*.88+span*.16);
                return new Shape((p.x(a)+p.x(b))*.5,(p.y(top)+p.y(bottom))*.5+vertical*.28,radius,vertical);
            }
        }
        return new Shape(left?-.526:.526,-.355,.32,.19);
    }
    private static Shape ear(PhotoPortrait.Landmarks p,boolean left) {
        int sign=left?-1:1,edge=left?234:454;
        if (p!=null && Math.abs(p.x(edge))>.24 && Math.abs(p.x(edge))<2)
            return new Shape(p.x(edge)+sign*.12,p.y(edge)+.10,.18,.36);
        return new Shape(sign*1.1,-.04,.18,.33);
    }
    private static Shape shape(Frame frame,int part) {
        PhotoPortrait.Landmarks p=frame.face.landmarks;
        if (part==LEFT_EYE || part==RIGHT_EYE || part==LEFT_EAR || part==RIGHT_EAR) {
            boolean eyes=part<=RIGHT_EYE;
            Shape a=eyes?eye(p,true):ear(p,true), b=eyes?eye(p,false):ear(p,false);
            // Left/right refer to what is visible on screen, including mirrored sources.
            return (frame.x(a.x,a.y)<=frame.x(b.x,b.y))==(part==LEFT_EYE || part==LEFT_EAR)?a:b;
        }
        if (part==NOSE) {
            if (p!=null) {
                double span=Math.abs(p.x(98)-p.x(327)),height=Math.abs(p.y(6)-p.y(2));
                if (span>.04 && span<1 && height>.05 && height<1.3)
                    return new Shape(p.x(1)*.5+(p.x(98)+p.x(327))*.25,(p.y(6)+p.y(2))*.5,
                            Math.max(.12,span*.72),Math.max(.19,height*.67));
            }
            return new Shape(0,.012,.275,.32);
        }
        if (part==SKIN) return new Shape(0,-.085,1.14,1.17);
        return new Shape(0,-.37,1.79,1.75);
    }

    /** One face, with geometry and nearby competing faces compiled once per raster. */
    public static final class Mask {
        private final Frame frame;
        private final Frame[] neighbours;
        private final PortraitPreviewFilter.Mask skin;
        private final Part[] parts;
        private final double reference;
        private double l=1,t=1,r=0,b=0;

        public Mask(PhotoPortrait portrait,PhotoPortrait.Face face,int width,int height,int[] selected) {
            frame=new Frame(face,width/(double)height);
            reference=luma(face.skinR,face.skinG,face.skinB);
            skin=PortraitPreviewFilter.mask(face,width,height);
            List<Frame> others=new ArrayList<>();
            for (PhotoPortrait.Face other:portrait.faces()) if (other!=face) others.add(new Frame(other,frame.aspect));
            neighbours=others.toArray(new Frame[0]);
            List<Part> active=new ArrayList<>();
            for (int i=0;i<COUNT;i++) {
                if (selected==null?!face.zones.get(i).active():!contains(selected,i)) continue;
                Part part=new Part(i,frame,width,height);
                active.add(part);
                Bounds box=part.bounds;
                l=Math.min(l,box.left);r=Math.max(r,box.right);
                t=Math.min(t,box.top);b=Math.max(b,box.bottom);
            }
            parts=active.toArray(new Part[0]);
        }
        private static boolean contains(int[] values,int index) {
            for (int value:values) if (value==index) return true;
            return false;
        }
        private boolean near(double x,double y) { return x>=l && x<=r && y>=t && y<=b; }
        private boolean closerFace(double x,double y,double distance) {
            for (Frame other:neighbours) {
                double d=other.distance(x,y);
                if (d<3.5 && d<distance) return true;
            }
            return false;
        }
        public double weight(int argb,double x,double y) {
            if ((argb>>>24)==0 || !near(x,y)) return 0;
            double u=frame.u(x,y),v=frame.v(x,y),selected=0;
            if (closerFace(x,y,u*u+v*v)) return 0;
            for (Part part:parts) selected=Math.max(selected,part.weight(this,argb,x,y,u,v));
            return selected;
        }
    }
    private static final class Part {
        final int index;
        final Bounds bounds;
        final Shape opposite;
        final PortraitPreviewFilter.StrokeMask[] strokes;
        final PortraitZones.Zone zone;
        final double first,second,third,ai;
        Part(int index,Frame frame,int width,int height) {
            this.index=index;
            bounds=new Bounds(frame,index);
            opposite=index==LEFT_EYE?shape(frame,RIGHT_EYE):index==RIGHT_EYE?shape(frame,LEFT_EYE)
                    :index==LEFT_EAR?shape(frame,RIGHT_EAR):index==RIGHT_EAR?shape(frame,LEFT_EAR):null;
            zone=frame.face.zones.get(index);
            first=zone.value(0)*.01;second=zone.value(1)*.01;third=zone.value(2)*.01;ai=zone.value(CUSTOM)*.01;
            strokes=new PortraitPreviewFilter.StrokeMask[zone.strokes.size()];
            for (int i=0;i<strokes.length;i++) strokes[i]=new PortraitPreviewFilter.StrokeMask(zone.strokes.get(i),width,height);
        }
        double weight(Mask mask,int argb,double x,double y,double u,double v) {
            if (x<bounds.left || x>bounds.right || y<bounds.top || y>bounds.bottom) return 0;
            PhotoPortrait.Face face=mask.frame.face;
            Shape s=bounds.shape;
            // Paired zones share a gesture and a crop, never the same output pixel.
            if (opposite!=null) {
                double side=(2*u-s.x-opposite.x)*(s.x-opposite.x)+(2*v-s.y-opposite.y)*(s.y-opposite.y);
                if (side<0 || side==0 && (index==RIGHT_EYE || index==RIGHT_EAR)) return 0;
            }
            double weight=bounds.automatic?s.coverage(u,v):0;
            if (weight>0) {
                if (index==SKIN) weight*=mask.skin.weight(argb,x,y);
                else if (index==HAIR) weight*=face.zones.hair.weight(u,v);
                else if (index==LEFT_EAR || index==RIGHT_EAR) {
                    weight*=face.skinMask.weight(u,v)*smooth(-.14,-.045,(u-s.x)*Math.signum(s.x));
                } else if (index==NOSE && face.skinMask!=null) weight*=face.skinMask.weight(u,v);
            }
            for (PortraitPreviewFilter.StrokeMask stroke:strokes) {
                double amount=stroke.weight(x,y);
                weight=stroke.erase?weight*(1-amount):weight+(1-weight)*amount;
            }
            return weight>0?weight*mask.skin.authoredFeatureCoverage(x,y):0;
        }
    }

    static void apply(SpatialPreviewFilter.Pixels pixels,PhotoPortrait portrait,int exif,
                      BooleanSupplier cancel,DoubleConsumer progress) throws IOException {
        int width=pixels.width(),height=pixels.height(),ow=exif>=5?height:width,oh=exif>=5?width:height;
        List<Mask> masks=new ArrayList<>();
        double l=1,t=1,r=0,b=0;
        for (PhotoPortrait.Face face:portrait.faces()) if (face.enabled && face.zones.hasEffect()) {
            check(cancel);
            Mask mask=new Mask(portrait,face,ow,oh,null);
            masks.add(mask);
            l=Math.min(l,mask.l);t=Math.min(t,mask.t);
            r=Math.max(r,mask.r);b=Math.max(b,mask.b);
        }
        Mask[] faces=masks.toArray(new Mask[0]);
        int[] box=PortraitPreviewFilter.rawBounds(l,t,r,b,width,height,exif);
        int radius=Math.max(1,Math.min(5,Math.min(width,height)/750));
        int slots=Math.min(height,2*radius+1),loaded=Math.max(0,box[1]-radius)-1;
        int[][] rows=new int[slots][width];
        int[] out=new int[width];
        double[] rgb=new double[3];
        for (int y=box[1];y<box[3];y++) {
            check(cancel);
            while (loaded<Math.min(height-1,y+radius)) {
                loaded++;
                pixels.read(rows[loaded%slots],loaded,1);
            }
            System.arraycopy(rows[y%slots],0,out,0,width);
            for (int x=box[0];x<box[2];x++) {
                if ((x&255)==0) check(cancel);
                int argb=out[x];
                if ((argb>>>24)==0) continue;
                double nx=LocalEditsPreviewProfile.orientedX((x+.5)/width,(y+.5)/height,exif);
                double ny=LocalEditsPreviewProfile.orientedY((x+.5)/width,(y+.5)/height,exif);
                boolean changed=false;
                double detail=0;
                for (Mask mask:faces) {
                    if (!mask.near(nx,ny)) continue;
                    double u=mask.frame.u(nx,ny),v=mask.frame.v(nx,ny);
                    if (mask.closerFace(nx,ny,u*u+v*v)) continue;
                    for (Part part:mask.parts) {
                        double amount=part.weight(mask,argb,nx,ny,u,v);
                        if (amount<=0) continue;
                        if (!changed) {
                            rgb[0]=(argb>>>16)&255;rgb[1]=(argb>>>8)&255;rgb[2]=argb&255;
                            detail=luma(rgb[0],rgb[1],rgb[2])-average(rows,x,y,width,height,radius);
                            changed=true;
                        }
                        adjust(mask,part,rgb,amount,nx,ny,u,v,detail);
                    }
                }
                if (changed) out[x]=(argb&0xff000000)|(channel(rgb[0])<<16)|(channel(rgb[1])<<8)|channel(rgb[2]);
            }
            check(cancel);
            pixels.write(out,y,1);
            if (progress!=null) progress.accept((y-box[1]+1.0)/(box[3]-box[1]));
        }
    }

    private static double average(int[][] rows,int x,int y,int w,int h,int radius) {
        double sum=0;int count=0;
        for (int dy=-radius;dy<=radius;dy+=radius) {
            int[] row=rows[Math.max(0,Math.min(h-1,y+dy))%rows.length];
            for (int dx=-radius;dx<=radius;dx+=radius) {
                int v=row[Math.max(0,Math.min(w-1,x+dx))];
                if ((v>>>24)==0) continue;
                sum+=luma((v>>>16)&255,(v>>>8)&255,v&255);
                count++;
            }
        }
        return sum/Math.max(1,count);
    }

    private static void adjust(Mask mask,Part p,double[] rgb,double weight,double x,double y,double u,double v,double detail) {
        PhotoPortrait.Face f=mask.frame.face;
        Shape s=p.bounds.shape;
        double a=p.first*weight,b=p.second*weight,c=p.third*weight;
        double r=rgb[0],g=rgb[1],blue=rgb[2],lum=luma(r,g,blue);
        double chroma=Math.max(r,Math.max(g,blue))-Math.min(r,Math.min(g,blue));
        double high=smooth(mask.reference+6,Math.min(255,mask.reference+72),lum);
        double shift=0,match=0,desaturate=0;
        switch (p.index) {
            case LEFT_EYE:
            case RIGHT_EYE:
                double below=smooth(-.06,.47,(v-s.y)/s.ry);
                double eye=(1-below);
                shift+=Math.max(-16,Math.min(16,detail*.72))*a*eye;
                // Slowly lift and neutralize the sclera without whitening the iris or eyelids.
                desaturate=b*eye*smooth(85,155,lum)*(1-smooth(24,60,chroma))*.58;
                shift+=desaturate*10;
                double shadow=c*below*smooth(0,58,mask.reference-lum);
                shift+=shadow*17;
                match=shadow*.35;
                break;
            case NOSE:
            case LEFT_EAR:
            case RIGHT_EAR:
                double redness=Math.max(0,r-g-(f.skinR-f.skinG)*lum/Math.max(32,mask.reference));
                double correction=a*Math.min(24,redness*.58+Math.max(0,r-g)*.08);
                rgb[0]-=correction;rgb[1]+=correction*.24;rgb[2]+=correction*.12;
                if (p.index==NOSE) {
                    double tip=1-smooth(.22,1,Math.abs((u-s.x)/s.rx));
                    shift-=b*high*tip*(1-smooth(25,80,chroma))*26;
                    shift-=c*smooth(150,246,lum)*Math.min(23,Math.max(0,lum-148)*.25);
                } else {
                    match=b*.68;
                    shift+=c*(1-smooth(100,245,lum))*18;
                }
                break;
            case SKIN:
                match=a*.50;
                shift-=b*high*(1-smooth(20,75,chroma))*24;
                // Limit smoothing to small, isolated marks. Strong contours retain detail.
                shift-=c*Math.max(-22,Math.min(22,detail))*.78*(1-smooth(22,62,Math.abs(detail)));
                break;
            case HAIR:
                shift+=a*Math.max(-18,Math.min(18,detail*.7));
                shift+=b*smooth(0,30,lum)*(1-smooth(45,165,lum))*17;
                shift-=c*Math.max(-20,Math.min(20,detail))*.72;
                break;
        }
        double ratio=lum/Math.max(32,mask.reference);
        rgb[0]+=shift+desaturate*(lum-r)+match*(f.skinR*ratio-r);
        rgb[1]+=shift+desaturate*(lum-g)+match*(f.skinG*ratio-g);
        rgb[2]+=shift+desaturate*(lum-blue)+match*(f.skinB*ratio-blue);
        if (p.ai>0) p.zone.patch.blend(x,y,p.ai*weight,rgb);
    }
    private static double luma(double r,double g,double b) { return .2126*r+.7152*g+.0722*b; }
    private static int channel(double value) { return (int)Math.round(Math.max(0,Math.min(255,value))); }
    private static double clamp(double value) { return Math.max(0,Math.min(1,value)); }
    private static double smooth(double lo,double hi,double value) {
        double t=clamp((value-lo)/Math.max(1e-9,hi-lo));
        return t*t*(3-2*t);
    }
    private static void check(BooleanSupplier cancel) throws InterruptedIOException {
        if (Thread.currentThread().isInterrupted() || cancel!=null && cancel.getAsBoolean())
            throw new InterruptedIOException("分区精修已取消。");
    }
}
