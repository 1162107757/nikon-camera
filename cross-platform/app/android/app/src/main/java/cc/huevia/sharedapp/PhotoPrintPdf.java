package cc.huevia.sharedapp;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Locale;

/** Streams a document of upright, opaque RGB JPEG photos without retaining page pixels in memory. */
final class PhotoPrintPdf {
    static final class Paper {
        final double width, height, left, top, right, bottom, printWidth, printHeight;

        Paper(int width, int height, int left, int top, int right, int bottom) {
            this.width = width * 0.072;
            this.height = height * 0.072;
            this.left = left * 0.072;
            this.top = top * 0.072;
            this.right = right * 0.072;
            this.bottom = bottom * 0.072;
            printWidth = this.width - this.left - right * 0.072;
            printHeight = this.height - this.bottom - top * 0.072;
        }

        boolean isPrintable() {
            return width > 0 && height > 0 && left >= 0 && top >= 0 && right >= 0 && bottom >= 0 && printWidth > 0 && printHeight > 0;
        }

        Placement place(int imageWidth, int imageHeight, boolean fill) {
            return place(imageWidth, imageHeight, fill, false);
        }

        boolean canCenterOnPaper() {
            return isPrintable() && width > 2 * Math.max(left, right)
                    && height > 2 * Math.max(top, bottom);
        }

        Placement place(int imageWidth, int imageHeight, boolean fill, boolean centerOnPaper) {
            if (!isPrintable() || imageWidth < 1 || imageHeight < 1) throw new IllegalArgumentException("Invalid print layout");
            if (centerOnPaper && !fill && !canCenterOnPaper()) {
                throw new IllegalArgumentException("No page-centered printable area");
            }
            // A centered fit must respect the larger margin on both sides.
            // A centered fill must reach the farther edge of the printable area.
            double targetWidth = centerOnPaper
                    ? width - 2 * (fill ? Math.min(left, right) : Math.max(left, right)) : printWidth;
            double targetHeight = centerOnPaper
                    ? height - 2 * (fill ? Math.min(top, bottom) : Math.max(top, bottom)) : printHeight;
            double sx = targetWidth / imageWidth, sy = targetHeight / imageHeight;
            double scale = fill ? Math.max(sx, sy) : Math.min(sx, sy);
            double drawnWidth = imageWidth * scale, drawnHeight = imageHeight * scale;
            double centerX = centerOnPaper ? width / 2 : left + printWidth / 2;
            double centerY = centerOnPaper ? height / 2 : bottom + printHeight / 2;
            return new Placement(centerX - drawnWidth / 2, centerY - drawnHeight / 2, drawnWidth, drawnHeight);
        }
    }

    static final class Placement {
        final double x, y, width, height;
        Placement(double x, double y, double width, double height) {
            this.x=x;this.y=y;this.width=width;this.height=height;
        }
    }

    private final OutputStream output;
    private final Paper paper;
    private final long[] offsets;
    private final int pageCount;
    private final byte[] copyBuffer = new byte[65536];
    private int pagesWritten;
    private long position;

    PhotoPrintPdf(OutputStream output, Paper paper, int pageCount) throws IOException {
        if (pageCount < 1 || !paper.isPrintable()) throw new IllegalArgumentException("Invalid photo document");
        this.output = output;
        this.paper = paper;
        this.pageCount = pageCount;
        offsets = new long[Math.addExact(Math.multiplyExact(pageCount, 3), 3)];
        write("%PDF-1.4\n");
        byte[] binaryMarker = {'%', (byte) 0xE2, (byte) 0xE3, (byte) 0xCF, (byte) 0xD3, '\n'};
        output.write(binaryMarker);
        position += binaryMarker.length;
        begin(1);
        write("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
        begin(2);
        write("<< /Type /Pages /Count " + pageCount + " /Kids [");
        for (int page = 0; page < pageCount; page++) write(" " + (3 + 3 * page) + " 0 R");
        write(" ] >>\nendobj\n");
    }

    void writePhoto(File jpeg, int width, int height, boolean fill, Runnable checkCanceled) throws IOException {
        writePhoto(jpeg, width, height, fill, false, checkCanceled);
    }

    void writePhoto(File jpeg, int width, int height, boolean fill, boolean centerOnPaper, Runnable checkCanceled) throws IOException {
        if (pagesWritten >= pageCount || width < 1 || height < 1) throw new IllegalArgumentException("Invalid photo page");
        int page = 3 + 3 * pagesWritten;
        int image = page + 1, drawing = page + 2;
        begin(page);
        write("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 " + points(paper.width) + " "
                + points(paper.height) + "] /Resources << /XObject << /Photo " + image
                + " 0 R >> >> /Contents " + drawing + " 0 R >>\nendobj\n");
        begin(image);
        long length = Files.size(jpeg.toPath());
        write("<< /Type /XObject /Subtype /Image /Width " + width + " /Height " + height
                + " /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length " + length
                + " >>\nstream\n");
        try (InputStream input = Files.newInputStream(jpeg.toPath())) {
            long remaining = length;
            while (remaining > 0) {
                checkCanceled.run();
                int count = input.read(copyBuffer, 0, (int) Math.min(remaining, copyBuffer.length));
                if (count <= 0) throw new IOException("Printable image changed");
                output.write(copyBuffer, 0, count);
                position += count;
                remaining -= count;
            }
        }
        write("\nendstream\nendobj\n");
        Placement placement = paper.place(width,height,fill,centerOnPaper);
        String content = "q\n"
                + points(paper.left) + " " + points(paper.bottom) + " "
                + points(paper.printWidth) + " " + points(paper.printHeight) + " re W n\n"
                + points(placement.width) + " 0 0 " + points(placement.height) + " " + points(placement.x) + " " + points(placement.y)
                + " cm\n/Photo Do\nQ\n";
        begin(drawing);
        write("<< /Length " + content.length() + " >>\nstream\n" + content + "endstream\nendobj\n");
        pagesWritten++;
    }

    void finish() throws IOException {
        if (pagesWritten != pageCount) throw new IOException("Incomplete photo document");
        long crossReference = position;
        write("xref\n0 " + offsets.length + "\n0000000000 65535 f \n");
        for (int i = 1; i < offsets.length; i++) {
            if (offsets[i] >= 10_000_000_000L) throw new IOException("Photo document is too large");
            write(String.format(Locale.ROOT, "%010d 00000 n \n", offsets[i]));
        }
        write("trailer\n<< /Size " + offsets.length + " /Root 1 0 R >>\nstartxref\n"
                + crossReference + "\n%%EOF\n");
    }

    private void begin(int object) throws IOException {
        offsets[object] = position;
        write(object + " 0 obj\n");
    }

    private void write(String text) throws IOException {
        byte[] bytes = text.getBytes(StandardCharsets.US_ASCII);
        output.write(bytes);
        position += bytes.length;
    }

    private static String points(double value) {
        return String.format(Locale.ROOT, "%.4f", value);
    }
}
