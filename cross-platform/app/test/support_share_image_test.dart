import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/support_share_image.dart';

// A real 21-module QR encoding "HUEVIA", without a pre-existing quiet zone.
final qr = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABUAAAAVAQAAAACBbJg7AAAAX0lEQVR4nAFUAKv/AAEEAAJ8OfACyFAgAgC4AAIAIAACOODgAAFUAAD/r/gA7dYgACdV8ACoKYgABgXwAWHeMQD/LgABAZMkAnwUmALIGPACAGZAAEWTEAI4UyAAAc0Y7Q4X0cFnsEsAAAAASUVORK5CYII=',
);
final jpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAALAAcDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFAEBAAAAAAAAAAAAAAAAAAAABf/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AJEAuKf/2Q==',
);
final tooWide = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAEAEAAAABCAIAAAA+gZcVAAAAKElEQVR42u3BQQEAAAQEMBrJc2lEV8NjW0+2AAAAAAAAAAAAAACA9w5EugEMQO+hrQAAAABJRU5ErkJggg==',
);
const note = 'HV-23456789ABCD';

Future<({int width, int height, Uint8List rgba})> decode(
  Uint8List bytes,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return (
        width: image.width,
        height: image.height,
        rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Future<Uint8List> compose(
  Uint8List image, {
  String label = '微信',
  String code = note,
}) => composeSupportSharePng(
  qrBytes: image,
  paymentNote: code,
  channelName: label,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preserves every QR module and four white modules on all sides; readable captions are below', () async {
    final original = await decode(qr), png = await compose(qr);
    expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final page = await decode(png), w = page.width;
    int pixel(int x, int y) => page.rgba[(y * w + x) * 4];
    final first = page.rgba.indexOf(0) ~/ 4;
    final top = first ~/ w, left = first % w;
    var right = w - 1;
    while (pixel(right, top) == 255) {
      right--;
    }
    final scale = (right - left + 1) ~/ original.width;
    expect(scale, greaterThan(0));
    final bottom = top + scale * original.height, margin = scale * 4;
    expect([
      left,
      w - 1 - right,
      top,
    ], everyElement(greaterThanOrEqualTo(margin)));
    final codeBottom = bottom + margin;
    for (var y = 0; y < codeBottom; y++) {
      for (var x = 0; x < w; x++) {
        final inside = y >= top && y < bottom && x >= left && x <= right;
        final expected = inside
            ? original.rgba[(((y - top) ~/ scale) * original.width +
                      (x - left) ~/ scale) *
                  4]
            : 255;
        final offset = (y * w + x) * 4;
        if (page.rgba[offset] != expected ||
            page.rgba[offset + 1] != expected ||
            page.rgba[offset + 2] != expected ||
            page.rgba[offset + 3] != 255) {
          fail('QR pixel or quiet zone changed at ($x, $y)');
        }
      }
    }
    var textBands = 0, previousInk = false;
    for (var y = codeBottom; y < page.height; y++) {
      var ink = false;
      for (var x = 0; x < w && !ink; x++) {
        ink = pixel(x, y) < 180;
      }
      if (ink && !previousInk) textBands++;
      previousInk = ink;
    }
    expect(textBands, greaterThanOrEqualTo(2));
    expect(previousInk, isFalse);
  });

  test(
    'also accepts a rectangular JPEG for Alipay and emits an opaque PNG',
    () async {
      final png = await compose(jpeg, label: '支付宝'), output = await decode(png);
      expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      expect(output.rgba[3], 255);
      expect(output.height, greaterThan(output.width));
    },
  );

  test(
    'rejects invalid notes, channel, image types and memory limits',
    () async {
      for (final bad in ['1234', 'HV-OOOOOOOOOOOO', '$note ']) {
        await expectLater(compose(qr, code: bad), throwsFormatException);
      }
      await expectLater(compose(qr, label: ''), throwsFormatException);
      await expectLater(compose(Uint8List(12)), throwsFormatException);
      await expectLater(
        compose(Uint8List(512 * 1024 + 1)),
        throwsFormatException,
      );
      await expectLater(compose(tooWide), throwsFormatException);
    },
  );
}
