import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/creative_album_page.dart';
import 'package:huevia/pending_photo_review.dart';
import 'package:huevia/theme.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor_creative_controller.dart';
import 'package:huevia/workflow_analysis.dart';

import 'creative_workflows_test.dart'
    show MatchSession, WorkflowDraftCore, stats;

class AuditCore extends HueviaCore {
  final fixture = object(
    jsonDecode(File('test/fixtures/automatic-region.json').readAsStringSync()),
  );
  final calls = <(String, Json)>[];
  Completer<Json>? unpack;
  Completer<void>? importing;
  String? importTarget;
  bool get exportStarted => calls.any((x) => x.$1 == 'media.export');
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<String> importFile(XFile selected, {required bool preset}) async {
    await importing?.future;
    final path = importTarget ?? '$root/originals/result.jpg';
    if (importTarget == null) File(path).writeAsBytesSync([7, 8, 9]);
    return path;
  }

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    calls.add((op, workflowCopy(payload)));
    if (op == 'local.describe' || op == 'local.change') {
      return workflowCopy(fixture);
    }
    if (op == 'recipe.unpack') return unpack!.future;
    if (op == 'draft.load') {
      return {
        'recipe': (Recipe()..setValue(2, 44)).data,
        'sourceSha': 'a' * 64,
      };
    }
    if (op == 'media.info') return {'width': 64, 'height': 64, 'raw': false};
    if (op == 'media.reviewPreview') {
      final image = File('test/fixtures/creative-analysis.png')
          .copySync('$root/analysis.png');
      return {'path': image.path, 'width': 64, 'height': 64};
    }
    if (op == 'media.export') {
      final file = File('$root/output.jpg')..writeAsBytesSync([7, 8, 9]);
      return {'path': file.path, 'id': 'version'};
    }
    throw AppFailure('Unexpected $op');
  }
}

(AppState, AuditCore, Directory) setup() {
  final root = Directory.systemTemp.createTempSync('huevia-deep-audit-');
  Directory('${root.path}/originals').createSync();
  final core = AuditCore()..root = root.path;
  final file = File('${root.path}/originals/source.jpg')
    ..writeAsBytesSync([1, 2, 3]);
  final state = AppState(core)
    ..photos = [
      Photo(file.path, '原始照片.JPG', {'raw': false}),
    ];
  addTearDown(() {
    state.dispose();
    root.deleteSync(recursive: true);
  });
  return (state, core, root);
}

EditorCreativeController controller(
  AppState state,
  String mode, {
  Json? recipe,
  void Function(Json, Json?)? preview,
}) => EditorCreativeController(
  state: state,
  photo: state.photos.first,
  owner: state.signedInOwner,
  recipe: recipe ?? Recipe().data,
  mode: mode,
  isCurrent: () => true,
  onPreview: preview ?? (_, _) {},
);

CapturePlan plan({String name = '活动/外拍'}) => CapturePlan({
  'id': 'audit',
  'name': name,
  'format': 'jpeg',
  'prefix': '',
  'edge': 2048,
  'watermark': true,
  'signature': '摄影师',
  'preset': 'a' * 64,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('culling can send all photos to the accessible review list', (
    tester,
  ) async {
    final (state, _, _) = setup();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    });
    final photo = state.photos.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: CreativeAlbumPage(
          state: state,
          rows: [
            {'id': photo.path, 'name': '测试照片'},
          ],
          phone: false,
          culling: true,
        ),
      ),
    );
    for (var i = 0; i < 200 && find.text('保留所选 1 张').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.tap(find.text('测试照片'));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('全部标记待复核'),
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.text('全部标记待复核'));
    for (var i = 0; i < 200 && find.text('查看待复核').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    final saved = await tester.runAsync(() => CreativeStore(state).read());
    expect(saved!['review'][photo.path], 'pending');
    await tester.ensureVisible(find.text('查看待复核'));
    await tester.tap(find.text('查看待复核'));
    for (var i = 0; i < 25; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(PendingPhotoReviewPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  test('low match strength smoothly blends exposure white balance curves HSL and palette', () {
    final a = Recipe()
          ..setValue(1, -20)
          ..setValue(7, -80),
        b = Recipe()
          ..setValue(1, 20)
          ..setValue(7, 80);
    a.data['hsl'] = List.filled(24, -50);
    b.data['hsl'] = List.filled(24, 100);
    a.data['curves'] = List.generate(4, (_) => [0, 0, 128, 100, 255, 255]);
    b.data['curves'] = List.generate(4, (_) => [0, 0, 128, 220, 255, 255]);
    a.data['palette'] = {'color': -90, 'tone': -70, 'amount': 100};
    b.data['palette'] = {'color': 80, 'tone': 70, 'amount': 100};
    a.data['cleanupData'] = 'target-analysis';
    b.data['cleanupData'] = 'reference-analysis';
    final next = toneMatchRecipe(
      a.data,
      b.data,
      stats(120),
      stats(120),
      const ToneMatchOptions(amount: 1),
    );
    expect((next['values'] as List)[1], closeTo(-20, 1));
    expect((next['values'] as List)[7], closeTo(-80, 2));
    expect(next['hsl'][0], -49);
    expect(next['curves'][0][3], 101);
    expect(next['palette']['color'], -88);
    expect(next['cleanupData'], 'target-analysis');
    final full = toneMatchRecipe(
      a.data,
      b.data,
      stats(120),
      stats(120),
      const ToneMatchOptions(amount: 100),
    );
    expect(full['curves'], b.data['curves']);
    expect(
      () => toneMatchRecipe(
        a.data,
        {
          ...b.data,
          'curves': [
            [0, 10000],
          ],
        },
        stats(120),
        stats(120),
        const ToneMatchOptions(),
      ),
      throwsA(isA<AppFailure>()),
    );
  });
  test('zero matching preserves an existing preset without unpacking reference bytes', () async {
    final (_, _, root) = setup();
    final core = WorkflowDraftCore()..root = root.path;
    final state = AppState(core)
      ..photos = [
        const Photo('reference', 'a.jpg', {}),
        const Photo('target', 'b.jpg', {}),
      ];
    addTearDown(state.dispose);
    final recipe = Recipe().data..['presetId'] = 'f' * 64;
    core.drafts['target'] = recipe;
    final session = MatchSession(state, [
      {'id': 'reference'},
      {'id': 'target'},
    ]);
    await session.applyMatch(0, const ToneMatchOptions(amount: 0), (_, _) {});
    expect(core.drafts['target'], recipe);
    await session.close();
  });
  test(
    'reopening an automatic region preserves mask adjustments amount and name',
    () async {
      final (state, core, _) = setup();
      final local = core.fixture,
          saved = object((local['regions'] as List).first);
      final c = controller(
        state,
        'local',
        recipe: {...Recipe().data, 'localData': local['localData']},
      );
      await c.initialize();
      expect(c.error, isNull);
      expect(c.style, EditorCreativeController.retainedStyle);
      expect(c.amount, (saved['amount'] as num) * 100);
      final value = object(
        core.calls.lastWhere((x) => x.$1 == 'local.change').$2['value'],
      );
      expect(value['adjustments'], saved['adjustments']);
      expect(value.containsKey('coverage'), isFalse);
      expect(value.containsKey('name'), isFalse);
      expect(core.calls.any((x) => x.$1 == 'media.retouchAnalyze'), isFalse);
      c.commitLocal();
      c.dispose();
    },
  );
  testWidgets(
    'rapidly hiding a risk overlay cannot display a late decoded mask',
    (tester) async {
      final (state, _, _) = setup();
      final c = controller(state, 'health')..afterAnalysis = stats(255);
      await tester.runAsync(() async {
        final first = c.showRisk('highlights');
        await c.showRisk('highlights');
        await first;
      });
      expect(c.risk, isEmpty);
      expect(c.overlay, isNull);
      c.dispose();
    },
  );
  test('recipe import prevents overlapping loads and resets busy after native errors', () async {
    final (state, core, root) = setup();
    final file = File('${root.path}/recipe.huevia')
      ..writeAsStringSync(
        jsonEncode({
          'kind': 'huevia.recipe',
          'schema': 1,
          'recipe': Recipe().data,
          'preset': '',
        }),
      );
    final c = controller(state, 'recipe');
    core.unpack = Completer<Json>();
    final first = c.importCard(source: XFile(file.path));
    while (!core.calls.any((x) => x.$1 == 'recipe.unpack')) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(c.busy, isTrue);
    await c.importCard(source: XFile(file.path));
    expect(core.calls.where((x) => x.$1 == 'recipe.unpack').length, 1);
    core.unpack!.completeError(const AppFailure('无效配方'));
    await expectLater(first, throwsA(isA<AppFailure>()));
    expect(c.busy, isFalse);
    expect(c.candidate, c.committed);
    expect(c.message, isNull);
    c.dispose();
  });
  test('a malformed capture job cannot block later output or import later manual edits', () async {
    final (state, core, root) = setup();
    final original = state.photos.first;
    final second = File('${root.path}/originals/second.jpg')
      ..writeAsBytesSync([4, 5, 6]);
    state.photos.add(Photo(second.path, 'SECOND.JPG', {'raw': false}));
    final store = CreativeStore(state);
    await store.update(
      (data) => data['captureJobs'] = {
        original.path: 'damaged journal entry',
        second.path: {'phase': 'queued', 'plan': plan().data},
      },
    );
    await resumeCapturePlans(state);
    final jobs = (await store.read())['captureJobs'];
    expect(jobs[original.path]['phase'], 'failed');
    expect(jobs[second.path]['phase'], 'complete');
    final export = core.calls.singleWhere((x) => x.$1 == 'media.export').$2;
    expect(export['expectedSourceSha'], 'a' * 64);
    expect(export['recipe']['values'], List.filled(17, 0));
    expect(export['recipe']['border']['model'], '摄影师');
    expect(export['longEdge'], 2048);
    expect(state.photos.first.name, startsWith('活动_外拍_'));
    expect(File(original.path).readAsBytesSync(), [1, 2, 3]);
    await resumeCapturePlans(state);
    expect(core.calls.where((x) => x.$1 == 'media.export').length, 1);
    expect(core.calls.any((x) => x.$1.startsWith('camera.')), isFalse);
  });
  test('capture import cannot register output after account change and notices are isolated', () async {
    final (state, core, _) = setup();
    final store = CreativeStore(state), original = state.photos.single;
    await rememberCapturePlan(state, original, plan());
    capturePlanNotice(state).value = '旧账号任务';
    core.importing = Completer<void>();
    final work = resumeCapturePlans(state);
    while (!core.exportStarted) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    state.session = {
      'user': {'id': 'new-owner'},
    };
    expect(capturePlanNotice(state).value, isEmpty);
    core.importing!.complete();
    await work;
    expect(state.photos.map((x) => x.path), [original.path]);
    expect(await CreativeStore(state).read(), {'schema': 1});
    expect(
      jsonDecode(
        store.file.readAsStringSync(),
      )['captureJobs'][original.path]['phase'],
      anyOf('queued', 'processing'),
    );
  });
  test('identical capture output keeps the source name and does not annotate it as its own copy', () async {
    final (state, core, _) = setup();
    final original = state.photos.single;
    core.importTarget = original.path;
    await rememberCapturePlan(state, original, plan());
    await resumeCapturePlans(state);
    expect(state.photos.single.name, original.name);
    expect(state.photos.single.info.containsKey('captureSource'), isFalse);
  });
}
