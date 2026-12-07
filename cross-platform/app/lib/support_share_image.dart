import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Places the published payment code and a human-readable note on one PNG.
/// The original QR payload stays intact. The payer enters the note manually.
Future<Uint8List> composeSupportSharePng({
  required Uint8List qrBytes,
  required String paymentNote,
  required String channelName,
}) async {
  if (!RegExp(r'^HV-[2-9A-HJ-NP-Z]{12}$').hasMatch(paymentNote) ||
      !const {'微信', '微信支付', '支付宝'}.contains(channelName)) {
    throw const FormatException('付款备注或收款方式无效。');
  }
  if (qrBytes.length > 512 * 1024 || !_paymentImageHeader(qrBytes)) {
    throw const FormatException('收款码须为 512 KiB 以内的 PNG 或 JPEG 图片。');
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(qrBytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? qr, rendered;
  ui.Picture? picture;
  final recorder = ui.PictureRecorder();
  ui.Paragraph? note, instruction;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width, height = descriptor.height;
    // Check before decoding so a tiny compressed input cannot allocate a huge
    // bitmap. Ordinary QR images retain every pixel, including their artwork.
    if (width <= 0 ||
        height <= 0 ||
        math.max(width, height) > 4096 ||
        width * height > 12 * 1024 * 1024) {
      throw const FormatException('收款码分辨率过大，无法生成分享图片。');
    }
    codec = await descriptor.instantiateCodec();
    if (codec.frameCount != 1) throw const FormatException('请选择静态收款码图片。');
    qr = (await codec.getNextFrame()).image;

    final longest = math.max(qr.width, qr.height);
    final up = math.max(1, 512 ~/ longest);
    // Very large codes can be sampled on an integer grid to bound the shared
    // image. Nearest-neighbour preserves hard module edges in both directions.
    final down = (longest + 2047) ~/ 2048;
    final scale = up / down;
    final qrWidth = (qr.width * scale).ceil(),
        qrHeight = (qr.height * scale).ceil();
    // Even a version 1 QR has 21 modules. An additional fifth of its short
    // edge on every side supplies at least four modules of white quiet zone.
    final quiet = math.max(32, (math.min(qrWidth, qrHeight) + 4) ~/ 5);
    final pageWidth = math.max(608, qrWidth + 2 * quiet);
    final left = (pageWidth - qrWidth) ~/ 2;
    final textWidth = pageWidth - 48.0;
    note = _caption(
      paymentNote,
      textWidth,
      (pageWidth * .063).clamp(34, 86).toDouble(),
      const ui.Color(0xff20241f),
      ui.FontWeight.w700,
    );
    instruction = _caption(
      '$channelName付款时，请手动填写上方备注。',
      textWidth,
      (pageWidth * .034).clamp(20, 46).toDouble(),
      const ui.Color(0xff51584f),
      ui.FontWeight.w400,
    );
    final noteY = (quiet + qrHeight + quiet).toDouble();
    final instructionY =
        noteY + note.height.ceil() + math.max(8, pageWidth ~/ 72);
    final pageHeight =
        (instructionY + instruction.height + math.max(28, pageWidth ~/ 20))
            .ceil();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
    canvas.save();
    canvas.translate(left.toDouble(), quiet.toDouble());
    canvas.scale(scale);
    canvas.drawImage(
      qr,
      ui.Offset.zero,
      ui.Paint()..filterQuality = ui.FilterQuality.none,
    );
    canvas.restore();
    canvas.drawParagraph(note, ui.Offset(24, noteY));
    canvas.drawParagraph(instruction, ui.Offset(24, instructionY));
    picture = recorder.endRecording();
    rendered = await picture.toImage(pageWidth, pageHeight);
    final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('无法编码付款备注图片。');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    if (recorder.isRecording) recorder.endRecording().dispose();
    rendered?.dispose();
    picture?.dispose();
    note?.dispose();
    instruction?.dispose();
    qr?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

bool _paymentImageHeader(Uint8List bytes) {
  if (bytes.length < 8) return false;
  if (bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) return true;
  const png = [137, 80, 78, 71, 13, 10, 26, 10];
  for (var i = 0; i < png.length; i++) {
    if (bytes[i] != png[i]) return false;
  }
  return true;
}

ui.Paragraph _caption(
  String text,
  double width,
  double size,
  ui.Color color,
  ui.FontWeight weight,
) {
  ui.Paragraph build(double fontSize) {
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.center,
        textDirection: ui.TextDirection.ltr,
        maxLines: 1,
        fontSize: fontSize,
      ),
    );
    builder.pushStyle(
      ui.TextStyle(color: color, fontWeight: weight, fontSize: fontSize),
    );
    builder.addText(text);
    return builder.build()..layout(ui.ParagraphConstraints(width: width));
  }

  final paragraph = build(size);
  if (paragraph.maxIntrinsicWidth <= width) return paragraph;
  final fittedSize = size * (width - 1) / paragraph.maxIntrinsicWidth;
  paragraph.dispose();
  return build(fittedSize);
}
