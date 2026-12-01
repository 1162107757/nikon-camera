package cc.huevia.shared;

import cc.huevia.ptp.PtpObjectInfo;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.GregorianCalendar;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.TimeZone;

/** Nikon GetObjectsMetaData (0x9434) provides compact rows, without original filenames. */
final class NikonHotspotCatalog {
    static final int MAX_ENTRIES = 20000;

    static Map<Long, PtpObjectInfo> photos(long storage, byte[] data) throws IOException {
        ByteBuffer bytes = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN);
        if (bytes.remaining() < 8) throw invalidMetadata();
        bytes.getInt(); // Catalog header.
        long count = Integer.toUnsignedLong(bytes.getInt());
        if (count > MAX_ENTRIES || bytes.remaining() != count * 16) throw invalidMetadata();
        Map<Long, PtpObjectInfo> photos = new LinkedHashMap<>();
        GregorianCalendar captureTime = new GregorianCalendar(TimeZone.getTimeZone("UTC"), Locale.ROOT);
        captureTime.setLenient(false);
        for (int index = 0; index < count; index++) {
            long handle = Integer.toUnsignedLong(bytes.getInt());
            long size = Integer.toUnsignedLong(bytes.getInt());
            bytes.get(); // Object flags.
            int second = Byte.toUnsignedInt(bytes.get());
            int minute = Byte.toUnsignedInt(bytes.get());
            int hour = Byte.toUnsignedInt(bytes.get());
            int day = Byte.toUnsignedInt(bytes.get());
            int month = Byte.toUnsignedInt(bytes.get());
            int year = Short.toUnsignedInt(bytes.getShort());
            int type = (int) (handle >>> 24);
            boolean raw = type == 9 || type == 10;
            if (!raw && type != 41 && type != 42) continue;
            String captured = "";
            if (year >= 1970 && year <= 2200) {
                try {
                    captureTime.clear();
                    captureTime.set(year, month - 1, day, hour, minute, second);
                    captureTime.getTimeInMillis();
                    captured = String.format(Locale.ROOT, "%04d%02d%02dT%02d%02d%02d",
                            year, month, day, hour, minute, second);
                } catch (IllegalArgumentException invalidDate) {
                    // A bad capture time should not hide an otherwise valid photo.
                }
            }
            String label = String.format(Locale.ROOT, "%08X.%s", handle, raw ? "NEF" : "JPG");
            PtpObjectInfo row = new PtpObjectInfo.Builder().storageId(storage)
                    .objectFormat(raw ? 0x380d : 0x3801).filename(label)
                    .compressedSize(size).captureDate(captured).build();
            if (photos.putIfAbsent(handle, row) != null) throw invalidMetadata();
        }
        return photos;
    }

    private static IOException invalidMetadata() {
        return new IOException("相机返回的照片目录数据不完整，请刷新后重试。");
    }
}
