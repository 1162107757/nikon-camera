import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'domain.dart';

const _pngMagic = [137, 80, 78, 71, 13, 10, 26, 10];
int _crc(Uint8List data) {
  var crc = 0xffffffff;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? 0xedb88320 ^ (crc >>> 1) : crc >>> 1;
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// A standards-compatible PNG text chunk carries the portable recipe with the card.
Uint8List embedRecipeCard(Uint8List png, Json bundle) {
  if (png.length < 20 ||
      !List.generate(8, (i) => png[i] == _pngMagic[i]).every((x) => x)) {
    throw const AppFailure('配方卡图片无效。');
  }
  final json = utf8.encode(jsonEncode(bundle));
  if (json.length > 2 * 1024 * 1024) {
    throw const AppFailure('配方较大，请减少包含的局部调节后重试。');
  }
  final payload = Uint8List.fromList([
    ...ascii.encode('HueviaRecipe'),
    0,
    ...ascii.encode(base64Encode(json)),
  ]);
  final type = ascii.encode('tEXt'), chunk = BytesBuilder();
  final size = ByteData(4)..setUint32(0, payload.length);
  chunk.add(size.buffer.asUint8List());
  chunk.add(type);
  chunk.add(payload);
  final crc = ByteData(4)
    ..setUint32(0, _crc(Uint8List.fromList([...type, ...payload])));
  chunk.add(crc.buffer.asUint8List());
  var at = 8;
  while (at + 12 <= png.length) {
    final length = ByteData.sublistView(png, at, at + 4).getUint32(0);
    if (length > png.length - at - 12) break;
    final name = ascii.decode(png.sublist(at + 4, at + 8));
    if (name == 'IEND') {
      return Uint8List.fromList([
        ...png.sublist(0, at),
        ...chunk.takeBytes(),
        ...png.sublist(at),
      ]);
    }
    at += length + 12;
  }
  throw const AppFailure('配方卡 PNG 数据不完整。');
}

Json readRecipeCard(Uint8List bytes) {
  if (bytes.length > 8 * 1024 * 1024) {
    throw const AppFailure('请选择小于 8 MB 的 Huevia 配方卡或配方包。');
  }
  if (bytes.length >= 8 &&
      List.generate(8, (i) => bytes[i] == _pngMagic[i]).every((x) => x)) {
    var at = 8;
    while (at + 12 <= bytes.length) {
      final length = ByteData.sublistView(bytes, at, at + 4).getUint32(0);
      if (length > bytes.length - at - 12) throw const AppFailure('配方卡数据不完整。');
      final type = ascii.decode(bytes.sublist(at + 4, at + 8));
      if (type == 'tEXt' && length > 13) {
        final payload = bytes.sublist(at + 8, at + 8 + length),
            zero = payload.indexOf(0);
        if (zero == 12 &&
            ascii.decode(payload.sublist(0, zero)) == 'HueviaRecipe') {
          final expected = ByteData.sublistView(
            bytes,
            at + 8 + length,
            at + 12 + length,
          ).getUint32(0);
          if (expected !=
              _crc(Uint8List.fromList([...ascii.encode(type), ...payload]))) {
            throw const AppFailure('配方卡校验失败，请重新获取原文件。');
          }
          final decoded = base64Decode(ascii.decode(payload.sublist(zero + 1)));
          if (decoded.length > 2 * 1024 * 1024) {
            throw const AppFailure('配方数据超过大小限制。');
          }
          return _bundle(jsonDecode(utf8.decode(decoded)));
        }
      }
      at += length + 12;
    }
    throw const AppFailure(
      '这张图片没有 Huevia 配方数据。聊天软件可能压缩了图片，请选择原图或配套的 .huevia 文件。',
    );
  }
  if (bytes.length > 2 * 1024 * 1024) throw const AppFailure('配方包过大。');
  try {
    return _bundle(jsonDecode(utf8.decode(bytes)));
  } on AppFailure {
    rethrow;
  } catch (_) {
    throw const AppFailure('请选择 Huevia 配方卡或 .huevia 配方文件。');
  }
}

Json _bundle(Object? value) {
  if (value is! Map ||
      value['kind'] != 'huevia.recipe' ||
      value['schema'] != 1 ||
      value['recipe'] is! Map ||
      value['preset'] is! String) {
    throw const AppFailure('此文件不是受支持的 Huevia 调色配方。');
  }
  return object(value);
}

Future<Uint8List> drawRecipeCard({
  required String before,
  required String after,
  required String name,
  required String summary,
  String camera = '',
}) async {
  Future<ui.Image> decode(String path) async {
    final codec = await ui.instantiateImageCodec(
      await File(path).readAsBytes(),
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  final first = await decode(before);
  ui.Image? second;
  try {
    second = await decode(after);
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
    const width = 1080.0, height = 1000.0;
    canvas.drawColor(const Color(0xfff7f6f1), BlendMode.src);
    void image(ui.Image image, Rect rect) {
      paintImage(
        canvas: canvas,
        rect: rect,
        image: image,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
      );
    }

    image(first, const Rect.fromLTWH(32, 32, 506, 660));
    image(second, const Rect.fromLTWH(542, 32, 506, 660));
    void text(
      String value,
      double x,
      double y,
      double size, {
      Color color = const Color(0xff252b25),
      FontWeight weight = FontWeight.normal,
      double max = 1000,
    }) {
      final p = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(color: color, fontSize: size, fontWeight: weight),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: max);
      p.paint(canvas, Offset(x, y));
    }

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(48, 48, 132, 46),
        const Radius.circular(23),
      ),
      Paint()..color = const Color(0xdd202820),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(558, 48, 132, 46),
        const Radius.circular(23),
      ),
      Paint()..color = const Color(0xdd202820),
    );
    text('调整前', 66, 54, 25, color: Colors.white);
    text('调整后', 576, 54, 25, color: Colors.white);
    text(name, 40, 726, 42, weight: FontWeight.w500);
    text(summary, 40, 806, 27, color: const Color(0xff62695e));
    text('HUEVIA · 可导入调色配方', 40, 934, 24);
    if (camera.isNotEmpty) {
      text(camera, 610, 934, 21, max: 430, color: const Color(0xff62695e));
    }
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(width.toInt(), height.toInt());
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        if (bytes == null) throw const AppFailure('无法生成配方卡。');
        return bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  } finally {
    first.dispose();
    second?.dispose();
  }
}
