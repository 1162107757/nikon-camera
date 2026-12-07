package cc.huevia.sharedapp;

import android.graphics.BitmapFactory;
import android.media.ExifInterface;
import cc.huevia.album.RawDeveloper;
import java.io.File;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;

/** Reads file and EXIF headers on demand, without decoding the photo. */
final class NativePhotoDetails {
    private NativePhotoDetails() {}

    static Map<String, Object> read(File source, boolean raw) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("bytes", source.length());
        try {
            ExifInterface exif = new ExifInterface(source.getPath());
            copyText(exif, result, "Make", "make");
            copyText(exif, result, "Model", "model");
            copyText(exif, result, "LensModel", "lens");
            copyText(exif, result, "DateTimeOriginal", "capturedAt");
            copyText(exif, result, "OffsetTimeOriginal", "timeZone");
            copyText(exif, result, "Artist", "artist");
            copyText(exif, result, "Copyright", "copyright");
            copyNumber(exif, result, "FNumber", "aperture");
            copyNumber(exif, result, "ExposureTime", "exposureSeconds");
            copyNumber(exif, result, "PhotographicSensitivity", "iso");
            if (!result.containsKey("iso")) copyNumber(exif, result, "ISOSpeedRatings", "iso");
            copyNumber(exif, result, "FocalLength", "focalLength");
            copyNumber(exif, result, "FocalLengthIn35mmFilm", "equivalentFocalLength");
            copyNumber(exif, result, "ExposureBiasValue", "exposureBias");
            copyNumber(exif, result, "ExposureProgram", "exposureProgram");
            copyNumber(exif, result, "ExposureMode", "exposureMode");
            copyNumber(exif, result, "MeteringMode", "meteringMode");
            copyNumber(exif, result, "WhiteBalance", "whiteBalance");
            copyNumber(exif, result, "Flash", "flash");
            copyNumber(exif, result, "ColorSpace", "exifColorSpace");
            copyNumber(exif, result, "Orientation", "orientation");
            if (!raw) {
                String bits = exif.getAttribute("BitsPerSample");
                if (bits != null && bits.matches("[1-9][0-9]?(,\\s*[1-9][0-9]?)*")) {
                    String[] samples = bits.split(",\\s*");
                    int depth = Integer.parseInt(samples[0]);
                    boolean uniform = true;
                    for (String sample : samples) uniform &= depth == Integer.parseInt(sample);
                    if (uniform && depth <= 64) result.put("bitDepth", depth);
                }
            }
            float[] coordinates = new float[2];
            boolean located = exif.getLatLong(coordinates)
                    && Math.abs(coordinates[0]) <= 90 && Math.abs(coordinates[1]) <= 180;
            result.put("hasLocation", located);
            if (located) {
                result.put("latitude", (double) coordinates[0]);
                result.put("longitude", (double) coordinates[1]);
                double altitude = exif.getAltitude(Double.NaN);
                if (Double.isFinite(altitude)) result.put("altitude", altitude);
            }
        } catch (IOException | RuntimeException unreadable) {
            // File size and dimensions can still be shown for files without readable EXIF.
        }
        if (raw) {
            try {
                RawDeveloper.Info info = RawDeveloper.inspect(source);
                result.put("width", info.width);
                result.put("height", info.height);
                result.put("bitDepth", info.bits);
                result.putIfAbsent("orientation", info.exifOrientation);
                if (!info.make.isEmpty()) result.putIfAbsent("make", info.make);
                if (!info.model.isEmpty()) result.putIfAbsent("model", info.model);
            } catch (IOException unreadable) {
                // Keep the metadata that was independently readable.
            }
        } else {
            BitmapFactory.Options bounds = new BitmapFactory.Options();
            bounds.inJustDecodeBounds = true;
            BitmapFactory.decodeFile(source.getPath(), bounds);
            if (bounds.outWidth > 0 && bounds.outHeight > 0) {
                result.put("width", bounds.outWidth);
                result.put("height", bounds.outHeight);
            }
            if (bounds.outColorSpace != null) result.put("colorSpace", bounds.outColorSpace.getName());
        }
        return result;
    }

    private static void copyText(ExifInterface exif, Map<String, Object> to, String tag, String key) {
        String value = exif.getAttribute(tag);
        if (value != null && !value.trim().isEmpty()) to.put(key, value.trim());
    }

    private static void copyNumber(ExifInterface exif, Map<String, Object> to, String tag, String key) {
        double value = exif.getAttributeDouble(tag, Double.NaN);
        if (Double.isFinite(value)) to.put(key, value);
    }
}
