import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_workbench_layout.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/editor_color_panel.dart';
import 'package:huevia/editor_menu_model.dart';
import 'package:huevia/editing_viewport.dart';
import 'package:huevia/curve_control.dart';
import 'package:huevia/legacy_color_controls.dart';
import 'package:huevia/retouch_workspace.dart';
import 'package:huevia/retouch_original_controls.dart';
import 'package:huevia/split_compare.dart';
import 'package:huevia/theme.dart';

import 'editor_color_workspace_test.dart' show ColorWorkspaceCore, frames;
import 'editor_realtime_preview_test.dart' show RealtimeCore, RealtimeState;
import 'retouch_workspace_test.dart' show PortraitMenuCore;
import 'selection_editor_test.dart' show seed;

class PrototypeMenuCore extends ColorWorkspaceCore {
  PrototypeMenuCore() {
    root = Directory(root).resolveSymbolicLinksSync();
    portrait = PortraitMenuCore(root);
    File('$root/previews/portrait.png').writeAsBytesSync(RealtimeCore.png);
    const names = [
      '亮度',
      '曝光',
      '对比度',
      '高光',
      '阴影',
      '白色',
      '黑色',
      '色温',
      '色调',
      '饱和度',
      '自然饱和度',
      '清晰度',
      '锐化',
      '明度降噪',
      '彩色降噪',
      '颗粒',
      '暗角',
    ];
    final parameters = schema['parameters'] as List;
    for (var i = 0; i < names.length; i++) {
      (parameters[i] as Json)['label'] = names[i];
    }
  }
  late final PortraitMenuCore portrait;
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'draft.load') {
      return {
        'sourceSha': 'fixture-sha',
        'recipe': Recipe().data..['localData'] = 'start',
      };
    }
    if (op == 'local.describe') {
      return {
        'localData': payload['localData'] ?? 'start',
        'sha256': 'fixture',
        'regions': [],
      };
    }
    if (op == 'local.seedRegion') return {'seed': seed()};
    if (op == 'media.borderInfo') return {'model': 'Nikon Z 6II'};
    if (op.startsWith('media.retouch') ||
        op.startsWith('toneCards.') ||
        op == 'media.localPreview') {
      final result = await portrait.call(op, payload, jobId);
      return result['path'] == null
          ? result
          : {...result, 'width': 1, 'height': 1};
    }
    return super.call(op, payload, jobId);
  }
}

class MenuRoutes extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
  }
}

Future<void> untilMenu(
  WidgetTester tester,
  bool Function() ready, {
  String? reason,
}) async {
  for (var i = 0; i < 70 && !ready(); i++) {
    await frames(tester, count: 1);
  }
  expect(ready(), true, reason: reason);
}

Future<
  ({
    PrototypeMenuCore core,
    dynamic state,
    EditingViewportState viewport,
    MenuRoutes routes,
  })
>
openMenu(
  WidgetTester tester, {
  Size size = const Size(400, 800),
  double textScale = 1,
  bool workbench = false,
  PrototypeMenuCore? suppliedCore,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = suppliedCore ?? PrototypeMenuCore(),
      viewport = EditingViewportState(),
      routes = MenuRoutes();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('cc.huevia/events'),
        (_) async => null,
      );
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.dark),
      navigatorObservers: [routes],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: EditorPage(
        state: RealtimeState(core),
        photo: Photo(core.source.path, 'menu.png', const {
          'width': 1,
          'height': 1,
        }),
        viewportState: viewport,
        workbench: workbench
            ? EditorWorkbenchChrome(
                filmstrip: const SizedBox(key: Key('menu-test-filmstrip')),
                controller: EditorWorkbenchController(),
                onEditing: () {},
              )
            : null,
      ),
    ),
  );
  final dynamic editor = tester.state(find.byType(EditorPage));
  await untilMenu(
    tester,
    () =>
        editor.restored == true &&
        editor.preview != null &&
        editor.rendering == false &&
        find.byType(SplitCompare).evaluate().length == 1,
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await frames(tester, count: 3);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cc.huevia/events'),
          null,
        );
    if (Directory(core.root).existsSync()) {
      await tester.runAsync(() async {
        try {
          await Directory(core.root).delete(recursive: true);
        } on FileSystemException {
          /* Pending disposable previews can retire later. */
        }
      });
    }
  });
  return (core: core, state: editor, viewport: viewport, routes: routes);
}

void zoomMenu(WidgetTester tester) {
  final view = tester.widget<InteractiveViewer>(
    find
        .descendant(
          of: find.byType(SplitCompare),
          matching: find.byType(InteractiveViewer),
        )
        .first,
  );
  view.transformationController!.value = Matrix4.identity()
    ..setEntry(0, 0, 2)
    ..setEntry(1, 1, 2)
    ..setEntry(0, 3, -70)
    ..setEntry(1, 3, -60);
}

Future<void> menuTool(WidgetTester tester, int id) async {
  final target = find.byKey(ValueKey('editor-menu-tool-$id'));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await frames(tester, count: 3);
}

void main() {
  testWidgets(
    'portrait workbench direction applies visible fill on the first real drag',
    (tester) async {
      final h = await openMenu(
        tester,
        workbench: true,
        size: const Size(390, 740),
        textScale: 1.25,
      );
      final portrait = h.core.portrait;
      await tester.tap(find.byKey(const ValueKey('workbench-mode-8')));
      final more = find.text('更多人像工具');
      final fold = find.byKey(
        const PageStorageKey('workbench-portrait-details-更多人像工具'),
      );
      await untilMenu(
        tester,
        () =>
            fold.evaluate().isNotEmpty &&
            tester.widget<ExpansionTile>(fold).enabled,
      );
      await tester.ensureVisible(more);
      await tester.pump();
      await tester.tap(more.hitTestable());
      final lightPad = find.byType(RetouchOriginalLightPad);
      await untilMenu(tester, () => lightPad.evaluate().isNotEmpty);
      await frames(tester, count: 5);
      await untilMenu(
        tester,
        () =>
            tester.widget<RetouchOriginalLightPad>(lightPad).onChanged != null,
        reason:
            'An enabled face should allow light direction before adding fill',
      );
      await Scrollable.ensureVisible(tester.element(lightPad), alignment: .5);
      await frames(tester, count: 2);
      final viewport = tester.getRect(
        find.byKey(const Key('workbench-portrait-scroll')),
      );
      expect(
        viewport.contains(tester.getCenter(lightPad)),
        isTrue,
        reason:
            'Light pad ${tester.getRect(lightPad)} should be inside $viewport',
      );
      List<Json> directionEdits() => [
        for (final (operation, args) in portrait.calls)
          if (operation == 'media.retouchChange' &&
              args['action'] == 'face' &&
              object(args['value']).containsKey('LIGHT_X'))
            object(args['value']),
      ];
      final center = tester.getCenter(lightPad);
      await tester.tapAt(center);
      await frames(tester, count: 2);
      expect(directionEdits(), isEmpty);
      expect(
        tester.widget<RetouchOriginalLightPad>(lightPad).onChanged,
        isNotNull,
      );
      final drag = await tester.startGesture(tester.getCenter(lightPad));
      await drag.moveBy(
        const Offset(24, -16),
        timeStamp: const Duration(milliseconds: 25),
      );
      await frames(tester, count: 2);
      expect(directionEdits(), isNotEmpty);
      await drag.up(timeStamp: const Duration(milliseconds: 45));
      await untilMenu(tester, () {
        final pad = tester.widget<RetouchOriginalLightPad>(lightPad);
        return pad.onChanged != null && pad.x > 0 && pad.y < 0;
      });
      expect(directionEdits().first['FILL'], 30);
      expect(directionEdits().first['LIGHT_X'], greaterThan(0));
      expect(directionEdits().first['LIGHT_Y'], lessThan(0));
      final firstCount = directionEdits().length;
      await tester.tapAt(tester.getCenter(lightPad) + const Offset(-22, 17));
      await untilMenu(tester, () {
        final pad = tester.widget<RetouchOriginalLightPad>(lightPad);
        return pad.onChanged != null && pad.x < 0 && pad.y > 0;
      });
      expect(directionEdits().length, greaterThan(firstCount));
      expect(directionEdits().last.containsKey('FILL'), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('system Back returns from the ordinary inline colour panel', (
    tester,
  ) async {
    await openMenu(tester);
    await tester.tap(find.text('调节'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('editor-adjustment-group-light')));
    await tester.pump();
    await menuTool(tester, -5);
    expect(find.byType(CurveControl), findsOneWidget);
    await tester.binding.handlePopRoute();
    await untilMenu(tester, () => find.byType(CurveControl).evaluate().isEmpty);
    expect(find.byType(EditorPage), findsOneWidget);
    expect(find.byKey(const Key('editor-menu-tool--5')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'workbench secondary, footer and system Back return to the same advanced list',
    (tester) async {
      await openMenu(tester, workbench: true, size: const Size(960, 560));
      final adjustment = find.byKey(const Key('workbench-mode-1'));
      await tester.tap(adjustment);
      await tester.pump();
      await tester.tap(find.byKey(const Key('workbench-adjustment-section-3')));
      await tester.pump();
      final curves = find.byKey(const Key('workbench-advanced-tool--5'));
      Future<void> openCurves() async {
        await tester.ensureVisible(curves);
        await tester.tap(curves.hitTestable());
        await untilMenu(
          tester,
          () => find.byType(CurveControl).evaluate().isNotEmpty,
        );
      }

      await openCurves();
      expect(tester.widget<TextButton>(adjustment).onPressed, isNotNull);
      await tester.tap(adjustment);
      await untilMenu(tester, () => curves.evaluate().isNotEmpty);
      expect(find.byType(CurveControl), findsNothing);
      await openCurves();
      await tester.binding.handlePopRoute();
      await untilMenu(tester, () => curves.evaluate().isNotEmpty);
      expect(find.byType(CurveControl), findsNothing);
      expect(find.byKey(const Key('menu-test-filmstrip')), findsOneWidget);
      final subject = find.byKey(const Key('workbench-advanced-tool--12'));
      await tester.ensureVisible(subject);
      await tester.tap(subject.hitTestable());
      final subjectPanel = find.text('智能局部预设');
      await untilMenu(tester, () => subjectPanel.evaluate().isNotEmpty);
      expect(tester.widget<TextButton>(adjustment).onPressed, isNotNull);
      final back = find.byType(WorkbenchSubtoolBack).hitTestable();
      expect(back, findsOneWidget);
      expect(find.byTooltip('返回上一级').hitTestable(), findsOneWidget);
      expect(find.byType(EditorToolBackButton), findsNothing);
      final header = find.ancestor(
        of: subjectPanel,
        matching: find.byType(WorkbenchToolHeader),
      );
      expect(header, findsOneWidget);
      final theme = Theme.of(tester.element(header));
      final expected = WorkbenchColors(theme.brightness);
      expect(theme.colorScheme.surface, expected.surface);
      expect(theme.colorScheme.primary, expected.accent);
      await tester.tap(back);
      await untilMenu(tester, () => subject.evaluate().isNotEmpty);
      expect(subjectPanel, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'workbench brush, gradients and patch use workbench headers and return to advanced',
    (tester) async {
      await openMenu(tester, workbench: true, size: const Size(960, 560));
      await tester.tap(find.byKey(const Key('workbench-mode-1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('workbench-adjustment-section-3')));
      await tester.pump();

      final inspector = find.byKey(const Key('workbench-tool-inspector'));
      final headers = find.descendant(
        of: inspector,
        matching: find.byType(WorkbenchToolHeader),
      );
      for (final (index, title, control) in [
        (-8, '选区画笔', find.byKey(const Key('workbench-selection-apply'))),
        (-10, '线性渐变', find.byKey(const ValueKey('legacy-apply'))),
        (-11, '径向渐变', find.byKey(const ValueKey('legacy-apply'))),
        (-9, '修补', find.text('移除最后一个修补')),
      ]) {
        final entry = find.byKey(ValueKey('workbench-advanced-tool-$index'));
        await tester.ensureVisible(entry);
        await tester.tap(entry.hitTestable());
        final headerTitle = find.descendant(
          of: headers,
          matching: find.text(title),
        );
        await untilMenu(
          tester,
          () => headerTitle.hitTestable().evaluate().isNotEmpty,
          reason: '$title did not open in the workbench inspector',
        );
        expect(headerTitle.hitTestable(), findsOneWidget);
        expect(
          find.descendant(of: inspector, matching: control),
          findsOneWidget,
        );
        expect(entry, findsNothing);
        expect(find.byType(EditorToolBackButton), findsNothing);
        expect(find.byTooltip('返回项目列表'), findsNothing);
        final back = find.descendant(
          of: headers,
          matching: find.byType(WorkbenchSubtoolBack),
        );
        expect(back, findsOneWidget);
        expect(find.byTooltip('返回上一级').hitTestable(), findsOneWidget);
        await tester.tap(back.hitTestable());
        await untilMenu(
          tester,
          () => entry.evaluate().isNotEmpty,
          reason: '$title did not return to the advanced tools',
        );
        expect(headerTitle, findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  test('all seventeen adjustment parameters remain available exactly once', () {
    final all = EditorAdjustmentGroup.values
        .expand((g) => g.items)
        .where((i) => i >= 0)
        .toList();
    expect(all.toSet(), Set<int>.from(List.generate(17, (i) => i)));
    expect(all.length, 17);
    expect(EditorAdjustmentGroup.light.items.take(6), [1, 2, 3, 4, 5, 6]);
    expect(EditorAdjustmentGroup.color.items, containsAll([-6, -2]));
    expect(
      EditorAdjustmentGroup.values.expand((g) => g.items),
      isNot(contains(-9)),
    );
  });

  testWidgets(
    'group changes keep the same photo state, framing and native preview',
    (tester) async {
      final h = await openMenu(tester);
      final size = tester.getSize(find.byType(SplitCompare));
      await tester.tap(find.text('调节'));
      await tester.pump();
      zoomMenu(tester);
      await tester.pump();
      final element = tester.element(find.byType(SplitCompare));
      final focus = h.viewport.focus, zoom = h.viewport.zoom;
      final native = h.core.returnedFrames.length;
      for (final group in ['color', 'detail', 'local', 'light']) {
        await tester.tap(
          find.byKey(ValueKey('editor-adjustment-group-$group')),
        );
        await tester.pump();
        expect(tester.element(find.byType(SplitCompare)), same(element));
        expect(tester.getSize(find.byType(SplitCompare)), size);
        expect(h.viewport.zoom, closeTo(zoom, 1e-6));
        expect(h.viewport.focus, focus);
      }
      expect(h.core.returnedFrames.length, native);
      expect(h.routes.pushes, 1);
      expect(find.text('补光'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'curves and HSL edit in place and retain edits when closing the lower panel',
    (tester) async {
      final h = await openMenu(tester);
      await tester.tap(find.text('调节'));
      await tester.pump();
      final element = tester.element(find.byType(SplitCompare));
      final size = tester.getSize(find.byType(SplitCompare));
      zoomMenu(tester);
      await tester.pump();
      final zoom = h.viewport.zoom;
      await menuTool(tester, -5);
      expect(find.byType(CurveControl), findsOneWidget);
      expect(h.state.embeddedTool, isNull);
      final curve = tester.widget<CurveControl>(find.byType(CurveControl));
      curve.onStart();
      curve.onChanged([
        [0, 0, 128, 170, 255, 255],
        ...curve.curves.skip(1),
      ]);
      curve.onEnd?.call();
      await frames(tester);
      await tester.tap(find.byKey(const Key('editor-inline-color-back')));
      await tester.pump();
      expect((h.state.recipe.data['curves'] as List).first, [
        0,
        0,
        128,
        170,
        255,
        255,
      ]);
      await tester.tap(find.byKey(const Key('editor-adjustment-group-color')));
      await tester.pump();
      await menuTool(tester, -6);
      final hsl = tester.widget<LegacyHslControls>(
        find.byType(LegacyHslControls),
      );
      hsl.onStart?.call();
      final values = List<int>.from(hsl.values)..[4] = 25;
      hsl.onChanged(values);
      hsl.onEnd?.call();
      await frames(tester);
      await tester.tap(find.byKey(const Key('editor-inline-color-back')));
      await tester.pump();
      expect((h.state.recipe.data['hsl'] as List)[4], 25);
      expect(tester.element(find.byType(SplitCompare)), same(element));
      expect(tester.getSize(find.byType(SplitCompare)), size);
      expect(h.viewport.zoom, closeTo(zoom, 1e-6));
      expect(h.routes.pushes, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'portrait has persistent categories and returns to adjustments with focus retained',
    (tester) async {
      final h = await openMenu(tester);
      await tester.tap(find.text('调节'));
      await tester.pump();
      zoomMenu(tester);
      await tester.pump();
      final focus = h.viewport.focus, zoom = h.viewport.zoom;
      final size = h.state.editorPhotoViewportSize as Size;
      await tester.tap(find.text('人像').hitTestable());
      await untilMenu(
        tester,
        () =>
            find.byType(EditorPortraitMenuPanel).evaluate().isNotEmpty &&
            h.state.embeddedMenuCommit != null,
      );
      expect(
        find.byKey(const Key('editor-portrait-section-3')),
        findsOneWidget,
      );
      expect(find.text('自然精修'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('editor-photo-viewport'))),
        size,
      );
      for (final section in [1, 0, 4, 1, 3]) {
        await tester.tap(
          find.byKey(ValueKey('editor-portrait-section-$section')),
        );
        await frames(tester, count: 2);
        await untilMenu(tester, () => h.state.embeddedMenuCommit != null);
        expect(find.text('调节').hitTestable(), findsOneWidget);
        expect(h.viewport.zoom, closeTo(zoom, 1e-5));
        expect(h.viewport.focus.dx, closeTo(focus.dx, 1e-5));
        expect(h.viewport.focus.dy, closeTo(focus.dy, 1e-5));
        final utilities = tester.widgetList<RetouchOriginalUtilityButton>(
          find.byType(RetouchOriginalUtilityButton),
        );
        expect(
          utilities.where((button) => button.icon == 'undo'),
          hasLength(1),
        );
        expect(
          utilities.where((button) => button.icon == 'redo'),
          hasLength(1),
        );
        expect(utilities.where((button) => button.icon == 'fit'), hasLength(1));
        expect(
          utilities.where((button) => button.icon == 'compare'),
          hasLength(1),
        );
        if (section == 4) {
          expect(
            utilities.any((button) => button.semanticLabel == '撤销修补'),
            true,
          );
          expect(utilities.any((button) => button.icon == 'brush'), false);
        }
      }
      await tester.tap(find.text('调节').hitTestable());
      await untilMenu(
        tester,
        () => h.state.embeddedTool == null && h.state.managingTools == false,
      );
      expect(h.state.tab, 1);
      expect(h.routes.pushes, 1);
      expect(h.viewport.zoom, closeTo(zoom, 1e-5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('portrait changes are committed before switching the main tool', (
    tester,
  ) async {
    final h = await openMenu(tester);
    await tester.tap(find.text('人像').hitTestable());
    await untilMenu(tester, () => h.state.embeddedMenuCommit != null);
    await tester.tap(find.byKey(const Key('editor-portrait-look-清透')));
    final dynamic portrait = tester.state(find.byType(RetouchWorkspace));
    await untilMenu(
      tester,
      () =>
          !portrait.menuTransition &&
          !portrait.busy &&
          object(object(portrait.data?['portrait'])['skin'])['NATURAL'] == 35 &&
          h.state.embeddedMenuCommit != null,
    );
    final accepted = portrait.data['localData'];
    expect(object(object(portrait.data['portrait'])['skin'])['NATURAL'], 35);
    await tester.tap(find.text('调节').hitTestable());
    await untilMenu(
      tester,
      () => h.state.embeddedTool == null && !h.state.managingTools,
    );
    expect(h.state.recipe.data['localData'], accepted);
    expect(h.routes.pushes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compact screens keep all groups reachable without hiding the photo',
    (tester) async {
      await openMenu(tester, size: const Size(320, 640));
      await tester.tap(find.text('调节'));
      await tester.pump();
      for (final group in ['light', 'color', 'detail', 'local']) {
        await tester.tap(
          find.byKey(ValueKey('editor-adjustment-group-$group')),
        );
        await tester.pump();
        expect(
          tester.getSize(find.byType(SplitCompare)).height,
          greaterThan(90),
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final layout in [
    (const Size(320, 640), 2.0, 'large text'),
    (const Size(800, 400), 1.0, 'landscape'),
  ]) {
    testWidgets('${layout.$3} keeps colour and portrait controls usable', (
      tester,
    ) async {
      final h = await openMenu(tester, size: layout.$1, textScale: layout.$2);
      expect(tester.takeException(), isNull, reason: 'initial editor');
      await tester.tap(find.text('调节').hitTestable());
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'adjustment dock');
      final photoSize = tester.getSize(find.byType(SplitCompare));
      await menuTool(tester, -5);
      expect(find.byType(CurveControl), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('editor-inline-color-back')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('editor-adjustment-group-color')));
      await tester.pump();
      await menuTool(tester, -6);
      expect(find.byType(LegacyHslControls), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('人像').hitTestable());
      await untilMenu(tester, () => h.state.embeddedMenuCommit != null);
      final repair = find.byKey(const Key('editor-portrait-section-4'));
      await tester.ensureVisible(repair);
      await tester.tap(repair);
      await frames(tester, count: 3);
      await untilMenu(tester, () => h.state.embeddedMenuCommit != null);
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const Key('editor-photo-viewport'))),
        photoSize,
      );
    });
  }
}
