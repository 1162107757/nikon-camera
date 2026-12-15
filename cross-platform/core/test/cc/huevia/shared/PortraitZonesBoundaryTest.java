package cc.huevia.shared;

import cc.huevia.library.SharedJson;
import cc.huevia.ncp.AdjustmentRegion;
import cc.huevia.ncp.LocalEditsPreviewProfile;
import cc.huevia.ncp.PhotoBodyShape;
import cc.huevia.ncp.PhotoLocalEdits;
import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.ncp.PortraitZoneFilter;
import cc.huevia.ncp.PortraitZones;
import cc.huevia.ncp.SpatialPreviewFilter;

import java.io.IOException;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import static cc.huevia.shared.SharedRuntime.map;

/** Exercises the real binary draft, shared bridge, mask and spatial preview/export path. */
public final class PortraitZonesBoundaryTest {
    private static int checks;
    private static final int SIZE=240,GRAY=0xff808080;
    private static final String SOURCE="1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef";
    private static final PhotoPortrait.Face PERSON=new PhotoPortrait.Face(.5,.5,.18,.26,0,180,146,120,true,
            PhotoPortrait.Settings.NONE,Collections.emptyList());
    private static final PhotoPortrait ONE=PhotoPortrait.NONE.addFace(PERSON);
    private static final class Frame implements SpatialPreviewFilter.Pixels {
        final int[] pixels=new int[SIZE*SIZE];
        Frame() { Arrays.fill(pixels,GRAY); }
        @Override public int width() { return SIZE; }
        @Override public int height() { return SIZE; }
        @Override public void read(int[] dst,int y,int rows) { System.arraycopy(pixels,SIZE*y,dst,0,SIZE*rows); }
        @Override public void write(int[] src,int y,int rows) { System.arraycopy(src,0,pixels,SIZE*y,SIZE*rows); }
    }
    private static int pixel(double x,double y) { return (int)(y*SIZE)*SIZE+(int)(x*SIZE); }
    private static void check(boolean ok,String message) {
        if (!ok) throw new AssertionError(message);
        checks++;
    }
    private interface Attempt { void run() throws Exception; }
    private static void reject(Attempt action) throws Exception {
        try { action.run(); } catch (IOException expected) { checks++;return; }
        throw new AssertionError("Invalid zone request accepted");
    }
    private static Map<String,Object> describe(PhotoLocalEdits local) throws IOException {
        return SharedJson.object(SharedRetouch.result(local,()->false));
    }
    private static Map<String,Object> edit(Map<String,Object> current,Object...values) throws IOException {
        return SharedJson.object(SharedRetouch.request("media.retouchChange",SharedJson.encode(map(
                "localData",current.get("localData"),"action","zones","index",0,"width",SIZE,"height",SIZE,"_zoneSourceSha",SOURCE,
                "value",map(values))),()->false));
    }
    private static PhotoLocalEdits local(Map<String,Object> state) throws IOException {
        return SharedRetouch.local(state);
    }
    private static Map<String,Object> zone(Map<String,Object> state,int index) throws IOException {
        List<?> faces=(List<?>)SharedRuntime.object(state.get("portrait")).get("faces");
        List<?> zones=(List<?>)SharedRuntime.object(faces.get(0)).get("zones");
        check(zones.size()==7,"Seven regions per face");
        return SharedRuntime.object(zones.get(index));
    }
    private static Frame render(PhotoLocalEdits local,int orientation) throws IOException {
        Frame image=new Frame();
        LocalEditsPreviewProfile.renderLocal(image,local,orientation,()->false,null);
        return image;
    }
    private static Map<String,Object> patch(int side) {
        byte[] rgb=new byte[side*side*3];
        for (int i=0;i<rgb.length;i+=3) { rgb[i]=(byte)168;rgb[i+1]=(byte)128;rgb[i+2]=(byte)108; }
        return map("left",.1,"top",.1,"right",.9,"bottom",.9,"width",side,"height",side,
                "rgb",Base64.getEncoder().encodeToString(rgb));
    }
    private static void spatial() throws Exception {
        Map<String,Object> start=describe(PhotoLocalEdits.NONE.withPortrait(ONE));
        check(local(start).portrait.identity().startsWith("portrait-v4:"),"Old drafts retain v4 identity");
        check(Boolean.FALSE.equals(zone(start,6).get("automatic")),"No invented hair mask in manual faces");
        Map<String,Object> left=edit(start,"zones",List.of(0),"effect",3,"amount",70,"patch",patch(168));
        PhotoLocalEdits stored=local(left);
        check(stored.portrait.identity().startsWith("portrait-v9:"),"Versioned face data");
        check(!stored.isNeutral() && local(start).isNeutral(),"Tentative edits leave input immutable");
        check(local(describe(stored)).equals(stored),"Zone roundtrip");
        SharedPortraitZones.validateSource(stored,SOURCE);
        reject(()->SharedPortraitZones.validateSource(stored,SOURCE.replace('a','1')));
        check(Boolean.TRUE.equals(zone(left,0).get("hasPatch")) && Boolean.FALSE.equals(zone(left,1).get("hasPatch")),
                "Independent eyes");
        int eye=pixel(.405,.4),other=pixel(.595,.4);
        Frame result=render(stored,1);
        check(result.pixels[eye]==0xff9c8072 && result.pixels[other]==GRAY && result.pixels[0]==GRAY,
                "70% signed patch, independent eye and untouched background");
        for (int exif=1;exif<=8;exif++) {
            Frame rotated=render(stored,exif);
            for (int y=0;y<SIZE;y++) for (int x=0;x<SIZE;x++) {
                double u=(x+.5)/SIZE,v=(y+.5)/SIZE;
                int canonical=pixel(LocalEditsPreviewProfile.orientedX(u,v,exif),LocalEditsPreviewProfile.orientedY(u,v,exif));
                if (rotated.pixels[y*SIZE+x]!=result.pixels[canonical]) throw new AssertionError("EXIF "+exif);
            }
            checks++;
        }
        Map<String,Object> muted=edit(left,"zones",List.of(0),"enabled",false);
        check(local(muted).isNeutral() && render(local(muted),1).pixels[eye]==GRAY,"Disable is reversible");
        check(local(edit(muted,"zones",List.of(0),"enabled",true)).equals(stored),"Enabled state roundtrip");
        check(local(edit(left,"zones",List.of(0),"clear",true)).equals(local(start)),"Clear restores exact old draft");
        check(render(local(edit(left,"zones",List.of(0),"effect",3,"amount",25)),1).pixels[eye]==0xff8a807b,
                "AI intensity is not baked twice");
        Map<String,Object> paired=edit(start,"zones",List.of(0,1),"effect",3,"amount",70,"patch",patch(168));
        check(((String)paired.get("localData")).length()==((String)left.get("localData")).length(),"Paired patch is deduplicated");
        check(render(local(paired),1).pixels[other]==0xff9c8072,"Both eyes");
        Map<String,Object> pairedBrush=edit(paired,"zones",List.of(0,1),"stroke",map("points",List.of(.405,.4),"radius",.03));
        check(render(local(pairedBrush),1).pixels[eye]==0xff9c8072,"A paired gesture cannot double the AI strength");
        reject(()->SharedRetouch.request("media.retouchChange",SharedJson.encode(map("localData",start.get("localData"),
                "action","zones","_zoneSourceSha",SOURCE,"expectedSourceSha",SOURCE.replace('a','b'),
                "value",map("zones",List.of(0),"effect",3,"amount",70,"patch",patch(2)))),()->false));
        Map<String,Object> erased=edit(paired,"zones",List.of(0),"stroke",map("points",List.of(.405,.4),"radius",.03,"erase",true));
        check(render(local(erased),1).pixels[eye]==GRAY,"Erase masks AI result");
        check(local(edit(erased,"zones",List.of(0),"resetStrokes",true)).equals(local(paired)),"Reset mask only");
        Map<String,Object> added=edit(start,"zones",List.of(6),"stroke",map("points",List.of(.5,.18,.56,.18),"radius",.025));
        Map<String,Object> manualBounds=zone(added,6);
        check(Math.abs(((Number)manualBounds.get("cx")).doubleValue()-.53)<.0001 &&
                ((Number)manualBounds.get("rx")).doubleValue()<.06,"Manual crop excludes the unconfirmed head outline");
        Map<String,Object> manual=edit(added,"zones",List.of(6),"effect",3,"amount",70,"patch",patch(2));
        Frame hair=render(local(manual),1);
        check(hair.pixels[pixel(.53,.18)]==0xff9c8072 && hair.pixels[eye]==GRAY,"Hair manual fallback");
        Map<String,Object> overlay=SharedJson.object(SharedPortraitOverlay.render(SharedJson.encode(map(
                "localData",erased.get("localData"),"index",0,"global",false,"zones",List.of(0,1))),
                new Frame().pixels,SIZE,SIZE,()->false));
        byte[] rgba=Base64.getDecoder().decode((String)SharedRuntime.object(overlay.get("selectionOverlay")).get("rgba"));
        check(rgba[eye*4+3]==0 && (rgba[other*4+3]&255)>0 && rgba[3]==0,"Overlay uses the rendering mask");
        reject(()->edit(start,"zones",List.of(0),"effect",3,"amount",100));
        reject(()->edit(start,"zones",List.of(0,0),"effect",1,"amount",70));
        reject(()->edit(start,"zones",List.of(7),"clear",true));
        reject(()->edit(start,"zones",List.of(1),"effect",1,"amount",101));
        reject(()->edit(start,"zones",List.of(1),"effect",3,"amount",100,"patch",patch(169)));
        reject(()->edit(start,"zones",List.of(1),"stroke",map("points",List.of(-.01,.5),"radius",.01)));
        reject(()->LocalEditsPreviewProfile.renderLocal(new Frame(),stored,1,()->true,null));

        PhotoBodyShape body=PhotoBodyShape.NONE.withArea(0,PhotoBodyShape.NONE.body.withAmount(20));
        AdjustmentRegion region=AdjustmentRegion.create("region").withPortrait(local(paired).portrait)
                .addStroke(new PhotoPortrait.Stroke(new double[]{.405,.4},.065,.3,false));
        PhotoLocalEdits regional=PhotoLocalEdits.NONE.addRegion(region);
        reject(()->SharedPortraitZones.validateSource(regional,SOURCE.replace('b','2')));
        Frame regionFrame=render(regional,1);
        check(regionFrame.pixels[eye]!=GRAY && regionFrame.pixels[other]==GRAY,"Region brush limits zonal adjustment");
        PhotoLocalEdits both=regional.withPortrait(stored.portrait.withBodyShape(body));
        PhotoLocalEdits portable=SharedPortraitZones.withoutZones(both);
        check(!portable.portrait.hasZones() && !portable.regions().get(0).portrait.hasZones() &&
                portable.portrait.bodyShape.equals(body),"No generated patches in portable recipes");
        Map<String,Object> reference=SharedJson.object(SharedRetouch.request("media.retouchChange",SharedJson.encode(map(
                "localData",describe(both).get("localData"),"action","beforeZones","beforeBody",true)),()->false));
        check(local(reference).isNeutral() && !both.isNeutral(),"Separate clean source before zones and body warp");
        PhotoPortrait.Face fresh=PERSON.withBounds(.51,.49,.19,.26,0);
        PhotoPortrait rerun=SharedRetouch.reanalyzed(stored.portrait,List.of(fresh,PERSON));
        check(rerun.faces().get(0).zones.hasEffect() && !rerun.faces().get(1).zones.hasEffect(),"Reanalysis never duplicates patches");
    }

    private static void effects() throws Exception {
        int grid=PhotoPortrait.SkinMask.SIZE;
        byte[] hair=new byte[grid*grid],skin=new byte[grid*grid];
        for (int y=0;y<grid;y++) for (int x=0;x<grid;x++) {
            if (y<grid*.30) hair[y*grid+x]=(byte)255; else skin[y*grid+x]=(byte)255;
        }
        PhotoPortrait.Face face=PERSON.withSkinMask(new PhotoPortrait.SkinMask(-2,-2,2,2,skin))
                .withZones(PortraitZones.NONE.withHair(new PhotoPortrait.SkinMask(-2,-2,2,2,hair)));
        Map<String,Object> start=describe(PhotoLocalEdits.NONE.withPortrait(PhotoPortrait.NONE.addFace(face)));
        for (int index=0;index<7;index++) {
            check(Boolean.TRUE.equals(zone(start,index).get("automatic")),"Automatic "+index);
            for (int effect=0;effect<3;effect++) {
                Map<String,Object> state=edit(start,"zones",List.of(index),"effect",effect,"amount",90);
                Frame image=new Frame();
                int[] tones={0xffe8dfd7,0xff704845,0xffaba9a8,0xffdfb8aa,0xff4c3643,0xffa19088};
                for(int i=0;i<image.pixels.length;i++) image.pixels[i]=tones[i%tones.length];
                int[] old=image.pixels.clone();
                LocalEditsPreviewProfile.renderLocal(image,local(state),1,()->false,null);
                check(!Arrays.equals(image.pixels,old) && image.pixels[0]==old[0],"Localized effect "+index+"/"+effect);
            }
        }
        // A semantic head mask may include another person in its context. The closer face wins.
        PhotoPortrait.Face neighbour=PERSON.withBounds(.5,.2,.1,.11,0);
        PortraitZoneFilter.Mask head=new PortraitZoneFilter.Mask(PhotoPortrait.NONE.addFace(face).addFace(neighbour),
                face,SIZE,SIZE,new int[]{6});
        check(head.weight(GRAY,.5,.2)==0 && head.weight(GRAY,.65,.21)>0,"Do not retouch a neighbouring face");
        float[] mesh=new float[468*3],logits=new float[256*256*6];
        for(int i=0;i<468;i++) { mesh[i*3]=105+i%20*2;mesh[i*3+1]=105+i/20*2; }
        for(int i=0;i<256*256;i++) logits[i*6+(i<256*90?1:3)]=8;
        String analysis=SharedPortraitInference.face(SharedJson.encode(map("cx",.5,"cy",.5,"rx",.18,"ry",.26)),
                SIZE,SIZE,mesh,1,logits,()->false);
        PhotoPortrait.Face decoded=SharedRetouch.readFace(SharedJson.object(analysis));
        check(decoded.zones.hair.weight(0,-1)>.9 && decoded.zones.hair.weight(0,0)==0
                && decoded.skinMask.weight(0,0)>.9,"Hair and skin retained from one six-class inference");
    }

    static int run() throws Exception {
        checks=0;
        spatial();
        effects();
        System.out.println("PASS "+checks+" portrait zone checks");
        return checks;
    }
    public static void main(String[] args) throws Exception { run(); }
}
