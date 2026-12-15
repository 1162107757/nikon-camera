import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/camera_live.dart';
import 'package:huevia/batch_export.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/recipe_card.dart';
import 'package:huevia/workflow_analysis.dart';
import 'package:huevia/theme.dart';

Uint8List pixels(int value, {bool checker = false}) {
  final data = Uint8List(32 * 32 * 4);
  for (var y = 0; y < 32; y++) {
    for (var x = 0; x < 32; x++) {
      final i = (y * 32 + x) * 4,
          v = checker ? ((x ~/ 2 + y ~/ 2) % 2 == 0 ? 30 : 220) : value;
      data[i] = data[i + 1] = data[i + 2] = v;
      data[i + 3] = 255;
    }
  }
  return data;
}

WorkflowAnalysis stats(int value) =>
    WorkflowAnalysis.fromPixels((pixels(value), 32, 32));

class WorkflowState extends AppState {
  WorkflowState(this.testCore) : super(testCore);
  final HueviaCore testCore;
}

class WorkflowDraftCore extends HueviaCore {
  final drafts = <String, Json>{};
  @override
  Future<void> cancel(String jobId) async {}
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    final path = payload['path'] as String;
    if (operation == 'recipe.pack') {
      return {
        'bundle': {
          'kind': 'HueviaRecipe',
          'schema': 1,
          'recipe': workflowCopy(object(payload['recipe'])),
        },
      };
    }
    if (operation == 'recipe.unpack') {
      // The native portable recipe strips photo-specific AI zone patches.
      final next = workflowCopy(object(payload['recipe']));
      if (next.containsKey('localData')) next['localData'] = 'portable';
      return {'recipe': next};
    }
    if (operation == 'draft.load') {
      return {
        'sourceSha': 'hash-$path',
        'recipe': workflowCopy(drafts[path] ?? Recipe().data),
      };
    }
    if (operation == 'draft.save') {
      drafts[path] = workflowCopy(object(payload['recipe']));
      return {'recipe': workflowCopy(drafts[path]!)};
    }
    throw AppFailure('Unexpected operation $operation');
  }
}

class MatchSession extends CreativePhotoSession {
  MatchSession(super.state, super.rows) : super(phone: false);
  @override
  Future<WorkflowAnalysis> analyze(
    BatchPhoto item, {
    bool forCulling = false,
  }) async => stats(item.row['id'] == 'reference' ? 160 : 80);
}

void main() {
  test(
    'saved capture format restores once and preserves later manual choices',
    () async {
      final root = Directory.systemTemp.createTempSync('huevia-restore-plan-');
      addTearDown(() => root.deleteSync(recursive: true));
      final state = WorkflowState(HueviaCore()..root = root.path);
      await CreativeStore(state)
          .update((data) => data['activePlan'] = 'product');
      await restoreCapturePlanFormat(state);
      expect(state.cameraLive.selectedFormat.name, 'raw');
      expect(state.cameraLive.selectFormat(CameraLiveFormat.jpeg), isTrue);
      await restoreCapturePlanFormat(state);
      expect(state.cameraLive.selectedFormat.name, 'jpeg');
      state.dispose();
    },
  );
  test('repeated group matching does not stack; undo preserves newer edits and refreshes previews', () async {
    final root = Directory.systemTemp.createTempSync('huevia-match-');
    addTearDown(() => root.deleteSync(recursive: true));
    final core = WorkflowDraftCore()..root = root.path;
    final state = WorkflowState(core)
      ..photos = [
        const Photo('reference', 'reference.jpg', {}),
        const Photo('target', 'target.jpg', {}),
      ];
    final session = MatchSession(state, [
      {'id': 'reference'},
      {'id': 'target'},
    ]);
    await session.applyMatch(0, const ToneMatchOptions(), (_, _) {});
    final first = workflowCopy(core.drafts['target']!);
    expect((first['values'] as List)[1], greaterThan(0));
    await session.applyMatch(0, const ToneMatchOptions(), (_, _) {});
    expect(core.drafts['target'], first);
    expect(await session.undoMatch(), 1);
    expect(await session.recipe(session.items[1]), Recipe().data);
    await session.applyMatch(0, const ToneMatchOptions(), (_, _) {});
    final newer = Recipe(data: core.drafts['target'])..setValue(2, 42);
    core.drafts['target'] = newer.data;
    expect(await session.undoMatch(), 0);
    expect(core.drafts['target'], newer.data);
    expect(await session.recipe(session.items[1]), newer.data);
    await session.close();
    state.dispose();
  });
  test('match and undo retain only the target portrait zones', () async {
    final root = Directory.systemTemp.createTempSync('huevia-match-zones-');
    addTearDown(() => root.deleteSync(recursive: true));
    final core = WorkflowDraftCore()..root = root.path;
    core.drafts['reference'] = Recipe().data
      ..['presetId'] = 'reference-preset'
      ..['localData'] = 'reference-zones';
    core.drafts['target'] = Recipe().data..['localData'] = 'target-zones';
    final state = WorkflowState(core)
      ..photos = [
        const Photo('reference', 'reference.jpg', {}),
        const Photo('target', 'target.jpg', {}),
      ];
    final session = MatchSession(state, [
      {'id': 'reference'},
      {'id': 'target'},
    ]);
    await session.applyMatch(0, const ToneMatchOptions(), (_, _) {});
    expect(core.drafts['target']!['presetId'], 'reference-preset');
    expect(core.drafts['target']!['localData'], 'target-zones');
    expect(await session.undoMatch(), 1);
    expect(core.drafts['target']!['localData'], 'target-zones');
    expect(core.drafts['reference']!['localData'], 'reference-zones');
    await session.close();
    state.dispose();
  });
  test('real pixel statistics distinguish sharp edges and clipping', () {
    final flat = stats(120),
        sharp = WorkflowAnalysis.fromPixels((
          pixels(120, checker: true),
          32,
          32,
        ));
    expect(sharp.sharpness, greaterThan(flat.sharpness + 100));
    expect(stats(254).clipped, 1);
    expect(flat.clipped, 0);
    expect(workflowHashDistance(flat.hash, flat.hash), 0);
    expect(
      () => WorkflowAnalysis.fromPixels((Uint8List(16), 2, 2)),
      throwsA(isA<AppFailure>()),
    );
  });
  test('same reference adapts exposure in opposite directions without changing RAW metadata or geometry', () {
    final target = Recipe().data
      ..['geometry'] = {'left': 100, 'right': 9900}
      ..['localData'] = 'source-mask'
      ..['rawSource'] = 'keep.nef';
    final reference = Recipe().data;
    final dark = toneMatchRecipe(
      target,
      reference,
      stats(140),
      stats(50),
      const ToneMatchOptions(color: false),
    );
    final bright = toneMatchRecipe(
      target,
      reference,
      stats(140),
      stats(230),
      const ToneMatchOptions(color: false),
    );
    expect((dark['values'] as List)[1], greaterThan(0));
    expect((bright['values'] as List)[1], lessThan(0));
    expect(dark['geometry'], target['geometry']);
    expect(dark['localData'], 'source-mask');
    expect(dark['rawSource'], 'keep.nef');
    expect(target['values'], List.filled(17, 0));
  });
  test(
    'zero strength and disabled white balance preserve current settings',
    () {
      final target = Recipe()
        ..setValue(7, -20)
        ..setValue(8, 13);
      target.data['presetId'] = 'a' * 64;
      final reference = Recipe()
        ..setValue(7, 30)
        ..setValue(8, -8);
      reference.data['curves'] = [
        [0, 0, 255, 255],
        [0, 0, 255, 255],
        [0, 0, 255, 255],
        [0, 0, 255, 255],
      ];
      final zero = toneMatchRecipe(
        target.data,
        reference.data,
        stats(140),
        stats(50),
        const ToneMatchOptions(amount: 0),
      );
      expect(zero, target.data);
      final off = toneMatchRecipe(
        target.data,
        reference.data,
        stats(140),
        stats(50),
        const ToneMatchOptions(whiteBalance: false),
      );
      expect((off['values'] as List)[7], -20);
      expect((off['values'] as List)[8], 13);
    },
  );
  test('protection keeps other hue channels and does not mutate input', () {
    final source = Recipe().data..['hsl'] = List.generate(24, (i) => i);
    final protected = protectWorkflowPreset(
      source,
      highlights: true,
      skin: true,
      strength: 53,
    );
    expect(protected['strength'], 53);
    expect((protected['values'] as List)[3], lessThan(0));
    expect((protected['hsl'] as List)[1], -8);
    expect((protected['hsl'] as List)[4], -12);
    expect((protected['hsl'] as List)[16], 16);
    expect((source['hsl'] as List)[1], 1);
  });
  test('capture plan rejects file traversal and unsupported options', () {
    for (final plan in CapturePlan.defaults()) {
      plan.validate();
    }
    final invalid = CapturePlan({
      ...CapturePlan.defaults().first.data,
      'prefix': '../leak',
    });
    expect(invalid.validate, throwsA(isA<AppFailure>()));
    expect(
      CapturePlan({...CapturePlan.defaults().first.data, 'format': 'remote'})
          .validate,
      throwsA(isA<AppFailure>()),
    );
  });
  test(
    'extreme brightness compensation stays within native tenths-of-EV limits',
    () {
      final base = Recipe()..setValue(1, 30);
      final result = toneMatchRecipe(
        Recipe().data,
        base.data,
        stats(254),
        stats(1),
        const ToneMatchOptions(amount: 100),
      );
      expect((result['values'] as List)[1], 30);
      final negative = toneMatchRecipe(
        Recipe().data,
        Recipe().data,
        stats(1),
        stats(254),
        const ToneMatchOptions(),
      );
      expect((negative['values'] as List)[1], greaterThanOrEqualTo(-30));
    },
  );
  test(
    'PNG recipe payload round trips and detects tampering or stripped metadata',
    () {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==',
      );
      final bundle = {
        'kind': 'huevia.recipe',
        'schema': 1,
        'name': '温润人像',
        'preset': '',
        'recipe': Recipe().data,
      };
      final result = embedRecipeCard(png, bundle);
      expect(readRecipeCard(result), bundle);
      expect(
        readRecipeCard(Uint8List.fromList(utf8.encode(jsonEncode(bundle)))),
        bundle,
      );
      final corrupt = Uint8List.fromList(result);
      final at = ascii
          .decode(result, allowInvalid: true)
          .indexOf('HueviaRecipe');
      corrupt[at + 20] ^= 1;
      expect(() => readRecipeCard(corrupt), throwsA(isA<AppFailure>()));
      expect(() => readRecipeCard(png), throwsA(isA<AppFailure>()));
      expect(
        () =>
            readRecipeCard(Uint8List.fromList(utf8.encode('{"kind":"other"}'))),
        throwsA(isA<AppFailure>()),
      );
    },
  );
  test(
    'owner scoped settings serialize parallel updates and isolate guest',
    () async {
      final root = await Directory.systemTemp.createTemp('huevia-creative-');
      addTearDown(() => root.delete(recursive: true));
      final core = HueviaCore()..root = root.path;
      final state = WorkflowState(core);
      final first = CreativeStore(state), second = CreativeStore(state);
      await Future.wait([
        first.update((x) => x['a'] = 1),
        second.update((x) => x['b'] = 2),
      ]);
      expect(await first.read(), {'schema': 1, 'a': 1, 'b': 2});
      state.session = {
        'user': {'id': 'other'},
      };
      expect(first.read(), throwsA(isA<AppFailure>()));
      expect(await CreativeStore(state).read(), {'schema': 1});
    },
  );
  testWidgets('capture scheme fields remain usable on a narrow phone', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('huevia-plan-ui-');
    addTearDown(() => root.deleteSync(recursive: true));
    final state = WorkflowState(HueviaCore()..root = root.path);
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: CapturePlansPage(state: state),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.text('人像外拍'), findsWidgets);
    expect(find.text('JPEG + RAW'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('活动跟拍'));
    await tester.pump();
    expect(find.widgetWithText(TextField, '活动跟拍'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('启用此方案'),
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.text('启用此方案'));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    final persisted = await tester.runAsync(() => CreativeStore(state).read());
    final enabled = await tester.runAsync(() => activeCapturePlan(state));
    expect(persisted!['activePlan'], isNotEmpty);
    expect(enabled!.name, '活动跟拍');
    expect(enabled.format, 'jpeg');
    expect(enabled.edge, 2048);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    state.cameraLive.dispose();
  });
}
