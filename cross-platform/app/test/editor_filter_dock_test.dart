import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/editor_presets.dart';
import 'package:huevia/split_compare.dart';
import 'package:huevia/theme.dart';

part 'editor_comparison_gestures.dart';

class _FilterDockCore extends HueviaCore {
  _FilterDockCore(this.directory) {
    root = directory.path;
    schema = {
      'parameters': List.generate(
        17,
        (index) => {
          'index': index,
          'name': 'BRIGHTNESS',
          'label': '参数$index',
          'min': -100,
          'max': 100,
        },
      ),
    };
  }
  final Directory directory;
  final calls = <(String, Json)>[];
  final pending = <String, Completer<Json>>{};
  final rejected = <String>{};
  Json draftFields = {};
  Json preferences = {};
  bool catalogFails = false;
  String get image => '${directory.path}/previews/filter.png';
  static String identity(int index) => index.toRadixString(16).padLeft(64, 'a');
  final catalog = List.generate(
    30,
    (index) => {
      'id': 'catalog-$index',
      'sha256': identity(index),
      'name': '在线滤镜${index.toString().padLeft(2, '0')}',
      if (index == 0) 'cameraName': 'Negative Cyan01a',
      'category': index.isEven ? '风景' : '人像',
      'fileFormat': 'NCP',
    },
  );

  @override
  Future<void> cancel(String jobId) async {}

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    // Freeze request data: the product may advance its mutable editor recipe.
    calls.add((operation, object(jsonDecode(jsonEncode(payload)))));
    switch (operation) {
      case 'ui.preferences.set':
        preferences = {...preferences, ...payload};
        return {...preferences};
      case 'editor.catalog':
        return catalogFails
            ? {'status': 'network_error', 'message': '离线'}
            : {'status': 'ok', 'items': catalog};
      case 'community.get':
        return {
          'featured': false,
          'items': [catalog[28], catalog[27]],
        };
      case 'editor.prepare':
        final id = object(payload['preset'])['sha256'] as String;
        if (rejected.contains(id)) throw const AppFailure('准备失败');
        return pending[id]?.future ?? {'id': id};
      case 'draft.load':
        return {
          'sourceSha': 'source-unchanged',
          'recipe': {
            'schema': 1,
            'presetId': 'saved-filter',
            'presetName': '已保存滤镜',
            'strength': 37,
            'values': List.filled(17, 0),
            ...draftFields,
          },
        };
      case 'local.describe':
        return {'localData': '', 'sha256': 'empty', 'regions': []};
      case 'media.reviewPreview':
        if (jobId != null && jobId.startsWith('compare-preset-')) {
          final target = '${directory.path}/previews/$jobId.png';
          File(image).copySync(target);
          return {'path': target, 'width': 1, 'height': 1};
        }
        continue preview;
      preview:
      case 'media.preview':
      case 'media.originalPreview':
        return {
          'path': image,
          'width': 1,
          'height': 1,
          'sourceWidth': 1,
          'sourceHeight': 1,
        };
      case 'draft.save':
        return {'sourceSha': 'source-unchanged', 'recipe': payload['recipe']};
      default:
        return {};
    }
  }

  List<(String, Json)> get edits => calls
      .where((call) => call.$1 == 'media.preview' || call.$1 == 'draft.save')
      .toList();
  String get editFingerprint => jsonEncode([
    for (final call in edits) [call.$1, call.$2],
  ]);
}

class _FilterDockState extends AppState {
  _FilterDockState(super.core);
  void changeOwner() {
    session = {
      'user': {'id': 'another-owner'},
    };
    notifyListeners();
  }
}

Future<void> _frames(WidgetTester tester, [int count = 8]) async {
  for (var index = 0; index < count; index++) {
    await tester.pump(const Duration(milliseconds: 70));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 4)),
    );
  }
}

Future<(_FilterDockCore, _FilterDockState)> _open(
  WidgetTester tester, {
  Size size = const Size(375, 844),
  double textScale = 1,
  bool workbench = false,
  void Function(_FilterDockCore)? configure,
}) async {
  final directory = Directory.systemTemp.createTempSync('huevia-filter-dock-');
  Directory('${directory.path}/previews').createSync();
  File('${directory.path}/previews/filter.png').writeAsBytesSync(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP48OHDfwAJdAPQXHvArAAAAABJRU5ErkJggg==',
    ),
  );
  final core = _FilterDockCore(directory);
  configure?.call(core);
  final state = _FilterDockState(core)
    ..presets = [
      const Preset({
        'id': 'mine-film',
        'displayName': '我的胶片',
        'category': '胶片',
        'fileFormat': 'NCP',
      }),
      const Preset({
        'id': 'mine-night',
        'displayName': '我的夜景',
        'category': '夜景',
        'fileFormat': 'NCP',
      }),
      const Preset({
        'id': 'mine-plain',
        'displayName': '无分类滤镜',
        'fileFormat': 'NCP',
      }),
    ];
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('cc.huevia/events'),
        (_) async => null,
      );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await _frames(tester, 2);
    state.dispose();
    tester.binding.imageCache.clear();
    tester.binding.imageCache.clearLiveImages();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cc.huevia/events'),
          null,
        );
    await tester.runAsync(() async {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.dark),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: EditorPage(
        state: state,
        photo: Photo('${directory.path}/source.png', '照片', const {}),
        workbench: workbench
            ? EditorWorkbenchChrome(
                controller: EditorWorkbenchController(),
                filmstrip: const SizedBox(height: 80),
                onEditing: () {},
              )
            : null,
      ),
    ),
  );
  await _frames(tester);
  final dock = find.byKey(const ValueKey('legacy-filter-dock'));
  if (workbench) {
    expect(dock, findsNothing);
    await tester.tap(find.byKey(const ValueKey('workbench-mode-0')));
    await _frames(tester);
  }
  expect(dock, findsOneWidget);
  return (core, state);
}

Finder _picker() => find.byKey(const ValueKey('legacy-filter-picker'));
Finder _card(int index) =>
    find.byKey(ValueKey('picker-filter-${_FilterDockCore.identity(index)}'));

Future<void> _viewAll(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('filter-view-all')));
  await _frames(tester);
  expect(_picker(), findsOneWidget);
}

// Measure the laid-out glyph boxes, rather than the surrounding 48dp targets.
double _glyphCenter(WidgetTester tester, Finder text) {
  final paragraph = tester.renderObject<RenderParagraph>(text);
  final length = paragraph.text.toPlainText().length;
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: length),
  );
  expect(boxes, isNotEmpty);
  var bounds = boxes.first.toRect();
  for (final box in boxes.skip(1)) {
    bounds = bounds.expandToInclude(box.toRect());
  }
  return paragraph.localToGlobal(bounds.center).dy;
}

void _expectHeadingCenters(WidgetTester tester, [String category = '']) {
  final icon = find.descendant(
    of: find.byKey(const ValueKey('filter-view-all')),
    matching: find.byType(HueIcon),
  );
  final iconCenter = tester.getRect(icon).center.dy;
  for (final key in [
    'filter-source-mine',
    'filter-source-online',
    'filter-category-$category',
  ]) {
    final label = find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(Text),
    );
    expect(
      (_glyphCenter(tester, label) - iconCenter).abs(),
      lessThanOrEqualTo(1.5),
      reason:
          '$key must share the visible grid icon center, including selected underline',
    );
  }
}

void main() {
  for (final layout in [
    (const Size(375, 844), 1.0),
    (const Size(320, 640), 1.3),
    (const Size(320, 450), 2.0),
  ]) {
    testWidgets('Preset previews stay 4:3 at ${layout.$1} / ${layout.$2}', (
      tester,
    ) async {
      final (_, state) = await _open(
        tester,
        size: layout.$1,
        textScale: layout.$2,
      );
      final dock = find.byKey(const ValueKey('legacy-filter-dock'));
      final card = find.byKey(
        ValueKey('strip-filter-${_FilterDockCore.identity(0)}'),
      );
      final thumbnail = find.descendant(
        of: card,
        matching: find.byType(EditorPresetThumbnail),
      );
      final title = find.descendant(of: card, matching: find.text('在线滤镜00'));
      final originalName = find.descendant(
        of: card,
        matching: find.text('Negative Cyan01a'),
      );
      final heightWithOneName = tester.getSize(dock).height;
      final imageSize = tester.getSize(thumbnail);
      expect(imageSize.aspectRatio, closeTo(4 / 3, .01));
      expect(originalName, findsNothing);

      void expectSamePreviewSize() {
        final size = tester.getSize(thumbnail);
        expect(size.width, closeTo(imageSize.width, .01));
        expect(size.height, closeTo(imageSize.height, .01));
      }

      await state.saveUiPreferences({'showPresetCameraNames': true});
      await _frames(tester);
      expect(tester.getSize(dock).height, greaterThan(heightWithOneName));
      expectSamePreviewSize();
      final preview = tester.getRect(thumbnail);
      final firstLine = tester.getRect(title);
      final secondLine = tester.getRect(originalName);
      expect(preview.bottom, lessThanOrEqualTo(firstLine.top));
      expect(firstLine.bottom, lessThan(secondLine.top));
      expect(secondLine.bottom, lessThanOrEqualTo(tester.getRect(card).bottom));
      final strength = find.byKey(const ValueKey('filter-strength'));
      await tester.ensureVisible(strength);
      await _frames(tester);
      expect(
        tester.getBottomRight(strength).dy,
        lessThanOrEqualTo(layout.$1.height + .01),
      );
      expect(tester.takeException(), isNull);

      await state.saveUiPreferences({'showPresetCameraNames': false});
      await _frames(tester);
      expect(tester.getSize(dock).height, heightWithOneName);
      expectSamePreviewSize();
      expect(originalName, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final textScale in [1.0, 1.6]) {
    testWidgets('Workbench preset previews stay square at $textScale', (
      tester,
    ) async {
      final (_, state) = await _open(
        tester,
        size: const Size(935, 425),
        textScale: textScale,
        workbench: true,
      );
      final original = find.byKey(const ValueKey('strip-filter-'));
      final preset = find.byKey(
        ValueKey('strip-filter-${_FilterDockCore.identity(0)}'),
      );
      Size previewSize(Finder card) => tester.getSize(
        find.descendant(of: card, matching: find.byType(EditorPresetThumbnail)),
      );

      final initial = previewSize(preset);
      void expectSquare(Finder card) {
        final size = previewSize(card);
        expect(size.width, closeTo(initial.width, 0.01));
        expect(size.height, closeTo(initial.width, 0.01));
      }

      expectSquare(preset);

      await state.saveUiPreferences({'showPresetCameraNames': true});
      await _frames(tester);
      expect(find.text('Negative Cyan01a'), findsOneWidget);
      expectSquare(preset);
      expectSquare(original);
      expect(tester.takeException(), isNull);

      if (textScale == 1) {
        await _viewAll(tester);
        expect(find.text('全部预设'), findsOneWidget);
        final grid = tester.widget<GridView>(
          find.byKey(const ValueKey('filter-picker-grid')),
        );
        expect(
          (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
              .crossAxisCount,
          6,
        );
        await tester.tap(find.byKey(const ValueKey('filter-picker-close')));
        await _frames(tester);
        expect(_picker(), findsNothing);
        expect(tester.takeException(), isNull);
      }

      await state.saveUiPreferences({'showPresetCameraNames': false});
      await _frames(tester);
      expect(find.text('Negative Cyan01a'), findsNothing);
      expectSquare(preset);
      expectSquare(original);
      expect(tester.takeException(), isNull);
    });
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  registerComparisonGestureTests();

  testWidgets(
    'Comparison previews unique candidates and only applies the chosen preset',
    (tester) async {
      final (core, _) = await _open(
        tester,
        configure: (core) => core.draftFields = {
          'values': [...List.filled(16, 0), 14],
        },
      );
      final before = core.editFingerprint;
      final comparison = find.byKey(const ValueKey('preset-comparison-page'));
      final entry = find.byKey(const ValueKey('filter-open-comparison'));
      expect(
        tester.getCenter(entry).dx,
        greaterThan(tester.getCenter(find.text('套用预设')).dx),
      );
      await tester.tap(entry);
      await _frames(tester);
      expect(comparison, findsOneWidget);
      expect(find.text('在线滤镜00'), findsOneWidget);
      expect(find.text('在线滤镜01'), findsOneWidget);
      expect(core.editFingerprint, before);

      final output = find.descendant(
        of: comparison,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.key is ValueKey<String> &&
              (widget.key as ValueKey<String>).value.startsWith(
                'comparison-frame-',
              ),
        ),
      );
      List<String> paths() => tester
          .widgetList<Image>(output)
          .map((image) => (image.image as FileImage).file.path)
          .toList();
      final effects = paths();
      expect(effects.length, greaterThanOrEqualTo(4));
      expect(effects.toSet(), hasLength(effects.length));
      final rendered = core.calls
          .where(
            (call) =>
                call.$1 == 'media.reviewPreview' && call.$2['maxEdge'] == 960,
          )
          .map((call) => object(call.$2['recipe'])['presetId'])
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet();
      expect(rendered, {
        for (var i = 0; i < 6; i++) _FilterDockCore.identity(i),
      });

      final press = await tester.startGesture(
        tester.getCenter(
          find.byKey(const ValueKey('preset-comparison-original')),
        ),
      );
      await _frames(tester, 3);
      expect(find.text('正在看原图'), findsOneWidget);
      expect(paths().toSet(), hasLength(1));
      expect(effects, isNot(contains(paths().first)));
      await press.up();
      await _frames(tester, 3);
      expect(paths(), effects);

      await tester.tap(find.byKey(const ValueKey('preset-comparison-tile-1')));
      await tester.tap(find.text('更换预设'));
      await _frames(tester);
      expect(find.text('选择试色预设'), findsOneWidget);
      expect(_card(0), findsOneWidget);
      await tester.tap(
        find.descendant(of: _card(2), matching: find.text('在线滤镜02')),
      );
      await _frames(tester, 12);
      expect(find.text('在线滤镜02'), findsOneWidget);
      expect(core.editFingerprint, before);
      final previews = core.calls.where(
        (call) => call.$1 == 'media.reviewPreview' && call.$2['maxEdge'] == 960,
      );
      final chosenRequests = previews.where(
        (call) =>
            object(call.$2['recipe'])['presetId'] ==
            _FilterDockCore.identity(2),
      );
      expect(
        chosenRequests,
        hasLength(1),
        reason: 'Swapping two existing candidates must reuse their previews.',
      );
      final candidate = object(chosenRequests.single.$2['recipe']);
      expect(candidate['values'].last, 14);
      expect(chosenRequests.single.$2['expectedSourceSha'], 'source-unchanged');
      for (final pair in [(1, '在线滤镜02'), (2, '在线滤镜01')]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('preset-comparison-tile-${pair.$1}')),
            matching: find.text(pair.$2),
          ),
          findsOneWidget,
        );
      }

      await tester.tap(find.byKey(const ValueKey('preset-comparison-apply')));
      await _frames(tester, 12);
      expect(comparison, findsNothing);
      expect(entry, findsOneWidget);
      final applied = object(core.edits.last.$2['recipe']);
      expect(applied['presetId'], _FilterDockCore.identity(2));
      expect(applied['strength'], 100);
      expect(applied['values'].last, 14);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Comparison keeps selection and zoom when switching layouts and remembers the layout',
    (tester) async {
      final (core, state) = await _open(tester);
      Finder key(String value) =>
          find.byKey(ValueKey('preset-comparison-$value'));
      final entry = find.byKey(const ValueKey('filter-open-comparison'));
      final before = core.editFingerprint;
      await tester.tap(entry);
      await _frames(tester);
      expect(key('grid'), findsOneWidget);
      await tester.scrollUntilVisible(
        key('tile-4'),
        180,
        scrollable: find.descendant(
          of: key('grid'),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(key('tile-4'));
      await tester.tap(key('zoom'));
      await _frames(tester);
      expect(find.textContaining('2×'), findsOneWidget);
      await tester.tap(key('layout-deck'));
      await _frames(tester);
      expect(key('deck'), findsOneWidget);
      expect(find.textContaining('2×'), findsOneWidget);
      final x = tester.getCenter(key('deck')).dx;
      expect(tester.getCenter(key('tile-4')).dx, closeTo(x, 2));
      await tester.tap(key('next'));
      await _frames(tester);
      expect(tester.getCenter(key('tile-5')).dx, closeTo(x, 2));
      await tester.tap(key('layout-grid'));
      await _frames(tester);
      expect(key('tile-5').hitTestable(), findsOneWidget);
      expect(core.editFingerprint, before);
      await tester.tap(key('layout-deck'));
      await _frames(tester);
      expect(tester.getCenter(key('tile-5')).dx, closeTo(x, 2));
      await tester.tap(key('apply'));
      await _frames(tester, 12);
      expect(
        object(core.edits.last.$2['recipe'])['presetId'],
        _FilterDockCore.identity(5),
      );
      expect(state.uiPreferences['editorComparisonLayout'], 'deck');
      expect(core.preferences['editorComparisonLayout'], 'deck');
      await tester.tap(entry);
      await _frames(tester);
      expect(key('deck'), findsOneWidget);
      expect(key('grid'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Leaving comparison while a preset loads keeps the draft intact',
    (tester) async {
      final reply = Completer<Json>();
      final (core, _) = await _open(
        tester,
        configure: (core) => core.pending[_FilterDockCore.identity(0)] = reply,
      );
      final before = core.editFingerprint;
      await tester.tap(find.byKey(const ValueKey('filter-open-comparison')));
      await _frames(tester);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('preset-comparison-apply')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip('返回编辑器'));
      await _frames(tester);
      reply.complete({'id': _FilterDockCore.identity(0)});
      await _frames(tester);
      expect(
        find.byKey(const ValueKey('preset-comparison-page')),
        findsNothing,
      );
      expect(find.byType(EditorPage), findsOneWidget);
      expect(core.editFingerprint, before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Visible source/category glyphs and all-filters icon keep one center when a category is selected',
    (tester) async {
      await _open(tester);
      _expectHeadingCenters(tester);
      await tester.tap(find.byKey(const ValueKey('filter-category-人像')));
      await _frames(tester);
      _expectHeadingCenters(tester, '人像');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Fixed source and categories browse without changing the saved effect or strength',
    (tester) async {
      final (core, _) = await _open(tester);
      final before = core.editFingerprint;
      await tester.tap(find.byKey(const ValueKey('filter-source-mine')));
      await _frames(tester);
      await tester.tap(find.byKey(const ValueKey('filter-category-胶片')));
      await _frames(tester);
      expect(find.text('我的胶片'), findsOneWidget);
      expect(find.text('我的夜景'), findsNothing);
      expect(core.editFingerprint, before);
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('filter-strength')))
            .value,
        37,
      );
      await tester.tap(find.byKey(const ValueKey('filter-source-online')));
      await _frames(tester);
      expect(find.byKey(const ValueKey('filter-category-风景')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('filter-category-__popular__')),
      );
      await _frames(tester);
      expect(find.text('在线滤镜28'), findsOneWidget);
      expect(find.text('在线滤镜00'), findsNothing);
      expect(core.editFingerprint, before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'View all is a three-column search grid and source changes clear its query',
    (tester) async {
      final (core, _) = await _open(tester);
      final before = core.editFingerprint;
      await _viewAll(tester);
      final grid = tester.widget<GridView>(
        find.byKey(const ValueKey('filter-picker-grid')),
      );
      expect(
        (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        3,
      );
      await tester.enterText(
        find.byKey(const ValueKey('filter-picker-search')),
        '人像',
      );
      await _frames(tester);
      expect(
        find.descendant(of: _picker(), matching: find.text('原图')),
        findsNothing,
      );
      expect(
        find.descendant(of: _picker(), matching: find.text('在线滤镜01')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _picker(), matching: find.text('在线滤镜00')),
        findsNothing,
      );
      await tester.enterText(
        find.byKey(const ValueKey('filter-picker-search')),
        'CYAN01',
      );
      await _frames(tester);
      expect(
        find.descendant(of: _picker(), matching: find.text('在线滤镜00')),
        findsOneWidget,
      );
      expect(find.text('Negative Cyan01a'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('filter-source-mine')).last);
      await _frames(tester);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('filter-picker-search')),
            )
            .controller!
            .text,
        '',
      );
      expect(
        find.descendant(of: _picker(), matching: find.text('我的胶片')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('filter-picker-search')),
        '未分类',
      );
      await _frames(tester);
      expect(
        find.descendant(of: _picker(), matching: find.text('无分类滤镜')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _picker(), matching: find.text('我的胶片')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('filter-picker-close')));
      await _frames(tester);
      expect(_picker(), findsNothing);
      expect(core.editFingerprint, before);
    },
  );

  testWidgets(
    'Picker installs the prepared SHA once and original disables intensity',
    (tester) async {
      final (core, _) = await _open(tester);
      await _viewAll(tester);
      await tester.tap(
        find.descendant(of: _card(0), matching: find.text('在线滤镜00')),
      );
      await _frames(tester);
      expect(_picker(), findsNothing);
      final applied = core.edits
          .lastWhere((call) => call.$1 == 'media.preview')
          .$2['recipe'];
      expect(applied['presetId'], _FilterDockCore.identity(0));
      expect(applied['strength'], 100);
      expect(
        core.calls.where(
          (call) =>
              call.$1 == 'editor.prepare' &&
              object(call.$2['preset'])['sha256'] ==
                  _FilterDockCore.identity(0),
        ),
        hasLength(1),
      );
      await tester.tap(find.byKey(const ValueKey('strip-filter-')));
      await _frames(tester);
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('filter-strength')),
      );
      expect(slider.value, 0);
      expect(slider.onChanged, isNull);
    },
  );

  testWidgets(
    'Failed preparation stays in the picker and can retry without losing the current effect',
    (tester) async {
      final (core, _) = await _open(
        tester,
        configure: (core) => core.rejected.add(_FilterDockCore.identity(0)),
      );
      final before = core.editFingerprint;
      await _viewAll(tester);
      await tester.tap(
        find.descendant(of: _card(0), matching: find.text('在线滤镜00')),
      );
      await _frames(tester);
      expect(_picker(), findsOneWidget);
      expect(find.textContaining('滤镜准备失败'), findsOneWidget);
      expect(core.editFingerprint, before);
      core.rejected.clear();
      await tester.tap(
        find.descendant(of: _card(0), matching: find.text('在线滤镜00')),
      );
      await _frames(tester);
      expect(_picker(), findsNothing);
      expect(
        core.edits.last.$2['recipe']['presetId'],
        _FilterDockCore.identity(0),
      );
    },
  );

  testWidgets(
    'Cancel during preparation ignores the late result and repeated close never pops the editor',
    (tester) async {
      final reply = Completer<Json>();
      final (core, _) = await _open(
        tester,
        configure: (core) => core.pending[_FilterDockCore.identity(0)] = reply,
      );
      final before = core.editFingerprint;
      await _viewAll(tester);
      await tester.tap(
        find.descendant(of: _card(0), matching: find.text('在线滤镜00')),
      );
      await tester.pump();
      expect(
        tester.takeException(),
        isNull,
        reason: 'Starting a pending picker preparation keeps a valid semantics tree',
      );
      await tester.tap(find.byKey(const ValueKey('filter-picker-close')));
      await tester.tap(find.byKey(const ValueKey('filter-picker-close')));
      await _frames(tester);
      reply.complete({'id': _FilterDockCore.identity(0)});
      await _frames(tester);
      expect(_picker(), findsNothing);
      expect(find.byType(EditorPage), findsOneWidget);
      expect(core.editFingerprint, before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Owner change while preparing hides the picker and cannot install in the new account',
    (tester) async {
      final reply = Completer<Json>();
      final (core, state) = await _open(
        tester,
        configure: (core) => core.pending[_FilterDockCore.identity(0)] = reply,
      );
      await _viewAll(tester);
      await tester.tap(
        find.descendant(of: _card(0), matching: find.text('在线滤镜00')),
      );
      await tester.pump();
      state.changeOwner();
      await tester.pump();
      expect(
        find.descendant(of: _picker(), matching: find.byType(Image)),
        findsNothing,
      );
      reply.complete({'id': _FilterDockCore.identity(0)});
      await _frames(tester);
      expect(_picker(), findsNothing);
      expect(
        core.edits.any((call) => call.$2['owner'] == 'another-owner'),
        false,
      );
      expect(
        core.edits
            .where((call) => call.$1 == 'media.preview')
            .every((call) => call.$2['recipe']['presetId'] == 'saved-filter'),
        true,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final layout in [
    (const Size(320, 640), 1.0),
    (const Size(375, 844), 1.3),
    (const Size(844, 390), 1.3),
  ]) {
    testWidgets('Filter controls stay usable at ${layout.$1} / ${layout.$2}', (
      tester,
    ) async {
      await _open(tester, size: layout.$1, textScale: layout.$2);
      expect(
        tester.getRect(find.byKey(const ValueKey('filter-source-tabs'))).height,
        layout.$1.width < 600 && layout.$1.height < 720 ? 40 : 48,
      );
      expect(tester.getRect(find.byType(SplitCompare)).height, greaterThan(40));
      _expectHeadingCenters(tester);
      await _viewAll(tester);
      expect(
        find.byKey(const ValueKey('filter-picker-search')),
        findsOneWidget,
      );
      expect(
        tester.getRect(_picker()).bottom,
        lessThanOrEqualTo(layout.$1.height + 1),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('filter-picker-close')));
      await _frames(tester);
      await tester.tap(find.byKey(const ValueKey('filter-open-comparison')));
      await _frames(tester);
      final left = tester.getRect(
        find.byKey(const ValueKey('preset-comparison-tile-0')),
      );
      final right = tester.getRect(
        find.byKey(const ValueKey('preset-comparison-tile-1')),
      );
      final apply = tester.getRect(
        find.byKey(const ValueKey('preset-comparison-apply')),
      );
      expect(left.top, right.top);
      expect(left.right, lessThan(right.left));
      expect(apply.bottom, lessThanOrEqualTo(layout.$1.height));
      expect(tester.takeException(), isNull);
    });
  }
}
