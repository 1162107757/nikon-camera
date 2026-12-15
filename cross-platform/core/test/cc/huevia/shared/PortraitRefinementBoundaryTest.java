package cc.huevia.shared;

import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PhotoLocalEdits;
import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.ncp.PortraitLocalRefinement;
import cc.huevia.ncp.PortraitPreviewFilter;
import cc.huevia.ncp.SpatialPreviewFilter;
import java.io.IOException;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/** Real recipe round-trip and renderer checks for the new portrait tools. */
final class PortraitRefinementBoundaryTest {
    private static final int SIZE = PhotoPortrait.BodySkinMask.SIZE;
    private static int checks;

    private PortraitRefinementBoundaryTest() { }

    static int run() throws Exception {
        checks = 0;
        byte[] coverage = new byte[SIZE * SIZE];
        for (int y = 0; y < SIZE; y++) for (int x = 0; x < SIZE; x++) {
            double nx = (x + .5) / SIZE, ny = (y + .5) / SIZE;
            if (inside(nx, ny, .18, .52, .18, .52) || inside(nx, ny, .27, .43, .51, .68)
                    || inside(nx, ny, .62, .80, .57, .75)) coverage[y * SIZE + x] = (byte) 255;
        }
        PhotoPortrait.BodySkinMask skin = new PhotoPortrait.BodySkinMask(coverage);
        PhotoPortrait.Face face = new PhotoPortrait.Face(.35, .36, .14, .17, 0, 185, 145, 123, true,
                PhotoPortrait.Settings.NONE, Collections.emptyList()).withBodySkinMask(skin);
        PhotoPortrait original = PhotoPortrait.NONE.addFace(face).withGlobalSkinMask(skin);
        Map<String, Object> before = describe(original);
        yes(read(before).equals(original), "original stored portrait");
        yes(original.identity().startsWith("portrait-v4:"), "old recipe remains v4");
        Map<String, Object> edited = change(before, "skinSelection", dimensions(
                "points", List.of(.48, .75, .56, .77), "radius", .04, "feather", 0, "protection", 0));
        PhotoPortrait refined = read(edited);
        yes(refined.identity().startsWith("portrait-v8:"), "refinement is v8");
        yes(refined.globalSkinMask.weight(.5, .755) > .8 && original.globalSkinMask.weight(.5, .755) == 0, "brush adds skin");
        yes(refined.skinSelection.recognized.equals(skin), "recognized mask retained");
        Map<String, Object> erased = change(edited, "skinSelection", dimensions(
                "points", List.of(.70, .67), "radius", .04, "erase", true));
        yes(read(erased).globalSkinMask.weight(.7, .67) < .05 && refined.globalSkinMask.weight(.7, .67) > .9, "brush erase is tentative");
        Map<String, Object> guarded = change(erased, "skinSelection", dimensions("protection", 80, "feather", 42));
        yes(read(guarded).skinSelection.painted.equals(read(erased).skinSelection.painted), "parameter change does not bake twice");
        yes(read(guarded).skinSelection.protection == 80 && read(guarded).skinSelection.feather == 42, "settings serialize");
        yes(read(change(guarded, "skinSelection", SharedRuntime.map("reset", true))).equals(original), "reset restores recognized mask");
        rejects(() -> change(before, "skinSelection", dimensions("points", List.of(-.1, .3))), "reject off-image brush");

        int[] preview = new int[SIZE * SIZE];
        Arrays.fill(preview, 0xffaa8064);
        byte[] selectedOverlay = overlay(before, "selection", preview);
        int middle = (int) (.36 * SIZE) * SIZE + (int) (.35 * SIZE);
        yes(alpha(selectedOverlay, middle) == 26, "approved warm preview stays faint");
        yes((selectedOverlay[middle * 4] & 255) > (selectedOverlay[middle * 4 + 2] & 255), "warm premultiplied RGB");
        byte[] edgeOverlay = overlay(before, "edge", preview);
        int edge = 0;
        for (int i = 0; i < SIZE * SIZE; i++) edge = Math.max(edge, alpha(edgeOverlay, i));
        yes(alpha(edgeOverlay, middle) == 5 && edge > 90 && alpha(edgeOverlay, 0) == 0, "thin boundary mode without filled surface");
        rejects(() -> change(before, "toneBalance", dimensions("targets", List.of("hand"))), "hand requires confirmation");
        rejects(() -> change(before, "toneBalance", dimensions("targets", List.of("hand"), "hand", List.of(.05, .05))), "reject off-skin hand");
        Map<String, Object> balanced = change(before, "toneBalance", dimensions(
                "targets", List.of("neck", "hand"), "amount", 76, "hand", List.of(.71, .66)));
        PhotoPortrait finalPortrait = read(balanced);
        PortraitLocalRefinement.ToneBalance tone = finalPortrait.toneBalance;
        yes(tone.area(PortraitLocalRefinement.FACE) == null && tone.referenceRgb == 0xb9917b, "face supplies reference but is untouched");
        yes(tone.area(PortraitLocalRefinement.NECK).weight(.35, .59) > .8, "actual neck skin inside chin neighborhood");
        yes(tone.area(PortraitLocalRefinement.HAND).weight(.71, .66) > .8, "confirmed hand area");
        yes(tone.area(PortraitLocalRefinement.HAND).weight(.35, .59) == 0 && tone.area(PortraitLocalRefinement.NECK).weight(.71, .66) == 0, "distinct targets");
        yes(finalPortrait.globalSkinMask.equals(original.globalSkinMask) && finalPortrait.globalTone.isNeutral(), "tone separate from global skin and tone");
        PhotoPortrait.Face other = new PhotoPortrait.Face(.85, .26, .1, .12, 0, 195, 145, 122,
                true, PhotoPortrait.Settings.NONE, Collections.emptyList());
        PhotoPortrait reordered = finalPortrait.withFaces(List.of(other, face));
        yes(reordered.toneBalance.faceIndex == 1 && reordered.removeFace(1).toneBalance == null,
                "reordered faces retain source masks and removing the owner removes tone");
        Map<String, Object> dto = SharedRuntime.object(SharedRuntime.object(balanced.get("portrait")).get("toneBalance"));
        yes(dto.containsKey("neckAnchor") && dto.containsKey("handAnchor") && dto.containsKey("faceRgb") && !dto.containsKey("referenceRgb"), "preview positions and source kind");
        Map<String, Object> custom = change(balanced, "toneBalance", dimensions(
                "targets", List.of("face"), "amount", 60, "referenceRgb", 0xe1b79c));
        yes(read(custom).toneBalance.sampled && read(custom).toneBalance.referenceRgb == 0xe1b79c, "manual sample stored");

        Scene scene = new Scene();
        int neutral = scene.pixel(.86, .66), untouchedFace = scene.pixel(.35, .36);
        int priorNeck = scene.pixel(.35, .59), priorHand = scene.pixel(.71, .66);
        PortraitPreviewFilter.apply(scene, finalPortrait, 1, () -> false, null);
        yes(scene.pixel(.86, .66) == neutral && scene.pixel(.35, .36) == untouchedFace, "renderer leaves background and reference face intact");
        yes(scene.pixel(.35, .59) != priorNeck && scene.pixel(.71, .66) != priorHand, "renderer corrects both selected areas");
        yes(read(change(custom, "toneBalance", SharedRuntime.map("targets", List.of()))).equals(original), "clear tone without changing skin");
        return checks;
    }

    private static boolean inside(double x, double y, double left, double right, double top, double bottom) {
        return x > left && x < right && y > top && y < bottom;
    }

    private static Map<String, Object> describe(PhotoPortrait portrait) throws IOException {
        return SharedJson.object(SharedRetouch.result(PhotoLocalEdits.NONE.withPortrait(portrait), () -> false));
    }

    private static PhotoPortrait read(Map<String, Object> value) throws IOException {
        return new SharedRecipe(SharedJson.encode(SharedRuntime.map("localData", value.get("localData")))).local.portrait;
    }

    private static Map<String, Object> dimensions(Object... values) {
        Map<String, Object> v = SharedRuntime.map(values);
        v.put("width", SIZE);
        v.put("height", SIZE);
        return v;
    }

    private static Map<String, Object> change(Map<String, Object> prior, String action, Map<String, Object> v) throws IOException {
        return SharedJson.object(SharedRetouch.request("media.retouchChange",
                SharedJson.encode(SharedRuntime.map("localData", prior.get("localData"), "action", action, "index", 0, "value", v)), () -> false));
    }

    private static byte[] overlay(Map<String, Object> prior, String appearance, int[] pixels) throws IOException {
        Map<String, Object> result = SharedJson.object(SharedPortraitOverlay.render(SharedJson.encode(SharedRuntime.map(
                "localData", prior.get("localData"), "global", true, "appearance", appearance)), pixels, SIZE, SIZE, () -> false));
        return Base64.getDecoder().decode((String) SharedRuntime.object(result.get("selectionOverlay")).get("rgba"));
    }

    private static int alpha(byte[] rgba, int pixel) { return rgba[pixel * 4 + 3] & 255; }

    private interface Action { void run() throws IOException; }

    private static void yes(boolean value, String label) {
        checks++;
        if (!value) throw new AssertionError(label);
    }

    private static void rejects(Action action, String label) throws IOException {
        try { action.run(); }
        catch (IOException expected) { checks++; return; }
        throw new AssertionError(label);
    }

    private static final class Scene implements SpatialPreviewFilter.Pixels {
        final int[] pixels = new int[SIZE * SIZE];

        Scene() {
            for (int y = 0; y < SIZE; y++) for (int x = 0; x < SIZE; x++) {
                double nx = (x + .5) / SIZE, ny = (y + .5) / SIZE;
                pixels[y * SIZE + x] = inside(nx, ny, .27, .43, .51, .68) ? 0xff815d50
                        : inside(nx, ny, .62, .80, .57, .75) ? 0xffc29b81 : 0xffb9917b;
            }
        }

        int pixel(double x, double y) { return pixels[(int) (y * SIZE) * SIZE + (int) (x * SIZE)]; }
        @Override public int width() { return SIZE; }
        @Override public int height() { return SIZE; }
        @Override public void read(int[] out, int first, int rows) { System.arraycopy(pixels, first * SIZE, out, 0, rows * SIZE); }
        @Override public void write(int[] in, int first, int rows) { System.arraycopy(in, 0, pixels, first * SIZE, rows * SIZE); }
    }
}
