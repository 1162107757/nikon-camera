import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/photo_details.dart';

class _PhotoDetailsCore extends HueviaCore {
  final requestedPaths = <String>[];

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation != 'media.photoDetails') return {};
    final path = payload['path'] as String;
    requestedPaths.add(path);
    return path.endsWith('.nef')
        ? {
            'bytes': 28600000,
            'hasLocation': true,
            'latitude': 31.23456,
            'longitude': 121.45678,
            'capturedAt': '2026:12:01 09:12:34',
            'timeZone': '+08:00',
            'model': 'Nikon Z 6II',
            'aperture': 2.8,
            'exposureSeconds': 1 / 250,
            'iso': 400,
            'focalLength': 50,
            'whiteBalance': 0,
            'meteringMode': 5,
          }
        : {
            'bytes': 8400000,
            'width': 6048,
            'height': 4024,
            'hasLocation': false,
          };
  }
}

void main() {
  testWidgets(
    'Photo information keeps separate file sizes and uses linked RAW capture data',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final core = _PhotoDetailsCore();
      final app = AppState(core);
      addTearDown(app.dispose);
      const photo = Photo('/app/originals/jpeg.jpg', 'DSC_0042.JPG', {
        'width': 6048,
        'height': 4024,
        'rawSource': '/app/originals/raw.nef',
      });
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.4)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPhotoDetails(
                  context,
                  initial: PhotoDetails.local(photo),
                  details: readPhotoDetails(app, photo, ''),
                ),
                child: const Text('打开详情'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开详情'));
      await tester.pumpAndSettle();
      expect(find.text('JPEG · 8.4 MB · 6048 × 4024'), findsOneWidget);
      expect(find.text('关联 RAW 原片 · NEF · 28.6 MB'), findsOneWidget);
      expect(find.text('f/2.8 · 1/250 秒 · ISO 400 · 50 mm'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('GPS 坐标'),
        140,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('31.23456, 121.45678'), findsOneWidget);
      expect(find.text('2026-12-01 09:12:34 UTC+08:00'), findsOneWidget);
      expect(find.text('镜头'), findsNothing);
      expect(core.requestedPaths, [
        '/app/originals/jpeg.jpg',
        '/app/originals/raw.nef',
      ]);
      expect(tester.takeException(), isNull);
    },
  );
}
