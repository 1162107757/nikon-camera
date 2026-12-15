package cc.huevia.ncp;

import java.io.DataInput;
import java.io.DataOutput;
import java.io.IOException;
import java.util.Arrays;
import java.util.Objects;

/** Source-coordinate state for skin selection corrections and independent tone balance. */
public final class PortraitLocalRefinement {
    private PortraitLocalRefinement() { }

    public static final int HAIRLINE = 1, FEATURES = 2, OUTLINE = 4;
    public static final int FACE = 0, NECK = 1, HAND = 2, AREA_COUNT = 3;

    public static final class SkinSelection {
        public final PhotoPortrait.BodySkinMask recognized, painted;
        public final int protection, feather, zones;

        public SkinSelection(PhotoPortrait.BodySkinMask recognized,
                PhotoPortrait.BodySkinMask painted, int protection, int feather, int zones) {
            this.recognized = Objects.requireNonNull(recognized);
            this.painted = Objects.requireNonNull(painted);
            this.protection = percent(protection);
            this.feather = percent(feather);
            if (zones < 0 || zones > 7) throw new IllegalArgumentException("边缘保护范围无效。");
            this.zones = zones;
        }

        void write(DataOutput out) throws IOException {
            writeMask(out, recognized);
            writeMask(out, painted);
            out.writeByte(protection);
            out.writeByte(feather);
            out.writeByte(zones);
        }

        static SkinSelection read(DataInput in) throws IOException {
            return new SkinSelection(readMask(in), readMask(in), in.readUnsignedByte(),
                    in.readUnsignedByte(), in.readUnsignedByte());
        }

        @Override public boolean equals(Object other) {
            if (!(other instanceof SkinSelection)) return false;
            SkinSelection value = (SkinSelection) other;
            return protection == value.protection && feather == value.feather && zones == value.zones
                    && recognized.equals(value.recognized) && painted.equals(value.painted);
        }

        @Override public int hashCode() { return Objects.hash(recognized, painted, protection, feather, zones); }
    }

    public static final class ToneBalance {
        public final int amount, referenceRgb, faceIndex;
        public final boolean sampled;
        private final PhotoPortrait.BodySkinMask[] coverage;
        private final double[] neck, hand;

        public ToneBalance(int amount, int referenceRgb, int faceIndex, boolean sampled,
                PhotoPortrait.BodySkinMask[] coverage, double[] neck, double[] hand) {
            this.amount = percent(amount);
            if (referenceRgb < 0 || referenceRgb > 0xffffff || faceIndex < 0 || faceIndex >= PhotoPortrait.MAX_FACES
                    || coverage == null || coverage.length != AREA_COUNT || Arrays.stream(coverage).allMatch(Objects::isNull)) {
                throw new IllegalArgumentException("肤色统一范围无效。");
            }
            this.referenceRgb = referenceRgb;
            this.faceIndex = faceIndex;
            this.sampled = sampled;
            this.coverage = coverage.clone();
            this.neck = point(neck);
            this.hand = point(hand);
        }

        public PhotoPortrait.BodySkinMask area(int area) { return coverage[area]; }
        public double[] neckPoint() { return neck == null ? null : neck.clone(); }
        public double[] handPoint() { return hand == null ? null : hand.clone(); }

        ToneBalance withFaceIndex(int index) {
            return index == faceIndex ? this : new ToneBalance(amount, referenceRgb, index, sampled, coverage, neck, hand);
        }

        void write(DataOutput out) throws IOException {
            out.writeByte(amount);
            out.writeInt(referenceRgb);
            out.writeByte(faceIndex);
            out.writeBoolean(sampled);
            for (PhotoPortrait.BodySkinMask mask : coverage) {
                out.writeBoolean(mask != null);
                if (mask != null) writeMask(out, mask);
            }
            writePoint(out, neck);
            writePoint(out, hand);
        }

        static ToneBalance read(DataInput in) throws IOException {
            int amount = in.readUnsignedByte(), reference = in.readInt(), face = in.readUnsignedByte();
            boolean sampled = readBoolean(in);
            PhotoPortrait.BodySkinMask[] areas = new PhotoPortrait.BodySkinMask[AREA_COUNT];
            for (int i = 0; i < AREA_COUNT; i++) if (readBoolean(in)) areas[i] = readMask(in);
            return new ToneBalance(amount, reference, face, sampled, areas, readPoint(in), readPoint(in));
        }

        @Override public boolean equals(Object other) {
            if (!(other instanceof ToneBalance)) return false;
            ToneBalance value = (ToneBalance) other;
            return amount == value.amount && referenceRgb == value.referenceRgb && faceIndex == value.faceIndex
                    && sampled == value.sampled && Arrays.equals(coverage, value.coverage)
                    && Arrays.equals(neck, value.neck) && Arrays.equals(hand, value.hand);
        }

        @Override public int hashCode() {
            return Objects.hash(amount, referenceRgb, faceIndex, sampled, Arrays.hashCode(coverage),
                    Arrays.hashCode(neck), Arrays.hashCode(hand));
        }
    }

    private static int percent(int value) {
        if (value < 0 || value > 100) throw new IllegalArgumentException("人像调节超出范围。");
        return value;
    }

    private static double[] point(double[] point) {
        if (point == null) return null;
        if (point.length != 2 || !unit(point[0]) || !unit(point[1])) throw new IllegalArgumentException("取样点无效。");
        return point.clone();
    }

    private static boolean unit(double value) { return Double.isFinite(value) && value >= 0 && value <= 1; }

    private static void writeMask(DataOutput out, PhotoPortrait.BodySkinMask mask) throws IOException {
        out.write(mask.copyCoverage());
    }

    private static PhotoPortrait.BodySkinMask readMask(DataInput in) throws IOException {
        int side = PhotoPortrait.BodySkinMask.SIZE;
        byte[] values = new byte[side * side];
        in.readFully(values);
        return new PhotoPortrait.BodySkinMask(values);
    }

    private static void writePoint(DataOutput out, double[] point) throws IOException {
        out.writeBoolean(point != null);
        if (point != null) { out.writeDouble(point[0]); out.writeDouble(point[1]); }
    }

    private static double[] readPoint(DataInput in) throws IOException {
        return readBoolean(in) ? new double[]{in.readDouble(), in.readDouble()} : null;
    }

    private static boolean readBoolean(DataInput in) throws IOException {
        int value = in.readUnsignedByte();
        if (value > 1) throw new IOException("人像编辑开关无效。");
        return value == 1;
    }
}
