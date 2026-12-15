import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'domain.dart';

const _frame = ui.Rect.fromLTRB(0, 0, 1, 1);
const _badRegion = AppFailure('请缩小选区，只保留要精修的部位。未发送照片。');
const _misaligned = AppFailure('生成结果与原部位无法对齐，已保留原来的效果。');
const _edge = 168;

Future<ui.Image> _decode(Uint8List bytes, {int? size}) async {
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: size,
    targetHeight: size,
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// The caller supplies an upright, uncropped render with all zone edits removed.
/// The same raster is previewed, then re-encoded by the native JPEG sanitizer.
class PortraitZoneCrop {
  PortraitZoneCrop._(this.region, this.image);
  final ui.Rect region;
  final ui.Image image;

  static Future<PortraitZoneCrop> create(
    Uint8List source,
    ui.Rect bounds,
    List<ui.Rect> otherFaces,
  ) async {
    if (bounds.isEmpty ||
        !bounds.isFinite ||
        bounds.intersect(_frame) != bounds) {
      throw _badRegion;
    }
    final original = await _decode(source);
    try {
      final w = original.width, h = original.height;
      final extent = max(bounds.width * w, bounds.height * h);
      final side = min((extent * 1.24).ceil(), min(w, h));
      // Never silently fall back to sending a whole photo or a tiny feature.
      if (extent < 24 || extent > side + .001 || side * side >= w * h * .9) {
        throw _badRegion;
      }
      final left = (bounds.center.dx * w - side / 2)
          .clamp(0, w - side)
          .toDouble();
      final top = (bounds.center.dy * h - side / 2)
          .clamp(0, h - side)
          .toDouble();
      final area = ui.Rect.fromLTRB(
        left / w,
        top / h,
        (left + side) / w,
        (top + side) / h,
      );
      final size = side.clamp(512, 1024);
      final masks = <ui.Rect>[];
      for (final face in otherFaces) {
        if (!face.isFinite || face.isEmpty) throw _badRegion;
        final overlap = face.inflate(face.shortestSide * .08).intersect(area);
        if (overlap.isEmpty) continue;
        if (overlap.overlaps(bounds)) {
          throw const AppFailure('选区内还有其他人脸，请缩小范围。未发送照片。');
        }
        masks.add(
          ui.Rect.fromLTRB(
            (overlap.left - area.left) / area.width * size,
            (overlap.top - area.top) / area.height * size,
            (overlap.right - area.left) / area.width * size,
            (overlap.bottom - area.top) / area.height * size,
          ).inflate(3),
        );
      }
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        original,
        ui.Rect.fromLTWH(left, top, side.toDouble(), side.toDouble()),
        ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
      for (final rect in masks) {
        canvas.drawRect(rect, ui.Paint()..color = const ui.Color(0xff808080));
      }
      final picture = recorder.endRecording();
      try {
        return PortraitZoneCrop._(area, await picture.toImage(size, size));
      } finally {
        picture.dispose();
      }
    } finally {
      original.dispose();
    }
  }

  Future<Uint8List> png() async {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) throw const AppFailure('无法准备局部预览，未发送照片。');
    return Uint8List.sublistView(bytes);
  }

  void dispose() => image.dispose();
}

Future<Uint8List> _sample(Uint8List jpeg) async {
  final image = await _decode(jpeg, size: _edge);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null || data.lengthInBytes != _edge * _edge * 4) {
      throw _misaligned;
    }
    return Uint8List.sublistView(data);
  } finally {
    image.dispose();
  }
}

/// Apply only the signed channel differences. Replacing the RGB pixels with
/// the downsampled model output would blur the original on a full-size export.
Future<Json> portraitZonePatch({
  required ui.Rect region,
  required Uint8List referenceJpeg,
  required Uint8List resultJpeg,
  required int width,
  required int height,
}) async {
  if (min(width, height) < _edge || (width - height).abs() > width * .01) {
    throw _misaligned;
  }
  final before = await _sample(referenceJpeg);
  final after = await _sample(resultJpeg);
  final rgb = Uint8List(_edge * _edge * 3);
  var total = 0, changed = 0, cursor = 0;
  for (int i = 0; i < before.length; i += 4) {
    var diff = 0;
    for (int c = 0; c < 3; c++) {
      final d = after[i + c] - before[i + c];
      rgb[cursor++] = (128 + d).clamp(0, 255);
      diff += d.abs();
    }
    total += diff;
    if (diff > 3 * 60) changed++;
  }
  if (total > rgb.length * 28 || changed > _edge * _edge * .08) {
    throw _misaligned;
  }
  // Compare local edge directions, not overall brightness. Check each tile
  // separately so a moved eye in otherwise unchanged skin cannot be hidden by
  // the high correlation of the rest of the crop.
  int luma(Uint8List p, int i) => (p[i] + 2 * p[i + 1] + p[i + 2]) ~/ 4;
  for (int y = 0; y < _edge; y += 42) {
    for (int x = 0; x < _edge; x += 42) {
      var aa = 0, bb = 0, ab = 0;
      for (int j = y; j < y + 39; j += 2) {
        for (int i = x; i < x + 39; i += 2) {
          final k = (j * _edge + i) * 4;
          for (final offset in const [12, _edge * 12]) {
            final a = luma(before, k + offset) - luma(before, k);
            final b = luma(after, k + offset) - luma(after, k);
            aa += a * a;
            bb += b * b;
            ab += a * b;
          }
        }
      }
      if (max(aa, bb) > 800 * 12 * 12 &&
          (ab <= 0 || ab < .48 * sqrt(aa * bb))) {
        throw _misaligned;
      }
    }
  }
  return {
    'left': region.left,
    'top': region.top,
    'right': region.right,
    'bottom': region.bottom,
    'width': _edge,
    'height': _edge,
    'rgb': base64Encode(rgb),
  };
}
