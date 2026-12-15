import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_live.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/theme.dart';

import 'camera_live_test.dart' show LiveCore, LiveState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LiveCore core;
  late LiveState state;

  setUp(() {
    root = Directory.systemTemp.createTempSync('huevia-plan-format-');
    core = LiveCore()..root = root.path;
    state = LiveState(core);
  });

  tearDown(() async {
    await state.controller.stop();
    state.dispose();
    await core.events.close();
    await root.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester tester, Finder target) async {
    for (var step = 0; step < 100; step++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (target.evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(target, findsWidgets);
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: CapturePlansPage(state: state),
      ),
    );
    await waitFor(tester, find.text('仅星标出片'));
  }

  Future<void> enable(WidgetTester tester) async {
    final button = find.text('启用此方案');
    await tester.scrollUntilVisible(
      button,
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(button);
    await waitFor(tester, find.textContaining(RegExp('已启用|请先停止边拍边传')));
  }

  for (final nikonQueue in [false, true]) {
    final expected = nikonQueue
        ? CameraLiveFormat.mixed
        : CameraLiveFormat.jpeg;
    testWidgets(
      'first plan uses active ${expected.name} reception for starred shots',
      (tester) async {
        core.nikonSendQueue = nikonQueue;
        await state.controller.startForWorkbench('project-one', '拍摄');
        expect(state.controller.receptionFormat, expected);
        await open(tester);
        final format = find.widgetWithText(ChoiceChip, expected.label);
        expect(tester.widget<ChoiceChip>(format).selected, isTrue);
        await tester.tap(find.text('仅星标出片'));
        await tester.pump();
        await enable(tester);
        final plan = await tester.runAsync(() => activeCapturePlan(state));
        expect(plan?.format, expected.name);
        expect(plan?.starredOnly, isTrue);
        expect(state.controller.active, isTrue);
        expect(state.controller.selectedFormat, CameraLiveFormat.jpeg);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'workbench RAW session rejects changing to idle JPEG preference',
    (tester) async {
      core.transport = 'usb';
      await state.controller.startForWorkbench(
        'project-one',
        '拍摄',
        receiveFormat: CameraLiveFormat.raw,
      );
      await open(tester);
      await tester.tap(find.text('JPEG'));
      await tester.pump();
      await enable(tester);
      expect(find.textContaining('请先停止边拍边传'), findsOneWidget);
      expect(await tester.runAsync(() => activeCapturePlan(state)), isNull);
      expect(state.controller.receptionFormat, CameraLiveFormat.raw);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'first look records the Nikon queue format in its project plan',
    () async {
      core.nikonSendQueue = true;
      await state.controller.startForWorkbench('project-one', '拍摄');
      final look = await applyCapturePlanLook(
        state,
        projectId: 'project-one',
        expected: null,
        presetId: '',
        strength: 100,
      );
      expect(look.format, CameraLiveFormat.mixed.name);
      expect(state.controller.selectedFormat, CameraLiveFormat.jpeg);
    },
  );
}
