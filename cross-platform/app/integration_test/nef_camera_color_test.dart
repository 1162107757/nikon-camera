import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:integration_test/integration_test.dart';

Future<Uint8List> analysis(String path) async {
  final codec = await ui.instantiateImageCodec(
    await File(path).readAsBytes(),
    targetWidth: 320,
    targetHeight: 213,
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      return (await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

double rmse(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var sum = 0.0;
  for (var p = 0; p < a.length; p += 4) {
    for (var c = 0; c < 3; c++) {
      final d = (a[p + c] - b[p + c]) / 255;
      sum += d * d;
    }
  }
  return math.sqrt(sum / (a.length / 4 * 3));
}

// Camera JPEG lens correction/crop and sharpening shift high-frequency detail.
// Compare colour with the same 3x3 spatial average used by the native fitter;
// retain the unaveraged pixel metric separately instead of claiming pixel parity.
double colourRmse(Uint8List a, Uint8List b) {
  const width = 320, height = 213;
  expect(a.length, width * height * 4);
  expect(b.length, a.length);
  var sum = 0.0;
  for (var y = 1; y < height - 1; y++) {
    for (var x = 1; x < width - 1; x++) {
      for (var c = 0; c < 3; c++) {
        var delta = 0;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final p = ((y + dy) * width + x + dx) * 4 + c;
            delta += a[p] - b[p];
          }
        }
        sum += math.pow(delta / (9 * 255), 2);
      }
    }
  }
  return math.sqrt(sum / ((width - 2) * (height - 2) * 3));
}

double light(Uint8List pixels) {
  var sum = 0.0;
  for (var p = 0; p < pixels.length; p += 4) {
    sum += .2126 * pixels[p] + .7152 * pixels[p + 1] + .0722 * pixels[p + 2];
  }
  return sum / (pixels.length / 4 * 255);
}

List<double> meanColourDifference(Uint8List a, Uint8List b) {
  final sums = [0, 0, 0];
  for (var p = 0; p < a.length; p += 4) {
    for (var c = 0; c < 3; c++) {
      sums[c] += a[p + c] - b[p + c];
    }
  }
  return [for (final sum in sums) (sum / (a.length / 4 * 255)).abs()];
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Real NEF defaults retain camera tone and RAW source detail', (
    tester,
  ) async {
    final core = HueviaCore();
    await core.initialize();
    final source = File('${core.root}/originals/nef-camera-tone.NEF');
    final reference = File('${core.root}/originals/nef-camera-reference.jpg');
    expect(source.existsSync() && reference.existsSync(), true);
    final sourceSha = sha256.convert(await source.readAsBytes()).toString();
    final referenceSha = sha256
        .convert(await reference.readAsBytes())
        .toString();
    final draft = await core.call('draft.load', {
      'owner': '',
      'path': source.path,
    });
    final outputs = <File>[];
    Future<Json> render(String op, Json settings) async {
      final result = await core.call(op, {
        'owner': '',
        'path': source.path,
        'settings': settings,
      });
      outputs.add(File(result['path'] as String));
      return result;
    }

    try {
      final neutral = await render('media.rawPreview', {
        'colorMode': 'NEUTRAL',
      });
      final camera = await render('media.rawPreview', {});
      final repeated = await render('media.rawPreview', {});
      final full = await render('media.rawDevelop', {});
      final darker = await render('media.rawPreview', {'exposure': -10});
      final neutralPixels = await analysis(neutral['path'] as String);
      final cameraPixels = await analysis(camera['path'] as String);
      final referencePixels = await analysis(reference.path);
      final fullPixels = await analysis(full['path'] as String);
      final before = colourRmse(neutralPixels, referencePixels);
      final after = colourRmse(cameraPixels, referencePixels);
      binding.reportData = {
        'sourceSha256': sourceSha,
        'defaultColorStatus': camera['rawColorStatus'],
        'neutralColourRmse3x3': before,
        'cameraColourRmse3x3': after,
        'neutralPixelRgbRmse': rmse(neutralPixels, referencePixels),
        'cameraPixelRgbRmse': rmse(cameraPixels, referencePixels),
        'neutralLuminance': light(neutralPixels),
        'cameraLuminance': light(cameraPixels),
        'referenceLuminance': light(referencePixels),
        'fullPreviewColourRmse3x3': colourRmse(fullPixels, cameraPixels),
        'fullReferenceColourRmse3x3': colourRmse(fullPixels, referencePixels),
        'fullPreviewMeanColourDifference': meanColourDifference(
          fullPixels,
          cameraPixels,
        ),
        'fullPreviewPixelRgbRmse': rmse(fullPixels, cameraPixels),
        'fullPreviewLuminanceDifference':
            (light(fullPixels) - light(cameraPixels)).abs(),
        'cameraPreview': base64Encode(
          await File(camera['path'] as String).readAsBytes(),
        ),
        'neutralPreview': base64Encode(
          await File(neutral['path'] as String).readAsBytes(),
        ),
      };
      expect(before, greaterThan(.2));
      expect(after, lessThan(.09));
      expect(after, lessThan(before * .35));
      expect(
        (light(cameraPixels) - light(referencePixels)).abs(),
        lessThan(.04),
      );
      expect(camera['rawColorStatus'], contains('近似还原'));
      expect(full['width'], 6064);
      expect(full['height'], 4040);
      expect(full['sourceSha'], sourceSha);
      expect(await analysis(repeated['path'] as String), cameraPixels);
      expect(colourRmse(fullPixels, referencePixels), lessThan(.09));
      for (final difference in meanColourDifference(fullPixels, cameraPixels)) {
        expect(difference, lessThan(.01));
      }
      expect((light(fullPixels) - light(cameraPixels)).abs(), lessThan(.01));
      expect(
        light(await analysis(darker['path'] as String)),
        lessThan(light(cameraPixels) - .03),
      );
      expect(sha256.convert(await source.readAsBytes()).toString(), sourceSha);
      expect(
        sha256.convert(await reference.readAsBytes()).toString(),
        referenceSha,
      );
      expect(
        await core.call('draft.load', {'owner': '', 'path': source.path}),
        draft,
      );
      final report = <String, dynamic>{
        'sourceSha256': sourceSha,
        'referenceSha256': referenceSha,
        'defaultColorStatus': camera['rawColorStatus'],
        'neutralColourRmse3x3': before,
        'cameraColourRmse3x3': after,
        'neutralPixelRgbRmse': rmse(neutralPixels, referencePixels),
        'cameraPixelRgbRmse': rmse(cameraPixels, referencePixels),
        'neutralLuminance': light(neutralPixels),
        'cameraLuminance': light(cameraPixels),
        'referenceLuminance': light(referencePixels),
        'fullPreviewColourRmse3x3': colourRmse(fullPixels, cameraPixels),
        'fullReferenceColourRmse3x3': colourRmse(fullPixels, referencePixels),
        'fullPreviewMeanColourDifference': meanColourDifference(
          fullPixels,
          cameraPixels,
        ),
        'fullPreviewPixelRgbRmse': rmse(fullPixels, cameraPixels),
        'fullPreviewLuminanceDifference':
            (light(fullPixels) - light(cameraPixels)).abs(),
        'width': full['width'],
        'height': full['height'],
        'sourceUnchanged': true,
        'draftUnchanged': true,
        'cachePixelEquality': true,
        'exposureStillEffective': true,
        'cameraPreview': base64Encode(
          await File(camera['path'] as String).readAsBytes(),
        ),
        'neutralPreview': base64Encode(
          await File(neutral['path'] as String).readAsBytes(),
        ),
      };
      binding.reportData = report;
      debugPrint(
        'HUEVIA_NEF_COLOR=${jsonEncode({...report}
          ..remove('cameraPreview')
          ..remove('neutralPreview'))}',
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    } finally {
      for (final file in outputs) {
        if (await file.exists()) await file.delete();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 12)));
}
