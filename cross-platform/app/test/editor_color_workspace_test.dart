import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/curve_control.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/legacy_color_controls.dart';
import 'package:huevia/split_compare.dart';
import 'package:huevia/theme.dart';

import 'editor_realtime_preview_test.dart' show RealtimeCore, RealtimeState;

class ColorRequest {
  ColorRequest(this.operation, Json payload)
    : payload = object(jsonDecode(jsonEncode(payload)));
  final String operation;
  final Json payload;
  Json get recipe => object(payload['recipe']);
}

/// Records real Editor operation requests; returned files are tiny PNG fixtures.
/// These widget tests make no claim about native photo pixels or hardware.
class ColorWorkspaceCore extends RealtimeCore {
  final requests = <ColorRequest>[];
  final returnedFrames = <({String operation, String path})>[];
  List<ColorRequest> get reviews => requests
      .where((request) => request.operation == 'media.reviewPreview')
      .toList();

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    requests.add(ColorRequest(operation, payload));
    if (operation == 'media.preview' || operation == 'media.reviewPreview') {
      final result = image();
      returnedFrames.add((
        operation: operation,
        path: result['path'] as String,
      ));
      return result;
    }
    if (operation == 'media.cleanupAnalyze') {
      return {'cleanupData': 'analysis-fixture'};
    }
    if (operation == 'draft.save') {
      return {'sourceSha': 'fixture-sha', 'recipe': payload['recipe']};
    }
    return super.call(operation, payload, jobId);
  }
}

Future<void> frames(WidgetTester tester, {int count = 8}) async {
  for (var i = 0; i < count; i++) {
    // Colour entry copies its frame and FileImage performs IO off the fake clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

/// Popping the route and accepting the replacement photo complete separately.
/// Wait for the visible base editor to adopt a new native frame from this return,
/// rather than inspecting a history button built during the outgoing transition.
Future<void> returnedEditorFrame(
  WidgetTester tester,
  ColorWorkspaceCore core, {
  required int after,
}) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 80));
    final completed = core.returnedFrames
        .skip(after)
        .where((frame) => frame.operation == 'media.preview')
        .toList();
    final photograph = find.byType(SplitCompare);
    if (find
            .byKey(const Key('legacy-color-controls-scroll'))
            .evaluate()
            .isEmpty &&
        completed.isNotEmpty &&
        photograph.evaluate().length == 1 &&
        tester.widget<SplitCompare>(photograph).effect == completed.last.path) {
      await tester.pump();
      return;
    }
  }
  fail('The returned editor never displayed its new final native preview.');
}

Future<({ColorWorkspaceCore core, RealtimeState state})> open(
  WidgetTester tester, {
  bool workbench = true,
}) async {
  tester.view.physicalSize = const Size(375, 667);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = ColorWorkspaceCore();
  final current = RealtimeState(core);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('cc.huevia/events'),
        (_) async => null,
      );
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.dark),
      home: EditorPage(
        state: current,
        photo: Photo(core.source.path, '调色测试照片', const {}),
        workbench: workbench
            ? EditorWorkbenchChrome(
                controller: EditorWorkbenchController(),
                filmstrip: const SizedBox(key: Key('color-test-filmstrip')),
                onEditing: () {},
              )
            : null,
      ),
    ),
  );
  await frames(tester);
  expect(find.byType(SplitCompare), findsOneWidget);
  await tester.tap(find.text('调节'));
  await tester.pump();
  return (core: core, state: current);
}

Future<void> tool(WidgetTester tester, String name) async {
  await tester.pump();
  // Transactional colour tools remain in the camera workbench; the ordinary
  // editor now has in-place panels covered by editor_menu_prototype_test.dart.
  final advanced = find.byKey(const ValueKey('workbench-adjustment-section-3'));
  final inline = advanced.evaluate().isEmpty;
  if (!inline) {
    await tester.tap(advanced);
    await tester.pump();
  } else {
    final group = switch (name) {
      'HSL' || '调色盘' => 'color',
      '去灰' => 'detail',
      _ => 'light',
    };
    await tester.tap(find.byKey(ValueKey('editor-adjustment-group-$group')));
    await tester.pump();
  }
  final label = find.text(name);
  await tester.ensureVisible(label);
  await frames(tester, count: 2);
  final strip = find
      .ancestor(of: label, matching: find.byType(SingleChildScrollView))
      .first;
  for (var i = 0; i < 8 && label.hitTestable().evaluate().isEmpty; i++) {
    await tester.drag(strip, const Offset(-210, 0));
    await tester.pump();
  }
  if (label.hitTestable().evaluate().isEmpty) {
    debugPrint(
      'COLOR_TOOL_ENTRY $name rect=${tester.getRect(label)} view=${tester.view.physicalSize} strip=${tester.getRect(strip)}',
    );
  }
  expect(label.hitTestable(), findsOneWidget);
  await tester.tap(label.hitTestable());
  await frames(tester);
  expect(
    find.byKey(
      inline
          ? const Key('editor-inline-color-back')
          : Key(
              name == '调色盘'
                  ? 'palette-workspace'
                  : 'legacy-color-controls-scroll',
            ),
    ),
    findsOneWidget,
  );
}

Future<void> close(WidgetTester tester, RealtimeState state) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  state.dispose();
  tester.binding.imageCache.clear();
  tester.binding.imageCache.clearLiveImages();
}

bool undoEnabled(WidgetTester tester) {
  final button = find.widgetWithIcon(IconButton, Icons.undo_rounded);
  if (button.evaluate().isNotEmpty) {
    return tester.widget<IconButton>(button.first).onPressed != null;
  }
  return tester
          .widget<InkWell>(
            find
                .descendant(
                  of: find.byTooltip('撤销'),
                  matching: find.byType(InkWell),
                )
                .first,
          )
          .onTap !=
      null;
}

Future<void> addCurvePoint(WidgetTester tester) async {
  final label = find.text('加点');
  await tester.ensureVisible(label);
  await tester.pump();
  await tester.tap(label.hitTestable());
}

bool neutralCurves(Json recipe) =>
    recipe['curves'] == null ||
    (recipe['curves'] as List).every(
      (row) => jsonEncode(row) == '[0,0,255,255]',
    );

void main() {
  testWidgets('Workbench colour tools keep the photo and filmstrip', (
    tester,
  ) async {
    final fixture = await open(tester, workbench: true);
    final advanced = find.byKey(
      const ValueKey('workbench-adjustment-section-3'),
    );
    final strip = find.byKey(const Key('color-test-filmstrip'));
    final viewer = find.byKey(const Key('workbench-viewer'));
    final panel = find.byKey(const Key('workbench-tool-inspector'));
    Future<void> enter(String title) async {
      await tester.tap(advanced);
      await tester.pump();
      final toolLabel = find.text(title).hitTestable();
      await tester.ensureVisible(find.text(title));
      await tester.tap(toolLabel);
      await frames(tester);
    }

    await enter('调色盘');
    expect(find.byKey(const Key('palette-workspace')), findsOneWidget);
    expect(strip, findsOneWidget);
    expect(tester.getRect(panel).top, greaterThan(tester.getRect(viewer).top));
    tester.view.physicalSize = const Size(844, 390);
    await frames(tester, count: 2);
    expect(
      tester.getRect(panel).left,
      closeTo(tester.getRect(viewer).right, 1),
    );
    await tester.tap(find.byKey(const Key('palette-panel-toggle')));
    await frames(tester, count: 2);
    expect(find.byKey(const Key('palette-tools-toolbar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('palette-tool-5')));
    await frames(tester, count: 16);
    expect(find.byKey(const Key('legacy-curve-graph')), findsOneWidget);
    expect(strip, findsOneWidget);
    await tester.tap(find.byTooltip('返回上一级工具'));
    await frames(tester);
    expect(advanced, findsOneWidget);
    expect(find.byKey(const Key('legacy-curve-graph')), findsNothing);
    expect(tester.takeException(), isNull);
    await close(tester, fixture.state);
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Curve entry retains a large photograph and uses compact controls in both orientations',
    (tester) async {
      final fixture = await open(tester, workbench: false);
      await tool(tester, '曲线');
      final photo = tester.getRect(
        find.byKey(const Key('editor-photo-viewport')),
      );
      final controls = tester.getRect(
        find.byKey(const Key('editor-inline-color-panel')),
      );
      expect(
        tester.getSize(find.byKey(const Key('legacy-curve-graph'))).height,
        132,
      );
      expect(photo.bottom, lessThanOrEqualTo(controls.top + 1));
      expect(photo.height, greaterThanOrEqualTo((667 - 48) * .4));
      expect(controls.height, lessThanOrEqualTo(330));
      tester.view.physicalSize = const Size(812, 375);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await frames(tester);
      final landscapePhoto = tester.getRect(find.byType(SplitCompare));
      final side = tester.getRect(
        find.byKey(const Key('editor-inline-color-panel')),
      );
      expect(landscapePhoto.right, lessThanOrEqualTo(side.left + 1));
      expect(landscapePhoto.width, greaterThan(side.width));
      expect(side.width, lessThan(812 * .5));
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  for (final name in ['曲线', 'HSL']) {
    testWidgets(
      '$name drag sends ongoing read-only frames and a final full-size frame without saving tentative edits',
      (tester) async {
        final fixture = await open(tester), core = fixture.core;
        await tool(tester, name);
        core.requests.clear();
        final target = name == '曲线'
            ? find.byKey(const Key('legacy-curve-graph'))
            : find
                  .descendant(
                    of: find.byType(LegacyHslControls),
                    matching: find.byType(Slider),
                  )
                  .first;
        final gesture = await tester.startGesture(tester.getCenter(target));
        for (var i = 0; i < 3; i++) {
          await gesture.moveBy(
            name == '曲线' ? const Offset(10, -10) : const Offset(15, 0),
          );
          await tester.pump(const Duration(milliseconds: 35));
        }
        expect(
          core.reviews.where((request) => request.payload['maxEdge'] == 640),
          isNotEmpty,
        );
        expect(
          core.requests.where(
            (request) =>
                request.operation == 'draft.save' ||
                request.operation == 'media.preview',
          ),
          isEmpty,
        );
        await gesture.up();
        await frames(tester);
        expect(core.reviews.last.payload['maxEdge'], 1280);
        expect(core.reviews.last.payload['snapshot'], isTrue);
        expect(core.reviews.last.payload['expectedSourceSha'], 'fixture-sha');
        if (name == '曲线') {
          expect(neutralCurves(core.reviews.last.recipe), isFalse);
        } else {
          expect((core.reviews.last.recipe['hsl'] as List)[0], greaterThan(0));
        }
        expect(
          core.requests.where(
            (request) =>
                request.operation == 'draft.save' ||
                request.operation == 'media.preview',
          ),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
        await close(tester, fixture.state);
        expect(
          core.requests.where((request) => request.operation == 'draft.save'),
          isEmpty,
        );
      },
    );
  }

  testWidgets(
    'Cancel rolls back tentative curve edits and restores an empty global undo history',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      expect(undoEnabled(tester), isFalse);
      await tool(tester, '曲线');
      core.requests.clear();
      await addCurvePoint(tester);
      await tester.pump();
      await tester.drag(
        find.byKey(const Key('legacy-curve-graph')),
        const Offset(20, -20),
      );
      await frames(tester);
      expect(neutralCurves(core.reviews.last.recipe), isFalse);
      final returnedBefore = core.returnedFrames.length;
      await tester.tap(find.byTooltip('返回上一级工具'));
      await returnedEditorFrame(tester, core, after: returnedBefore);
      expect(find.byType(CurveControl), findsNothing);
      final rendered = core.requests
          .where((request) => request.operation == 'media.preview')
          .last;
      expect(neutralCurves(rendered.recipe), isTrue);
      expect(undoEnabled(tester), isFalse);
      expect(
        core.requests.where((request) => request.operation == 'draft.save'),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  testWidgets(
    'System Back rolls back HSL while retaining an existing base-editor undo step',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      await tester.ensureVisible(find.byType(Slider).first);
      await tester.drag(find.byType(Slider).first, const Offset(45, 0));
      await frames(tester);
      final exposure =
          (core.requests
                  .where((request) => request.operation == 'media.preview')
                  .last
                  .recipe['values']
              as List)[1];
      expect(exposure, greaterThan(0));
      expect(undoEnabled(tester), isTrue);
      await tool(tester, 'HSL');
      await tester.drag(
        find
            .descendant(
              of: find.byType(LegacyHslControls),
              matching: find.byType(Slider),
            )
            .first,
        const Offset(40, 0),
      );
      await frames(tester);
      await tester.binding.handlePopRoute();
      await frames(tester);
      final restored = core.requests
          .where((request) => request.operation == 'media.preview')
          .last
          .recipe;
      expect((restored['values'] as List)[1], exposure);
      expect(
        restored['hsl'] == null ||
            (restored['hsl'] as List).every((value) => value == 0),
        isTrue,
      );
      await tester.tap(find.byTooltip('撤销'));
      await frames(tester);
      final undone = core.requests
          .where((request) => request.operation == 'media.preview')
          .last
          .recipe;
      expect((undone['values'] as List)[1], 0);
      expect(undoEnabled(tester), isFalse);
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  testWidgets(
    'Apply groups several curve changes into one undo step and saves only after acceptance',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      await tool(tester, '曲线');
      core.requests.clear();
      await addCurvePoint(tester);
      await tester.pump();
      await tester.drag(
        find.byKey(const Key('legacy-curve-graph')),
        const Offset(20, -25),
      );
      await frames(tester);
      await addCurvePoint(tester);
      await frames(tester);
      expect(
        core.requests.where((request) => request.operation == 'draft.save'),
        isEmpty,
      );
      await tester.tap(find.text('应用'));
      await frames(tester, count: 12);
      expect(find.byType(CurveControl), findsNothing);
      final saves = core.requests
          .where((request) => request.operation == 'draft.save')
          .toList();
      expect(saves, hasLength(1));
      expect(neutralCurves(saves.single.recipe), isFalse);
      expect(undoEnabled(tester), isTrue);
      await tester.tap(find.byTooltip('撤销'));
      await frames(tester);
      expect(
        neutralCurves(
          core.requests
              .where((request) => request.operation == 'media.preview')
              .last
              .recipe,
        ),
        isTrue,
      );
      expect(undoEnabled(tester), isFalse);
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  testWidgets(
    'Palette entry preserves dual-axis engine parameters and cancels without committing',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      await tool(tester, '调色盘');
      core.requests.clear();
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('legacy-palette-pad'))) +
            const Offset(45, -40),
      );
      await frames(tester);
      final palette = object(core.reviews.last.recipe['palette']);
      expect(palette['color'], greaterThan(0));
      expect(palette['tone'], greaterThan(0));
      expect(palette['amount'], 100);
      expect(
        core.requests.where(
          (request) =>
              request.operation == 'draft.save' ||
              request.operation == 'media.preview',
        ),
        isEmpty,
      );
      final returnedBefore = core.returnedFrames.length;
      await tester.tap(find.byTooltip('返回上一级工具'));
      await returnedEditorFrame(tester, core, after: returnedBefore);
      expect(undoEnabled(tester), isFalse);
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  testWidgets(
    'Palette collapse preserves tentative edits and apply commits once',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      await tool(tester, '调色盘');
      expect(find.byKey(const Key('palette-tools-toolbar')), findsNothing);
      expect(
        find.byKey(const Key('legacy-color-controls-scroll')),
        findsNothing,
      );
      core.requests.clear();
      final pad = tester.getCenter(find.byKey(const Key('legacy-palette-pad')));
      await tester.dragFrom(pad, const Offset(24, -16));
      await frames(tester);
      final expected = object(core.reviews.last.recipe['palette']);
      expect(expected['color'], greaterThan(0));
      expect(expected['tone'], greaterThan(0));
      await tester.tap(find.byKey(const Key('palette-panel-toggle')));
      await frames(tester);
      expect(find.byKey(const Key('palette-tools-toolbar')), findsOneWidget);
      expect(find.byKey(const Key('legacy-palette-pad')), findsNothing);
      expect(core.requests.where((r) => r.operation == 'draft.save'), isEmpty);
      await tester.tap(find.byKey(const Key('palette-tool-2')));
      await frames(tester);
      expect(find.byKey(const Key('palette-tools-toolbar')), findsNothing);
      expect(
        tester
            .widget<LegacyPaletteControls>(find.byType(LegacyPaletteControls))
            .color,
        expected['color'],
      );
      expect(
        tester
            .widget<LegacyPaletteControls>(find.byType(LegacyPaletteControls))
            .tone,
        expected['tone'],
      );
      final returnedBefore = core.returnedFrames.length;
      await tester.tap(find.byKey(const Key('palette-apply')));
      await returnedEditorFrame(tester, core, after: returnedBefore);
      final saves = core.requests
          .where((r) => r.operation == 'draft.save')
          .toList();
      expect(saves, hasLength(1));
      expect(object(saves.single.payload['recipe'])['palette'], expected);
      expect(undoEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  testWidgets(
    'Collapsed color toolbar opens curves with palette edits retained',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      await tool(tester, '调色盘');
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('legacy-palette-pad'))) +
            const Offset(20, -10),
      );
      await frames(tester);
      final expected = object(core.reviews.last.recipe['palette']);
      await tester.tap(find.byKey(const Key('palette-panel-toggle')));
      await frames(tester);
      await tester.tap(find.byKey(const Key('palette-tool-5')));
      await frames(tester, count: 20);
      expect(find.byKey(const Key('legacy-curve-graph')), findsOneWidget);
      expect(object(core.reviews.last.recipe['palette']), expected);
      await tester.tap(find.byTooltip('返回上一级工具'));
      await frames(tester, count: 12);
      expect(find.byKey(const Key('legacy-curve-graph')), findsNothing);
      expect(object(core.reviews.last.recipe['palette']), expected);
      expect(
        core.requests.where((r) => r.operation == 'draft.save'),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );

  testWidgets(
    'Cleanup entry analyses once automatically and reset returns to the original neutral cleanup',
    (tester) async {
      final fixture = await open(tester), core = fixture.core;
      await tool(tester, '去灰');
      expect(
        core.requests.where(
          (request) => request.operation == 'media.cleanupAnalyze',
        ),
        hasLength(1),
      );
      final controls = tester.widget<LegacyCleanupControls>(
        find.byType(LegacyCleanupControls),
      );
      expect(controls.hasAnalysis, isTrue);
      expect(controls.amount, 100);
      expect(tester.getSize(find.byType(LegacyCleanupControls)).height, 156);
      await tester.tap(find.byTooltip('重置去灰'));
      await frames(tester);
      final reset = core.reviews.last.recipe;
      expect(object(reset['cleanup'])['amount'], 0);
      expect(reset['cleanupData'], isNull);
      expect(
        core.requests.where(
          (request) => request.operation == 'media.cleanupAnalyze',
        ),
        hasLength(1),
      );
      expect(
        core.requests.where((request) => request.operation == 'draft.save'),
        isEmpty,
      );
      final returnedBefore = core.returnedFrames.length;
      await tester.tap(find.byTooltip('返回上一级工具'));
      await returnedEditorFrame(tester, core, after: returnedBefore);
      expect(undoEnabled(tester), isFalse);
      expect(tester.takeException(), isNull);
      await close(tester, fixture.state);
    },
  );
}
