import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/portrait_ai_controls.dart';
import 'package:huevia/retouch_workspace.dart';

import 'editor_color_workspace_test.dart' show frames;
import 'editor_menu_prototype_test.dart'
    show PrototypeMenuCore, openMenu, untilMenu;

PrototypeMenuCore _withoutDetections() {
  final core = PrototypeMenuCore();
  final info = core.portrait.snapshots['start']!['portrait'] as Json;
  info['faces'] = [];
  info['hasSkinMask'] = false;
  info['skinPixels'] = 0;
  return core;
}

Future<void> _openPortraitAi(WidgetTester tester, dynamic state) async {
  await tester.tap(find.text('人像').hitTestable());
  await untilMenu(tester, () => state.embeddedMenuCommit != null);
  await tester.tap(find.text('AI 精修').hitTestable());
  await untilMenu(
    tester,
    () => find.byType(PortraitAiControls).evaluate().isNotEmpty,
  );
  await frames(tester, count: 2);
}

void main() {
  for (final (size, scale) in [
    (const Size(400, 800), 1.0),
    (const Size(320, 568), 2.0),
    (const Size(568, 320), 1.3),
  ]) {
    testWidgets('whole photo AI has no zone or face prerequisite $size', (
      tester,
    ) async {
      final core = _withoutDetections();
      final menu = await openMenu(
        tester,
        suppliedCore: core,
        size: size,
        textScale: scale,
      );
      final initial = (menu.state.recipe as Recipe).clone().data;
      final routes = menu.routes.pushes;
      await _openPortraitAi(tester, menu.state);
      expect(find.byType(RetouchWorkspace), findsNothing);
      expect(find.text('开始精修').hitTestable(), findsOneWidget);
      expect(find.text('AI 精修').hitTestable(), findsOneWidget);
      expect(find.text('选择部位'), findsNothing);
      expect(find.text('重新识别人脸'), findsNothing);
      expect(find.text('手动框选人脸'), findsNothing);
      expect(find.text('精修强度'), findsNothing);
      expect(menu.routes.pushes, routes);
      expect(
        core.portrait.calls.where(
          (call) =>
              call.$1 == 'media.retouchAnalyze' ||
              call.$2['action'] == 'zones' ||
              call.$1 == 'media.retouchPatch',
        ),
        isEmpty,
      );
      expect(menu.state.recipe.data, initial);
      expect(menu.state.undo, isEmpty);
      await tester.binding.handlePopRoute();
      await frames(tester, count: 3);
      expect(find.byType(PortraitAiControls), findsNothing);
      expect(menu.state.recipe.data, initial);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('only choosing a local face tool starts face detection', (
    tester,
  ) async {
    final core = _withoutDetections();
    final menu = await openMenu(tester, suppliedCore: core);
    await _openPortraitAi(tester, menu.state);
    final faceCalls = core.portrait.calls.where(
      (call) => call.$1 == 'media.retouchAnalyze' && call.$2['mode'] == 'face',
    );
    expect(faceCalls, isEmpty);
    await tester.tap(
      find.byKey(const ValueKey('editor-portrait-section-0')).hitTestable(),
    );
    await untilMenu(
      tester,
      () => faceCalls.isNotEmpty && menu.state.embeddedMenuCommit != null,
    );
    expect(faceCalls, hasLength(1));
    expect(find.byType(RetouchWorkspace), findsOneWidget);
    await tester.tap(find.text('AI 精修').hitTestable());
    await untilMenu(
      tester,
      () => find.byType(PortraitAiControls).evaluate().isNotEmpty,
    );
    expect(faceCalls, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
