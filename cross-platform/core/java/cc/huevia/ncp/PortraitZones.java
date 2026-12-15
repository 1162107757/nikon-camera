package cc.huevia.ncp;

import java.io.DataInput;
import java.io.DataOutput;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Objects;

/** Immutable, photo-bound refinements for a single detected or manually placed face. */
public final class PortraitZones {
    public static final int LEFT_EYE=0, RIGHT_EYE=1, NOSE=2, LEFT_EAR=3, RIGHT_EAR=4, SKIN=5, HAIR=6;
    public static final int COUNT=7, CUSTOM=3, MAX_SIDE=168;
    public static final PortraitZones NONE = new PortraitZones(null, new Zone[COUNT]);
    public final PhotoPortrait.SkinMask hair;
    private final Zone[] entries;

    private PortraitZones(PhotoPortrait.SkinMask hair, Zone[] entries) {
        this.hair = hair;
        this.entries = entries;
        for (int i=0;i<COUNT;i++) if (entries[i]==null) entries[i]=Zone.NONE;
    }
    public Zone get(int index) { return entries[index]; }
    public PortraitZones with(int index, Zone zone) {
        Zone[] next=entries.clone();
        next[index]=Objects.requireNonNull(zone);
        return new PortraitZones(hair,next);
    }
    public PortraitZones withHair(PhotoPortrait.SkinMask mask) {
        return new PortraitZones(mask,entries.clone());
    }
    public boolean hasStoredState() { return hair!=null || !Arrays.equals(entries,NONE.entries); }
    public boolean hasEffect() {
        for (Zone entry:entries) if (entry.active()) return true;
        return false;
    }
    public boolean matchesSource(String sourceSha) {
        for (Zone entry:entries) if (entry.patch!=null && !entry.patch.sourceSha.equals(sourceSha)) return false;
        return true;
    }
    @Override public boolean equals(Object other) {
        if (!(other instanceof PortraitZones)) return false;
        PortraitZones z=(PortraitZones)other;
        return Objects.equals(hair,z.hair) && Arrays.equals(entries,z.entries);
    }
    @Override public int hashCode() { return 31*Objects.hashCode(hair)+Arrays.hashCode(entries); }

    public static final class Zone {
        public static final Zone NONE = new Zone(true,new int[4],null,Collections.emptyList());
        public final boolean enabled;
        public final List<PhotoPortrait.Stroke> strokes;
        public final Patch patch;
        private final int[] values;
        private Zone(boolean enabled,int[] values,Patch patch,List<PhotoPortrait.Stroke> strokes) {
            for (int value:values) if (value<0 || value>100) throw new IllegalArgumentException("分区强度无效。");
            if (values[CUSTOM]>0 && patch==null) throw new IllegalArgumentException("请先生成此区域的精修效果。");
            if (strokes.size()>PhotoPortrait.MAX_STROKES) throw new IllegalArgumentException("此分区笔触已达上限。");
            this.enabled=enabled;
            this.values=values;
            this.patch=patch;
            this.strokes=Collections.unmodifiableList(strokes);
        }
        public int value(int index) { return values[index]; }
        public boolean active() {
            return enabled && (values[0]+values[1]+values[2]+values[3]>0);
        }
        public Zone withValue(int index,int amount,Patch replacement) {
            if (index<0 || index>CUSTOM || replacement!=null && index!=CUSTOM)
                throw new IllegalArgumentException("精修项目无效。");
            int[] next=values.clone();
            next[index]=amount;
            return new Zone(true,next,replacement!=null?replacement:patch,strokes);
        }
        public Zone withEnabled(boolean value) { return new Zone(value,values,patch,strokes); }
        public Zone addStroke(PhotoPortrait.Stroke stroke) {
            ArrayList<PhotoPortrait.Stroke> next=new ArrayList<>(strokes);
            next.add(Objects.requireNonNull(stroke));
            return new Zone(enabled,values,patch,next);
        }
        public Zone clearStrokes() { return new Zone(enabled,values,patch,Collections.emptyList()); }
        @Override public boolean equals(Object other) {
            if (!(other instanceof Zone)) return false;
            Zone z=(Zone)other;
            return enabled==z.enabled && Arrays.equals(values,z.values) && Objects.equals(patch,z.patch) && strokes.equals(z.strokes);
        }
        @Override public int hashCode() { return Objects.hash(enabled,Arrays.hashCode(values),patch,strokes); }
    }

    /** Per-channel signed differences from the unretouched crop. Never stores the provider URL or prompt. */
    public static final class Patch {
        private final String sourceSha;
        final double left,top,right,bottom;
        final int width,height;
        private final byte[] rgb;
        public Patch(String sourceSha,double left,double top,double right,double bottom,int width,int height,byte[] rgb) {
            if (!sourceSha.matches("[a-f0-9]{64}")) throw new IllegalArgumentException("无法确认精修原图。");
            this.sourceSha=sourceSha;
            if (!(left>=0 && left<right && right<=1 && top>=0 && top<bottom && bottom<=1))
                throw new IllegalArgumentException("精修范围无效。");
            if (width<1 || height<1 || width>MAX_SIDE || height>MAX_SIDE || rgb.length!=width*height*3)
                throw new IllegalArgumentException("精修图像尺寸无效。");
            this.left=left==0?0:left;
            this.top=top==0?0:top;
            this.right=right;
            this.bottom=bottom;
            this.width=width;
            this.height=height;
            this.rgb=rgb.clone();
        }
        void blend(double x,double y,double strength,double[] channels) {
            if (x<left || x>right || y<top || y>bottom) return;
            double u=(x-left)/(right-left),v=(y-top)/(bottom-top);
            // The crop includes context. Feather the last 4% to avoid seams on extended brush marks.
            strength*=Math.min(1,Math.min(Math.min(u,1-u),Math.min(v,1-v))*25);
            double gx=Math.max(0,u*width-.5),gy=Math.max(0,v*height-.5);
            int ix=(int)gx,iy=(int)gy;
            double tx=gx-ix,ty=gy-iy;
            int i=3*(iy*width+ix),dx=ix+1<width?3:0,dy=iy+1<height?3*width:0;
            for (int c=0;c<3;c++,i++) {
                double a=(rgb[i]&255)*(1-tx)+(rgb[i+dx]&255)*tx;
                double b=(rgb[i+dy]&255)*(1-tx)+(rgb[i+dy+dx]&255)*tx;
                channels[c]+=strength*(a*(1-ty)+b*ty-128);
            }
        }
        @Override public boolean equals(Object other) {
            if (!(other instanceof Patch)) return false;
            Patch p=(Patch)other;
            return sourceSha.equals(p.sourceSha) && left==p.left && right==p.right && top==p.top && bottom==p.bottom
                    && width==p.width && height==p.height && Arrays.equals(rgb,p.rgb);
        }
        @Override public int hashCode() { return Objects.hash(sourceSha,left,top,right,bottom,width,height,Arrays.hashCode(rgb)); }
    }

    void write(DataOutput out) throws IOException {
        out.writeBoolean(hair!=null);
        if (hair!=null) {
            out.writeDouble(hair.left);out.writeDouble(hair.top);out.writeDouble(hair.right);out.writeDouble(hair.bottom);
            out.write(hair.copyCoverage());
        }
        // Paired eyes/ears can share one generated crop, with separate masks and strengths.
        List<Patch> patches=new ArrayList<>();
        for (Zone z:entries) {
            out.writeBoolean(z.enabled);
            for (int value:z.values) out.writeByte(value);
            out.writeByte(z.strokes.size());
            for (PhotoPortrait.Stroke stroke:z.strokes) {
                out.writeDouble(stroke.radius);out.writeDouble(stroke.feather);out.writeBoolean(stroke.erase);
                double[] points=stroke.points();
                out.writeShort(points.length);
                for (double point:points) out.writeDouble(point);
            }
            Patch p=z.patch;
            if (p==null) { out.writeByte(0); continue; }
            int previous=patches.indexOf(p);
            if (previous>=0) { out.writeByte(previous+1); continue; }
            patches.add(p);
            out.writeByte(patches.size());
            out.writeUTF(p.sourceSha);
            out.writeDouble(p.left);out.writeDouble(p.top);out.writeDouble(p.right);out.writeDouble(p.bottom);
            out.writeByte(p.width);out.writeByte(p.height);out.write(p.rgb);
        }
    }
    private static boolean flag(DataInput in) throws IOException {
        int value=in.readUnsignedByte();
        if (value>1) throw new IOException("分区开关无效。");
        return value==1;
    }
    static PortraitZones read(DataInput in) throws IOException {
        PhotoPortrait.SkinMask hair=null;
        if (flag(in)) {
            double l=in.readDouble(),t=in.readDouble(),r=in.readDouble(),b=in.readDouble();
            byte[] mask=new byte[PhotoPortrait.SkinMask.SIZE*PhotoPortrait.SkinMask.SIZE];
            in.readFully(mask);
            hair=new PhotoPortrait.SkinMask(l,t,r,b,mask);
        }
        List<Patch> patches=new ArrayList<>();
        Zone[] entries=new Zone[COUNT];
        for (int i=0;i<COUNT;i++) {
            boolean enabled=flag(in);
            int[] values=new int[4];
            for (int k=0;k<values.length;k++) values[k]=in.readUnsignedByte();
            int count=in.readUnsignedByte();
            if (count>PhotoPortrait.MAX_STROKES) throw new IOException("分区笔触超限。");
            List<PhotoPortrait.Stroke> strokes=new ArrayList<>();
            for (int k=0;k<count;k++) {
                double radius=in.readDouble(),feather=in.readDouble();
                boolean erase=flag(in);
                int length=in.readUnsignedShort();
                if (length<2 || (length&1)!=0 || length>2*PhotoPortrait.MAX_STROKE_POINTS) throw new IOException("分区笔触无效。");
                double[] points=new double[length];
                for (int j=0;j<length;j++) points[j]=in.readDouble();
                strokes.add(new PhotoPortrait.Stroke(points,radius,feather,erase));
            }
            int index=in.readUnsignedByte();
            if (index>patches.size()+1) throw new IOException("分区图像索引无效。");
            if (index==patches.size()+1) {
                String sourceSha=in.readUTF();
                double l=in.readDouble(),t=in.readDouble(),r=in.readDouble(),b=in.readDouble();
                int width=in.readUnsignedByte(),height=in.readUnsignedByte();
                if (width<1 || height<1 || width>MAX_SIDE || height>MAX_SIDE) throw new IOException("分区图像尺寸无效。");
                byte[] rgb=new byte[width*height*3];
                in.readFully(rgb);
                patches.add(new Patch(sourceSha,l,t,r,b,width,height,rgb));
            }
            entries[i]=new Zone(enabled,values,index==0?null:patches.get(index-1),strokes);
        }
        return new PortraitZones(hair,entries);
    }
}
