package cc.huevia.shared;

import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.ncp.PortraitLocalRefinement;
import cc.huevia.ncp.PortraitPreviewFilter;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.function.BooleanSupplier;

/** Edits the analyzed skin coverage in the original, EXIF-oriented photo coordinate space. */
final class SharedSkinRefinement {
    private static final int SIZE = PhotoPortrait.BodySkinMask.SIZE;
    private static final int PIXELS = SIZE * SIZE;
    private static final String[] AREAS = {"face", "neck", "hand"};

    private SharedSkinRefinement() { }

    static PhotoPortrait skin(PhotoPortrait portrait, Map<String, Object> v,
            BooleanSupplier cancel) throws IOException {
        if (portrait.globalSkinMask == null) throw new IOException("请先识别皮肤。");
        PortraitLocalRefinement.SkinSelection current = portrait.skinSelection;
        PhotoPortrait.BodySkinMask recognized = current == null ? portrait.globalSkinMask : current.recognized;
        if (flag(v, "reset", false)) return portrait.withSkinSelection(recognized, null);

        int width = dimension(v, "width"), height = dimension(v, "height");
        int protection = percent(v, "protection", current == null ? 58 : current.protection);
        int feather = percent(v, "feather", current == null ? 26 : current.feather);
        int zones = zones(v, current == null ? 7 : current.zones);
        PhotoPortrait.BodySkinMask prior = current == null ? recognized : current.painted;
        PhotoPortrait.BodySkinMask painted = v.containsKey("points")
                ? brush(prior, v, width, height, cancel) : prior;
        byte[] base = painted.copyCoverage(), effective = new byte[PIXELS];
        Geometry[] faces = portrait.faces().stream().map(face -> new Geometry(face, width, height)).toArray(Geometry[]::new);
        int radius = 1 + feather / 34;
        for (int y = 0; y < SIZE; y++) {
            check(cancel);
            for (int x = 0; x < SIZE; x++) {
                int index = y * SIZE + x, original = base[index] & 255;
                if (original == 0) continue;
                int minimum = original, total = 0, count = 0;
                for (int dy = -radius; dy <= radius; dy++) for (int dx = -radius; dx <= radius; dx++) {
                    if (dx * dx + dy * dy > radius * radius) continue;
                    int neighbor = base[Math.max(0, Math.min(SIZE - 1, y + dy)) * SIZE
                            + Math.max(0, Math.min(SIZE - 1, x + dx))] & 255;
                    minimum = Math.min(minimum, neighbor);
                    total += neighbor;
                    count++;
                }
                double nx = center(x), ny = center(y);
                double edge = (original - minimum) / 255.0;
                double keep = (zones & PortraitLocalRefinement.OUTLINE) != 0 ? 1 - edge : 1;
                for (Geometry geometry : faces) {
                    if (!geometry.near(nx, ny)) continue;
                    if ((zones & PortraitLocalRefinement.HAIRLINE) != 0 && geometry.y(nx, ny) < -.58) {
                        keep = Math.min(keep, 1 - edge);
                    }
                    if ((zones & PortraitLocalRefinement.FEATURES) != 0) {
                        keep = Math.min(keep, PortraitPreviewFilter.featureProtection(geometry.face, nx, ny, width, height));
                    }
                }
                double softened = original - Math.max(0, original - total / (double) count) * feather / 100;
                effective[index] = (byte) Math.round(softened * (1 - protection / 100.0 * (1 - keep)));
            }
        }
        PhotoPortrait.BodySkinMask corrected = new PhotoPortrait.BodySkinMask(effective);
        return portrait.withSkinSelection(corrected,
                new PortraitLocalRefinement.SkinSelection(recognized, painted, protection, feather, zones));
    }

    private static int zones(Map<String, Object> v, int existing) throws IOException {
        int zones = 0;
        if (flag(v, "hairline", (existing & PortraitLocalRefinement.HAIRLINE) != 0)) zones |= PortraitLocalRefinement.HAIRLINE;
        if (flag(v, "features", (existing & PortraitLocalRefinement.FEATURES) != 0)) zones |= PortraitLocalRefinement.FEATURES;
        if (flag(v, "outline", (existing & PortraitLocalRefinement.OUTLINE) != 0)) zones |= PortraitLocalRefinement.OUTLINE;
        return zones;
    }

    private static PhotoPortrait.BodySkinMask brush(PhotoPortrait.BodySkinMask prior, Map<String, Object> v,
            int width, int height, BooleanSupplier cancel) throws IOException {
        Object raw = v.get("points");
        if (!(raw instanceof List)) throw new IOException("皮肤画笔轨迹无效。");
        List<?> points = (List<?>) raw;
        if (points.isEmpty() || (points.size() & 1) != 0 || points.size() > PhotoPortrait.MAX_STROKE_POINTS * 2) throw new IOException("皮肤画笔轨迹无效。");
        double[] values = new double[points.size()];
        for (int i = 0; i < values.length; i++) values[i] = coordinate(points.get(i));
        double radius = v.containsKey("radius") ? coordinate(v.get("radius")) : .025;
        if (radius < .002 || radius > .2) throw new IOException("皮肤画笔半径无效。");
        boolean erase = flag(v, "erase", false);
        double pixels = radius * Math.min(width, height), ux = pixels / width, uy = pixels / height;
        double[] stroke = new double[PIXELS];
        for (int i = 0; i < values.length; i += 2) {
            check(cancel);
            double ax = values[i], ay = values[i + 1], bx = values[Math.max(0, i - 2)], by = values[Math.max(1, i - 1)];
            double dx = (bx - ax) / ux, dy = (by - ay) / uy, length = dx * dx + dy * dy;
            for (int y = boundedGrid(Math.min(ay, by) - uy); y <= boundedGrid(Math.max(ay, by) + uy); y++) {
                for (int x = boundedGrid(Math.min(ax, bx) - ux); x <= boundedGrid(Math.max(ax, bx) + ux); x++) {
                    double rx = (center(x) - ax) / ux, ry = (center(y) - ay) / uy;
                    double position = length == 0 ? 0 : clamp((rx * dx + ry * dy) / length);
                    double strength = smooth((1 - Math.hypot(rx - position * dx, ry - position * dy)) / .45);
                    int index = y * SIZE + x;
                    stroke[index] = Math.max(stroke[index], strength);
                }
            }
        }
        byte[] coverage = prior.copyCoverage();
        for (int i = 0; i < PIXELS; i++) {
            int original = coverage[i] & 255;
            coverage[i] = (byte) Math.round(erase ? original * (1 - stroke[i]) : Math.max(original, stroke[i] * 255));
        }
        return new PhotoPortrait.BodySkinMask(coverage);
    }

    static PhotoPortrait tone(PhotoPortrait portrait, int index, Map<String, Object> v,
            BooleanSupplier cancel) throws IOException {
        Object raw = v.get("targets");
        if (!(raw instanceof List)) throw new IOException("请选择肤色统一部位。");
        List<?> targets = (List<?>) raw;
        if (targets.size() > AREAS.length) throw new IOException("肤色统一部位无效。");
        for (Object target : targets) if (!(target instanceof String) || !List.of(AREAS).contains(target)) throw new IOException("肤色统一部位无效。");
        int amount = percent(v, "amount", 58);
        if (targets.isEmpty() || amount == 0) return portrait.withToneBalance(null);
        if (index < 0 || index >= portrait.faces().size()) throw new IOException("请先选择一张人脸。");
        PhotoPortrait.Face face = portrait.faces().get(index);
        int width = dimension(v, "width"), height = dimension(v, "height");
        boolean sampled = v.containsKey("referenceRgb") && !flag(v, "useFaceReference", false);
        int reference = sampled ? SharedRuntime.integer(v, "referenceRgb", -1) : face.skinR << 16 | face.skinG << 8 | face.skinB;
        if (reference < 0 || reference > 0xffffff) throw new IOException("参考肤色无效。");

        PhotoPortrait.BodySkinMask[] masks = new PhotoPortrait.BodySkinMask[AREAS.length];
        Geometry geometry = new Geometry(face, width, height);
        byte[] facial = faceCoverage(portrait, geometry, width, height, cancel);
        if (targets.contains("face")) masks[PortraitLocalRefinement.FACE] = confirmed(facial, "面部");
        double[] neck = optionalPoint(v.get("neck")), hand = optionalPoint(v.get("hand"));
        if (targets.contains("neck") || targets.contains("hand")) {
            PhotoPortrait.BodySkinMask body = face.bodySkinMask;
            if (body == null && portrait.faces().size() == 1) body = portrait.globalSkinMask;
            if (body == null) throw new IOException("请先识别所选人物的身体皮肤。");
            byte[] bodySkin = body.copyCoverage(), neckSkin = new byte[PIXELS];
            for (int y = 0; y < SIZE; y++) {
                check(cancel);
                for (int x = 0; x < SIZE; x++) {
                    int at = y * SIZE + x;
                    double nx = center(x), ny = center(y), localX = geometry.x(nx, ny), localY = geometry.y(nx, ny);
                    if ((facial[at] & 255) > 16 || (localY < .85 && Math.hypot(localX, localY) < 1)) bodySkin[at] = 0;
                    if (localY > .76 && localY < 2.06 && Math.abs(localX) < .78) {
                        double margin = smooth((localY - .76) / .25) * smooth((2.06 - localY) / .38) * smooth((.78 - Math.abs(localX)) / .24);
                        neckSkin[at] = (byte) Math.round((bodySkin[at] & 255) * margin);
                    }
                }
            }
            if (targets.contains("neck")) {
                if (neck != null) neckSkin = seeded(neckSkin, neck, width, height, .22, "颈部", cancel);
                masks[PortraitLocalRefinement.NECK] = confirmed(neckSkin, "颈部");
            }
            if (targets.contains("hand")) {
                if (hand == null) throw new IOException("请在照片上点选手部皮肤。");
                if (masks[PortraitLocalRefinement.NECK] != null) {
                    for (int i = 0; i < PIXELS; i++) if ((neckSkin[i] & 255) > 16) bodySkin[i] = 0;
                }
                masks[PortraitLocalRefinement.HAND] = confirmed(seeded(bodySkin, hand, width, height, .23, "手部", cancel), "手部");
            }
        }
        check(cancel);
        return portrait.withToneBalance(new PortraitLocalRefinement.ToneBalance(amount, reference, index,
                sampled, masks, neck, hand));
    }

    private static byte[] faceCoverage(PhotoPortrait portrait, Geometry geometry, int width, int height,
            BooleanSupplier cancel) throws IOException {
        PhotoPortrait.Face face = geometry.face;
        if (portrait.globalSkinMask == null && face.skinMask == null) throw new IOException("请先识别面部皮肤。");
        PortraitPreviewFilter.Mask precise = PortraitPreviewFilter.mask(face, width, height);
        int sample = 0xff000000 | (face.skinR << 16) | (face.skinG << 8) | face.skinB;
        byte[] result = new byte[PIXELS];
        for (int y = 0; y < SIZE; y++) {
            check(cancel);
            for (int x = 0; x < SIZE; x++) {
                double nx = center(x), ny = center(y);
                if (!geometry.near(nx, ny)) continue;
                double selection = precise.weight(sample, nx, ny);
                if (portrait.globalSkinMask != null) selection = Math.min(selection, portrait.globalSkinMask.weight(nx, ny));
                result[y * SIZE + x] = (byte) Math.round(selection * 255);
            }
        }
        return result;
    }

    private static byte[] seeded(byte[] source, double[] point, int width, int height, double radius,
            String label, BooleanSupplier cancel) throws IOException {
        double shortSide = Math.min(width, height), ux = shortSide / width, uy = shortSide / height;
        int nearest = -1;
        double distance = .035;
        for (int y = 0; y < SIZE; y++) for (int x = 0; x < SIZE; x++) {
            int i = y * SIZE + x;
            if ((source[i] & 255) < 28) continue;
            double test = Math.hypot((center(x) - point[0]) / ux, (center(y) - point[1]) / uy);
            if (test < distance) { nearest = i; distance = test; }
        }
        if (nearest < 0) throw new IOException("未能确认" + label + "皮肤，请点选露出的" + label + "皮肤。");
        byte[] selected = new byte[PIXELS];
        boolean[] visited = new boolean[PIXELS];
        int[] queue = new int[PIXELS];
        queue[0] = nearest;
        visited[nearest] = true;
        for (int head = 0, tail = 1; head < tail; head++) {
            if ((head & 63) == 0) check(cancel);
            int at = queue[head], x = at % SIZE, y = at / SIZE;
            if ((source[at] & 255) <= 16) continue;
            double norm = Math.hypot((center(x) - point[0]) / ux, (center(y) - point[1]) / uy);
            if (norm >= radius) continue;
            selected[at] = (byte) Math.round((source[at] & 255) * smooth((radius - norm) / (radius * .35)));
            if (x > 0 && !visited[at - 1]) { visited[at - 1] = true; queue[tail++] = at - 1; }
            if (x + 1 < SIZE && !visited[at + 1]) { visited[at + 1] = true; queue[tail++] = at + 1; }
            if (y > 0 && !visited[at - SIZE]) { visited[at - SIZE] = true; queue[tail++] = at - SIZE; }
            if (y + 1 < SIZE && !visited[at + SIZE]) { visited[at + SIZE] = true; queue[tail++] = at + SIZE; }
        }
        return selected;
    }

    private static PhotoPortrait.BodySkinMask confirmed(byte[] mask, String label) throws IOException {
        int count = 0;
        for (byte sample : mask) if ((sample & 255) >= 24) count++;
        if (count < 8) throw new IOException("未能确认" + label + "皮肤，请检查选区或点选露出的皮肤。");
        return new PhotoPortrait.BodySkinMask(mask);
    }

    static Map<String, Object> skinDescription(PortraitLocalRefinement.SkinSelection value) {
        int zones = value == null ? 7 : value.zones;
        return SharedRuntime.map("active", value != null,
                "protection", value == null ? 58 : value.protection, "feather", value == null ? 26 : value.feather,
                "hairline", (zones & PortraitLocalRefinement.HAIRLINE) != 0,
                "features", (zones & PortraitLocalRefinement.FEATURES) != 0,
                "outline", (zones & PortraitLocalRefinement.OUTLINE) != 0);
    }

    static Map<String, Object> toneDescription(PortraitLocalRefinement.ToneBalance value) {
        if (value == null) return null;
        List<String> areas = new ArrayList<>();
        Map<String, Object> described = SharedRuntime.map("amount", value.amount,
                value.sampled ? "referenceRgb" : "faceRgb", value.referenceRgb,
                "faceIndex", value.faceIndex, "sampled", value.sampled, "targets", areas);
        if (value.neckPoint() != null) described.put("neck", list(value.neckPoint()));
        if (value.handPoint() != null) described.put("hand", list(value.handPoint()));
        for (int i = 0; i < AREAS.length; i++) if (value.area(i) != null) {
            areas.add(AREAS[i]);
            described.put(AREAS[i] + "Anchor", anchor(value.area(i)));
        }
        return described;
    }

    private static List<Double> anchor(PhotoPortrait.BodySkinMask mask) {
        double x = 0, y = 0, sum = 0;
        byte[] values = mask.copyCoverage();
        for (int i = 0; i < values.length; i++) {
            int amount = values[i] & 255;
            x += center(i % SIZE) * amount;
            y += center(i / SIZE) * amount;
            sum += amount;
        }
        return sum == 0 ? List.of() : List.of(x / sum, y / sum);
    }

    private static List<Double> list(double[] p) { return List.of(p[0], p[1]); }

    private static final class Geometry {
        final PhotoPortrait.Face face;
        final double width, height, rx, ry, sin, cos;

        Geometry(PhotoPortrait.Face face, int width, int height) {
            this.face = face;
            this.width = width;
            this.height = height;
            rx = face.rx * width;
            ry = face.ry * height;
            double angle = Math.toRadians(face.roll);
            sin = Math.sin(angle);
            cos = Math.cos(angle);
        }

        double x(double x, double y) { return (cos * (x - face.cx) * width + sin * (y - face.cy) * height) / rx; }
        double y(double x, double y) { return (-sin * (x - face.cx) * width + cos * (y - face.cy) * height) / ry; }
        boolean near(double x, double y) { return Math.abs(x(x, y)) < 1.65 && Math.abs(y(x, y)) < 1.65; }
    }

    private static boolean flag(Map<String, Object> v, String name, boolean fallback) throws IOException {
        if (!v.containsKey(name)) return fallback;
        Object raw = v.get(name);
        if (!(raw instanceof Boolean)) throw new IOException("人像开关无效。");
        return (Boolean) raw;
    }

    private static int dimension(Map<String, Object> v, String name) throws IOException {
        int value = SharedRuntime.integer(v, name, 0);
        if (value < 1 || value > 65535) throw new IOException("人像照片尺寸无效。");
        return value;
    }

    private static int percent(Map<String, Object> v, String name, int fallback) throws IOException {
        int value = SharedRuntime.integer(v, name, fallback);
        if (value < 0 || value > 100) throw new IOException("人像调节强度无效。");
        return value;
    }

    private static double coordinate(Object raw) throws IOException {
        if (!(raw instanceof Number)) throw new IOException("皮肤坐标无效。");
        double value = ((Number) raw).doubleValue();
        if (!Double.isFinite(value) || value < 0 || value > 1) throw new IOException("皮肤坐标无效。");
        return value;
    }

    private static double[] optionalPoint(Object raw) throws IOException {
        if (raw == null) return null;
        if (!(raw instanceof List) || ((List<?>) raw).size() != 2) throw new IOException("皮肤取样点无效。");
        List<?> point = (List<?>) raw;
        return new double[]{coordinate(point.get(0)), coordinate(point.get(1))};
    }

    private static int boundedGrid(double position) { return Math.max(0, Math.min(SIZE - 1, (int) (position * SIZE))); }
    private static double center(int position) { return (position + .5) / SIZE; }
    private static double clamp(double v) { return Math.max(0, Math.min(1, v)); }
    private static double smooth(double v) { double p = clamp(v); return p * p * (3 - 2 * p); }
    private static void check(BooleanSupplier cancel) throws InterruptedIOException {
        if (cancel.getAsBoolean() || Thread.currentThread().isInterrupted()) throw new InterruptedIOException("人像选区处理已取消。");
    }
}
