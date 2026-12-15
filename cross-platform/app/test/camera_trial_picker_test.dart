import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera.dart';
import 'package:huevia/camera_photo_origin.dart';
import 'package:huevia/camera_trial_picker.dart';
import 'package:huevia/camera_trial_store.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';
import 'package:path/path.dart' as p;

import 'camera_navigation_test.dart' show NavigationCameraCore;

void main() {
  testWidgets('a verified receive can be reviewed, then explicitly saved', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('huevia-trial-picker-');
    final state = AppState(HueviaCore()..root = root.path);
    final store = CameraTrialStore(state);
    final write = CameraTrialWrite(
      id: 'verified-write',
      presetSha: 'a' * 64,
      presetName: '青灰旧巷',
      format: 'NP3',
      cameraId: 'b' * 64,
      photoCameraIds: ['c' * 64],
      model: 'Nikon Z6 II',
      slot: 'C2',
      writtenAt: DateTime.now().subtract(const Duration(minutes: 1)),
    );
    final originals = Directory(p.join(root.path, 'originals'))..createSync();
    final jpeg = File(
      '../../app/src/main/assets/preset-showcase/rainy-tokyo.jpg',
    ).readAsBytesSync();
    final file = File(p.join(originals.path, '${sha256.convert(jpeg)}.jpg'))
      ..writeAsBytesSync(jpeg);
    addTearDown(() {
      state.dispose();
      root.deleteSync(recursive: true);
    });

    await tester.runAsync(
      () => store.recordSlot(
        operationId: write.id,
        cameraId: write.cameraId,
        slot: write.slot,
        verifiedAt: write.writtenAt,
        write: write,
      ),
    );
    bool? didSave;
    var openedSync = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => didSave = await openCameraTrialPicker(
              context,
              state,
              write,
              openSync: () async {
                openedSync++;
                state.photos = [
                  Photo(
                    file.path,
                    'DSC_5084.JPG',
                    receivedCameraPhotoInfo(
                      {},
                      cameraId: write.photoCameraIds.single,
                      descriptor: 'd' * 64,
                      storage: 1,
                      trusted: true,
                      capturedAt: write.writtenAt
                          .add(const Duration(seconds: 20))
                          .toUtc()
                          .toIso8601String(),
                    ),
                  ),
                ];
              },
            ),
            child: const Text('记录试拍'),
          ),
        ),
      ),
    );

    Future<void> reach(Finder target) async {
      for (var attempt = 0; attempt < 50; attempt++) {
        await tester.pump(const Duration(milliseconds: 30));
        if (target.evaluate().isNotEmpty) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      expect(target, findsOneWidget);
    }

    await tester.tap(find.text('记录试拍'));
    await reach(find.text('去同步接收'));
    expect(find.text('还没收到试拍照片'), findsOneWidget);
    await tester.ensureVisible(find.text('去同步接收'));
    await tester.tap(find.text('去同步接收'));
    await reach(find.text('DSC_5084.JPG'));
    expect(openedSync, 1);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '保存试拍'))
          .onPressed,
      isNull,
    );
    expect(
      (await tester.runAsync(() => store.read(write.presetSha)))!.samples,
      isEmpty,
    );

    await tester.ensureVisible(find.text('DSC_5084.JPG'));
    await tester.tap(find.text('DSC_5084.JPG'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text('保存试拍'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await reach(find.text('记录试拍'));
    for (var attempt = 0; attempt < 25 && didSave == null; attempt++) {
      await tester.pump(const Duration(milliseconds: 30));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(
      didSave,
      true,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((widget) => widget.data)
          .join(' | '),
    );

    final reopened = await tester.runAsync(() => store.read(write.presetSha));
    expect(reopened!.pending, isNull);
    expect(reopened.samples.single.filename, 'DSC_5084.JPG');
    expect(reopened.samples.single.write.slot, 'C2');
    expect(store.fileFor(reopened.samples.single).existsSync(), isTrue);
  });

  testWidgets('trial sync loads camera photos outside the home sync tab', (
    tester,
  ) async {
    final core = NavigationCameraCore();
    final state = AppState(core);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => CameraPage(state: state, trialSync: true),
              ),
            ),
            child: const Text('打开同步'),
          ),
        ),
      ),
    );
    expect(state.cameraVisible.value, isFalse);
    await tester.tap(find.text('打开同步'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(core.pages, 1);
    core.page.complete({'items': [], 'nextOffset': 0, 'hasMore': false});
    await tester.pumpAndSettle();
    await tester.tap(find.text('返回选照片'));
    await tester.pumpAndSettle();
    expect(find.text('打开同步'), findsOneWidget);
    expect(core.cancelled, isEmpty);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
}
