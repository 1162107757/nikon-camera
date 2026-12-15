import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_trial_store.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/legacy_preset_details.dart';
import 'package:huevia/theme.dart';

import 'camera_slots_ui_test.dart' show SlotsTestCore;

class _TrialCore extends SlotsTestCore {
  final photoCameraId = 'a' * 64;
  final written = DateTime.now().subtract(const Duration(minutes: 2));

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) {
    if (operation == 'library.inspect') return Future.value({});
    return super.call(operation, payload, jobId);
  }

  @override
  Json outcome([String? requestedPhase]) {
    final value = super.outcome(requestedPhase);
    return {
      ...value,
      'action': {
        ...object(value['action']),
        'confirmationId': 'nonce',
        'kind': 'write',
        'targetLabel': 'C2',
        'trialCameraId': 'b' * 64,
        'trustedPhotoCameraId': photoCameraId,
        'model': 'Nikon Z 6_2',
        'time': written.millisecondsSinceEpoch,
        'sourceSha256': 'd' * 64,
      },
    };
  }
}

Future<void> _visible(WidgetTester tester, Finder target) async {
  for (var attempt = 0; attempt < 170; attempt++) {
    await tester.pump(const Duration(milliseconds: 25));
    if (target.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  expect(target, findsOneWidget);
}

void main() {
  late Directory root;
  late _TrialCore core;
  late AppState state;
  late Photo photo;
  final preset = Preset({
    'id': 'd' * 64,
    'displayName': '青灰旧巷',
    'fileFormat': 'NCP',
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('huevia-trial-flow-');
    core = _TrialCore()..root = root.path;
    state = AppState(core)
      ..session = {
        'user': {'id': 'tester'},
      };
    final jpeg = await File(
      '../../app/src/main/assets/preset-showcase/rainy-tokyo.jpg',
    ).readAsBytes();
    final digest = sha256.convert(jpeg);
    final folder = await Directory('${root.path}/originals').create();
    final original = await File('${folder.path}/$digest.jpg')
        .writeAsBytes(jpeg);
    photo = Photo(original.path, 'DSC_5084.JPG', {
      'cameraSource': {
        'cameraId': core.photoCameraId,
        'trusted': true,
        'capturedAt': core.written
            .add(const Duration(seconds: 20))
            .toIso8601String(),
        'receivedAt': DateTime.now().millisecondsSinceEpoch,
      },
    });
  });

  tearDown(() async {
    state.dispose();
    try {
      await root.delete(recursive: true);
    } on PathAccessException catch (failure) {
      // The Windows test renderer can retain a mapped JPEG until it exits.
      if (!Platform.isWindows || failure.osError?.errorCode != 32) rethrow;
    }
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(390, 844),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: LegacyPresetDetails(
          state: state,
          preset: preset,
          onShare: () {},
          onCategory: () {},
          onRemove: () {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> writeSlot(WidgetTester tester, Finder result) async {
    await tester.tap(find.byKey(const ValueKey('preset-detail-import-camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('camera-slot-202')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('camera-slot-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认写入此槽位'));
    await _visible(tester, result);
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets(
    'confirmed C2 write releases the slot lease before picking and opens saved sample offline',
    (tester) async {
      state.photos = [
        photo,
        Photo(photo.path, 'OTHER.JPG', {
          'cameraSource': {'cameraId': 'e' * 64, 'trusted': true},
        }),
      ];
      await open(tester);
      final record = find.byKey(const ValueKey('camera-slot-start-trial'));
      await writeSlot(tester, record);
      await tester.tap(record);
      final tile = find.byKey(ValueKey('camera-trial-photo-${photo.id}'));
      await _visible(tester, tile);
      expect(
        core.calls.where((call) => call.$1 == 'camera.slots.close'),
        hasLength(1),
      );
      expect(find.text('OTHER.JPG'), findsNothing);
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pump();
      await tester.tap(find.text('保存试拍'));
      final saved = find.widgetWithText(ListTile, photo.name);
      await _visible(tester, saved);
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('预设详情'), findsOneWidget);
      final photoCalls = core.calls.length;
      await tester.ensureVisible(saved);
      await tester.tap(saved);
      await _visible(tester, find.text('试拍样片'));
      await tester.pumpAndSettle();
      expect(find.text('当时槽位'), findsOneWidget);
      expect(find.text('C2'), findsOneWidget);
      expect(
        core.calls
            .skip(photoCalls)
            .where((call) => call.$1.startsWith('camera.')),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      PaintingBinding.instance.imageCache.clearLiveImages();
      PaintingBinding.instance.imageCache.clear();
      await tester.pump();
    },
  );

  testWidgets(
    'later keeps a pending trial, refresh offers newly received original',
    (tester) async {
      await open(tester);
      final later = find.text('稍后试拍');
      await writeSlot(tester, later);
      await tester.tap(later);
      final continuation = find.text('继续试拍');
      await _visible(tester, continuation);
      await tester.pumpAndSettle();
      await tester.ensureVisible(continuation);
      await tester.tap(continuation);
      await _visible(tester, find.text('还没收到试拍照片'));
      await tester.pumpAndSettle();
      state.photos = [photo];
      await tester.tap(find.text('刷新照片'));
      await _visible(
        tester,
        find.byKey(ValueKey('camera-trial-photo-${photo.id}')),
      );
    },
  );

  testWidgets(
    'trial preview and saved sample fit a short landscape display with insets',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final write = CameraTrialWrite(
        id: 'landscape',
        presetSha: preset.id,
        presetName: '青灰旧巷 · 十二月傍晚蓝调人像自定义版本',
        format: 'NCP',
        cameraId: core.photoCameraId,
        model: 'Nikon Z 6_2',
        slot: 'C2',
        writtenAt: core.written,
      );
      await tester.runAsync(
        () => CameraTrialStore(state).recordSlot(
          operationId: write.id,
          cameraId: write.cameraId,
          slot: write.slot,
          verifiedAt: write.writtenAt,
          write: write,
        ),
      );
      photo = Photo(photo.path, 'DSC_5084_傍晚人像_长文件名测试.JPG', photo.info);
      state.photos = [photo];
      await open(tester, size: const Size(320, 568));
      final resume = find.text('继续试拍');
      await _visible(tester, resume);
      await tester.ensureVisible(resume);
      await tester.pumpAndSettle();
      await tester.tap(resume);
      final tile = find.byKey(ValueKey('camera-trial-photo-${photo.id}'));
      await _visible(tester, tile);
      await tester.pumpAndSettle();
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text('保存试拍').hitTestable(), findsOneWidget);
      tester.view.physicalSize = const Size(568, 320);
      tester.view.padding = tester.view.viewPadding = const FakeViewPadding(
        left: 36,
        right: 16,
        bottom: 16,
      );
      await tester.pumpAndSettle();
      final preview = find.byWidgetPredicate(
        (widget) => widget is Image && widget.fit == BoxFit.contain,
      );
      final picture = tester.getRect(preview);
      final save = find.text('保存试拍');
      expect(picture.left, greaterThanOrEqualTo(36));
      expect(picture.top, greaterThanOrEqualTo(60));
      expect(picture.height, greaterThan(100));
      expect(picture.bottom, lessThanOrEqualTo(tester.getTopLeft(save).dy));
      expect(save.hitTestable(), findsOneWidget);
      expect(find.text('返回预设').hitTestable(), findsOneWidget);
      await tester.tap(save);
      await _visible(tester, find.text('预设详情'));
      await tester.pumpAndSettle();
      final saved = find.widgetWithText(ListTile, photo.name);
      await _visible(tester, saved);
      await tester.ensureVisible(saved);
      await tester.pumpAndSettle();
      await tester.tap(saved);
      await _visible(tester, find.text('试拍样片'));
      await tester.pumpAndSettle();
      final shown = tester.getRect(preview);
      expect(shown.left, greaterThanOrEqualTo(36));
      expect(shown.bottom, lessThanOrEqualTo(304));
      await tester.scrollUntilVisible(find.text('拍摄时间'), 100);
      expect(tester.getRect(preview), shown);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      PaintingBinding.instance.imageCache.clearLiveImages();
      PaintingBinding.instance.imageCache.clear();
    },
  );

  testWidgets(
    'unknown write offers read-only reconciliation before trial entry',
    (tester) async {
      core.phase = 'resultUnknown';
      await open(tester);
      await writeSlot(tester, find.text('只读核对相机'));
      expect(
        find.byKey(const ValueKey('camera-slot-start-trial')),
        findsNothing,
      );
      await tester.tap(find.text('只读核对相机'));
      await _visible(
        tester,
        find.byKey(const ValueKey('camera-slot-start-trial')),
      );
      expect(
        core.calls.where((call) => call.$1 == 'camera.slots.execute'),
        hasLength(1),
      );
    },
  );
}
