import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/editing_viewport.dart';
import 'package:huevia/split_compare.dart';

Future<String> _frame(
  Directory directory,
  String name,
  Size size,
  Color color,
) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(size.width.toInt(), size.height.toInt());
  picture.dispose();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('${directory.path}/$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    return file.path;
  } finally {
    image.dispose();
  }
}

Future<void> _load(String path) async {
  final ready = Completer<void>();
  final stream = FileImage(File(path)).resolve(const ImageConfiguration());
  final listener = ImageStreamListener((image, _) {
    image.dispose();
    ready.complete();
  }, onError: (error, stack) => ready.completeError(error, stack));
  stream.addListener(listener);
  try {
    await ready.future;
  } finally {
    stream.removeListener(listener);
  }
}

void main() {
  testWidgets('AI fit uses a smaller decode and zoom requests the full file', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('ai-fit-');
    final transform = TransformationController();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      transform.dispose();
      tester.binding.imageCache.clear();
      tester.binding.imageCache.clearLiveImages();
      directory.deleteSync(recursive: true);
    });
    const size = Size(720, 480);
    final path = (await tester.runAsync(() async {
      final path = await _frame(directory, 'result', size, Colors.blue);
      await _load(path);
      return path;
    }))!;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 360,
            height: 320,
            child: SplitCompare(
              effect: path,
              effectSize: size,
              effectPreviewWidth: 360,
              transformationController: transform,
            ),
          ),
        ),
      ),
    );
    final image = find.descendant(
      of: find.byType(SplitCompare),
      matching: find.byType(Image),
    );
    expect(tester.widget<Image>(image).image, isA<ResizeImage>());
    final rect = tester.getRect(image);
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    transform.value = Matrix4.diagonal3Values(2, 2, 1);
    viewer.onInteractionUpdate!(ScaleUpdateDetails(scale: 2));
    await tester.pump();
    expect(tester.widget<Image>(image).image, FileImage(File(path)));
    expect(tester.getRect(image).size, rect.size * 2);
    expect(tester.getSize(image), rect.size);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Workbench keeps photo edges and zoom stable across preview sizes',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'workbench-framing-',
      );
      final transform = TransformationController();
      final viewport = EditingViewportState();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        transform.dispose();
        tester.binding.imageCache.clear();
        tester.binding.imageCache.clearLiveImages();
        directory.deleteSync(recursive: true);
      });

      const settledSize = Size(128, 83);
      const interactiveSize = Size(64, 42);
      const croppedSize = Size(80, 80);
      final (settled, interactive, cropped) = (await tester.runAsync(() async {
        final settled = await _frame(
          directory,
          'settled',
          settledSize,
          Colors.red,
        );
        final interactive = await _frame(
          directory,
          'interactive',
          interactiveSize,
          Colors.green,
        );
        final cropped = await _frame(
          directory,
          'cropped',
          croppedSize,
          Colors.blue,
        );
        for (final path in [settled, interactive, cropped]) {
          await _load(path);
        }
        return (settled, interactive, cropped);
      }))!;

      Future<void> show(String path, Size size, String composition) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: SizedBox(
                width: 360,
                height: 320,
                child: SplitCompare(
                  effect: path,
                  effectSize: size,
                  framingIdentity: composition,
                  enabled: composition == 'uncropped',
                  original: settled,
                  viewportState: viewport,
                  transformationController: transform,
                  keepFitOnResize: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      List<Rect> photoEdges() => [
        for (final image in find.byType(RawImage).evaluate())
          tester.getRect(
            find.byElementPredicate((element) => element == image),
          ),
      ];

      await show(settled, settledSize, 'uncropped');
      final fit = photoEdges().first;
      expect(fit.width, 360);
      expect(
        fit.height,
        closeTo(360 * settledSize.height / settledSize.width, .01),
      );
      expect(photoEdges(), [fit, fit]);

      await show(interactive, interactiveSize, 'uncropped');
      expect(
        tester.widgetList<RawImage>(find.byType(RawImage)).first.image!.width,
        64,
      );
      expect(photoEdges(), [fit, fit]);

      transform.value = Matrix4.diagonal3Values(2, 2, 1)
        ..setTranslationRaw(-80, -40, 0);
      await tester.pump();
      final zoomed = photoEdges();
      expect(zoomed.first.width, 720);
      final matrix = transform.value.clone();

      await show(settled, settledSize, 'uncropped');
      expect(photoEdges(), zoomed);
      expect(transform.value, matrix);

      transform.value = Matrix4.identity();
      await tester.pump();
      await show(cropped, croppedSize, 'cropped');
      final crop = photoEdges().single;
      expect(crop.size, const Size.square(320));
      expect(crop.center, fit.center);
    },
  );
}
