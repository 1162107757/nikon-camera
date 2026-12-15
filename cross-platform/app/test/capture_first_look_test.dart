import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/capture_first_look.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';
import 'package:path/path.dart' as p;

class _LookCore extends HueviaCore {
  final calls = <(String, Json)>[];
  int sequence = 0;
  bool failPreview = false;

  @override
  Future<Json> call(
    String operation, [
    Json data = const {},
    String? jobId,
  ]) async {
    calls.add((operation, data));
    if (operation == 'source.inspect') {
      return {'sourceSha': p.basenameWithoutExtension(data['path'] as String)};
    }
    if (operation == 'media.reviewPreview') {
      if (failPreview) throw const AppFailure('预览生成失败');
      final file = File(p.join(root, 'previews', '${++sequence}.jpg'));
      await file.parent.create(recursive: true);
      await File(data['path'] as String).copy(file.path);
      return {'path': file.path};
    }
    throw StateError('Unexpected call $operation');
  }
}

void main() {
  late Directory root;
  late AppState state;
  late _LookCore core;
  late Photo photo;
  const project = 'project-a', other = 'project-b';
  final presetId = 'a' * 64;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('huevia-first-look-');
    core = _LookCore()..root = root.path;
    state = AppState(core)
      ..session = {
        'user': {'id': 'tester'},
      }
      ..presets = [
        Preset({'id': presetId, 'displayName': '街拍'}),
      ];
    final jpeg = await File(
      '../../app/src/main/assets/preset-showcase/neon-street.jpg',
    ).readAsBytes();
    final source = File(
      p.join(root.path, 'originals', '${sha256.convert(jpeg)}.jpg'),
    );
    await source.parent.create();
    await source.writeAsBytes(jpeg);
    photo = Photo(source.path, 'DSC01.JPG', {});
    state.photos = [photo];
    await CreativeStore(state).update((data) {
      data['plans'] = [
        {
          'id': 'saved_event',
          'name': '摄影沙龙',
          'preset': presetId,
          'strength': 90,
          'edge': 2048,
          'format': 'jpeg',
          'prefix': 'EVENT',
          'watermark': true,
          'signature': 'Studio',
          'starredOnly': true,
        },
      ];
      data['activePlan'] = 'saved_event';
    });
  });

  tearDown(() async {
    state.dispose();
    try {
      await root.delete(recursive: true);
    } on PathAccessException catch (failure) {
      if (!Platform.isWindows || failure.osError?.errorCode != 32) rethrow;
    }
  });

  Future<void> until(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < 160; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
    }
    expect(condition(), isTrue);
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => openCaptureFirstLook(
                context,
                state,
                photo,
                projectId: project,
              ),
              child: const Text('打开定色'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开定色'));
    await until(
      tester,
      () => find.byKey(const Key('first-look-preset')).evaluate().isNotEmpty,
    );
  }

  final saveKey = find.byKey(const Key('first-look-apply'));
  bool canApply(WidgetTester tester) =>
      saveKey.evaluate().isNotEmpty &&
      tester.widget<FilledButton>(saveKey).onPressed != null;

  testWidgets(
    'rotating and scrolling controls keeps the photo and apply button in view',
    (tester) async {
      state.presets = [
        Preset({
          'id': presetId,
          'displayName': '海边日落与暮色 · Portrait Amber 尼康样片长名称测试',
        }),
      ];
      await open(tester);
      await until(tester, () => canApply(tester));
      await tester.pumpAndSettle();
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final preview = find.byKey(const Key('first-look-preview'));
      final slider = find.byKey(const Key('first-look-strength'));
      final comparison = find.byType(SegmentedButton<bool>);
      for (final size in const [
        Size(320, 568),
        Size(568, 320),
        Size(800, 360),
        Size(768, 1024),
        Size(1024, 768),
      ]) {
        final landscape = size.width > size.height;
        tester.view.physicalSize = size;
        tester.view.padding = FakeViewPadding(
          top: 24,
          bottom: 18,
          left: landscape ? 32 : 0,
          right: landscape ? 12 : 0,
        );
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await tester.pumpAndSettle();
        final imageBounds = tester.getRect(preview);
        expect(imageBounds.height, greaterThan(100));
        expect(imageBounds.left, greaterThanOrEqualTo(landscape ? 32 : 0));
        expect(
          tester.getRect(saveKey).bottom,
          lessThanOrEqualTo(size.height - 18),
        );
        if (landscape) {
          expect(imageBounds.right, lessThan(tester.getRect(slider).left));
        }
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        expect(slider.hitTestable(), findsOneWidget);
        expect(saveKey.hitTestable(), findsOneWidget);
        expect(tester.getRect(preview), imageBounds);
        expect(
          tester.getRect(comparison).overlaps(tester.getRect(slider)),
          isFalse,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.tap(saveKey);
      await until(tester, () => saveKey.evaluate().isEmpty);
    },
  );

  testWidgets(
    'compares original JPEG and saves only the confirmed strength for this project',
    (tester) async {
      await open(tester);
      await until(tester, () => canApply(tester));
      await tester.tap(find.text('机内原图'));
      await tester.pump();
      expect(
        tester.widget<Image>(find.byType(Image).last).image,
        isA<ResizeImage>(),
      );
      final slider = tester.widget<Slider>(
        find.byKey(const Key('first-look-strength')),
      );
      slider.onChanged!(65);
      await until(tester, () => canApply(tester));
      final rendered = core.calls
          .lastWhere((c) => c.$1 == 'media.reviewPreview')
          .$2;
      expect(rendered['recipe']['strength'], 65);
      expect(rendered['recipe']['presetId'], presetId);
      expect(rendered['path'], photo.path);
      expect(rendered['snapshot'], true);
      await tester.tap(saveKey);
      await until(tester, () => saveKey.evaluate().isEmpty);
      final updated = await tester.runAsync(
        () => activeCapturePlan(state, projectId: project),
      );
      final original = await tester.runAsync(
        () => activeCapturePlan(state, projectId: other),
      );
      expect(updated!.strength, 65);
      expect(updated.edge, 2048);
      expect(updated.data['signature'], 'Studio');
      expect(updated.starredOnly, true);
      expect(original!.strength, 90);
      expect(
        core.calls.where(
          (c) => c.$1.startsWith('draft.') || c.$1 == 'media.export',
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'camera colors bypass failed preset preview and retain output settings',
    (tester) async {
      core.failPreview = true;
      await open(tester);
      await until(
        tester,
        () => find.textContaining('重试预览').evaluate().isNotEmpty,
      );
      expect(canApply(tester), isFalse);
      final picker = tester.widget<DropdownButton<String>>(
        find.byKey(const Key('first-look-preset')),
      );
      picker.onChanged!('');
      await tester.pump();
      expect(find.byType(Slider), findsNothing);
      expect(canApply(tester), true);
      await tester.tap(saveKey);
      await until(tester, () => saveKey.evaluate().isEmpty);
      final updated = await tester.runAsync(
        () => activeCapturePlan(state, projectId: project),
      );
      expect(updated!.preset, '');
      expect(updated.watermark, true);
      expect(updated.prefix, 'EVENT');
      expect(updated.edge, 2048);
    },
  );
}
