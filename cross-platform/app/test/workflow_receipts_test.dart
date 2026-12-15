import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor_creative_controller.dart';
import 'package:huevia/pending_photo_review.dart';
import 'package:huevia/recipe_card.dart';
import 'package:huevia/recipe_card_library.dart';
import 'package:huevia/recipe_cards_page.dart';
import 'package:huevia/theme.dart';
import 'package:huevia/workflow_archive.dart';
import 'package:huevia/workflow_analysis.dart';
import 'package:path/path.dart' as p;

import 'creative_workflows_test.dart' show MatchSession;

class ReceiptCore extends HueviaCore {
  final drafts = <String, Json>{};
  final calls = <(String, Json)>[];
  final canceled = <String>[];
  final systemReceipts = <String, Json>{};
  Completer<void>? exportGate;
  final exportStarted = Completer<void>();
  bool failExport = false, wrongPhone = false;
  int imports = 0;
  String sha(String path) =>
      sha256.convert(File(path).readAsBytesSync()).toString();
  @override
  Future<void> cancel(String jobId) async {
    canceled.add(jobId);
  }

  @override
  Future<Json> gallerySavePermission() async => {'granted': true};
  @override
  Future<String> importFile(XFile file, {required bool preset}) async {
    imports++;
    final bytes = await file.readAsBytes(),
        id = sha256.convert(bytes).toString();
    final target = File(
      p.join(root, 'originals', '$id${p.extension(file.path)}'),
    );
    if (!target.existsSync()) await target.writeAsBytes(bytes);
    return target.path;
  }

  @override
  Future<Json> call(String op, [Json args = const {}, String? jobId]) async {
    calls.add((op, workflowCopy(args)));
    final path = args['path'] as String?;
    if (op == 'draft.load') {
      return {
        'sourceSha': File(path!).existsSync() ? sha(path) : 'fixture',
        'recipe': workflowCopy(drafts[path] ?? Recipe().data),
      };
    }
    if (op == 'draft.save') {
      drafts[path!] = workflowCopy(object(args['recipe']));
      return {'recipe': workflowCopy(drafts[path]!)};
    }
    if (op == 'recipe.pack') {
      return {
        'bundle': {
          'kind': 'huevia.recipe',
          'preset': '',
          'schema': 1,
          'recipe': args['recipe'],
        },
      };
    }
    if (op == 'recipe.unpack') {
      return {'recipe': workflowCopy(object(args['recipe'])), 'name': '恢复配方'};
    }
    if (op == 'media.info') return {'width': 64, 'height': 64, 'raw': false};
    if (op == 'media.export') {
      if (args['snapshot'] == true && args['expectedSourceSha'] != sha(path!)) {
        throw const AppFailure('导出快照与原图不匹配。');
      }
      if (!exportStarted.isCompleted) exportStarted.complete();
      await exportGate?.future;
      if (failExport) throw const AppFailure('模拟导出失败');
      final file = File(p.join(root, 'output.jpg'))
        ..writeAsBytesSync([21, 22, 23]);
      return {'path': file.path, 'id': 'version'};
    }
    if (op == 'gallery.access') return {'access': 'full'};
    if (op == 'gallery.import') {
      return {'path': '$root/originals/source.png', 'name': 'phone.png'};
    }
    if (op == 'gallery.identity') {
      return {
        'sourceSha': wrongPhone ? 'changed' : sha('$root/originals/source.png'),
      };
    }
    if (op == 'gallery.publishOriginal') {
      final id = args['operationId'] as String;
      expect(sha(path!), args['expectedSourceSha']);
      return systemReceipts.putIfAbsent(
        id,
        () => {
          'published': true,
          'verified': true,
          'uri': 'content://saved/$id',
        },
      );
    }
    if (op == 'media.reviewPreview') {
      return {'path': '$root/originals/source.png', 'width': 64, 'height': 64};
    }
    throw AppFailure('Unexpected $op');
  }
}

(AppState, ReceiptCore, Directory) fixture() {
  final root = Directory.systemTemp.createTempSync('huevia-receipts-');
  Directory(p.join(root.path, 'originals')).createSync();
  final core = ReceiptCore()..root = root.path;
  final image = File('test/fixtures/creative-analysis.png').readAsBytesSync();
  for (final name in ['source.png', 'target.png']) {
    File(p.join(root.path, 'originals', name)).writeAsBytesSync(image);
  }
  final state = AppState(core)
    ..photos = [
      Photo(p.join(root.path, 'originals/source.png'), 'source.png', {
        'width': 64,
        'height': 64,
      }),
      Photo(p.join(root.path, 'originals/target.png'), 'target.png', {
        'width': 64,
        'height': 64,
      }),
    ];
  addTearDown(() {
    state.dispose();
    expect(p.isWithin(Directory.systemTemp.path, root.path), isTrue);
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode != 32) rethrow;
    }
  });
  return (state, core, root);
}

CapturePlan plan() => CapturePlan({
  'id': 'saved_test',
  'name': '人像出片',
  'format': 'jpeg',
  'preset': '',
  'prefix': '人像',
  'edge': 2048,
  'watermark': false,
});

Future<Json> card(RecipeCardLibrary library, Directory root) async {
  final bundle = {
    'kind': 'huevia.recipe',
    'preset': '',
    'schema': 1,
    'name': '测试配方',
    'recipe': Recipe().data,
  };
  final image = File('test/fixtures/creative-analysis.png').readAsBytesSync();
  final png = File('${root.path}/card.png')
    ..writeAsBytesSync(embedRecipeCard(image, bundle));
  final data = File('${root.path}/card.huevia')
    ..writeAsStringSync(jsonEncode(bundle));
  return library.add('测试配方', png.path, data.path);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('group match receipt survives closing and a fresh service restores exact previous draft', () async {
    final (state, core, _) = fixture();
    final original = Recipe().data
      ..['geometry'] = {'left': 100}
      ..['localData'] = 'mask';
    core.drafts[state.photos[1].path] = workflowCopy(original);
    final session = MatchSession(state, [
      for (final photo in state.photos) {'id': photo.path, 'name': photo.name},
    ]);
    await session.applyMatch(
      0,
      const ToneMatchOptions(color: false),
      (_, _) {},
    );
    await session.close();
    final history = MatchHistory(state),
        records = await MatchHistory(state).archive.list();
    expect(records.length, 1);
    expect(await history.undo(records.single['id'] as String), 1);
    expect(core.drafts[state.photos[1].path], original);
    expect(await history.undo(records.single['id'] as String), 0);
  });
  test('persistent undo skips later edits and is isolated from a different account', () async {
    final (state, core, _) = fixture();
    final session = MatchSession(state, [
      for (final photo in state.photos) {'id': photo.path},
    ]);
    await session.applyMatch(
      0,
      const ToneMatchOptions(color: false),
      (_, _) {},
    );
    final history = MatchHistory(state),
        record = (await MatchHistory(state).archive.list()).single;
    core.drafts[state.photos[1].path] = (Recipe()..setValue(2, 37)).data;
    expect(await history.undo(record['id'] as String), 0);
    state.session = {
      'user': {'id': 'another'},
    };
    expect(await MatchHistory(state).archive.list(), isEmpty);
    await expectLater(
      history.undo(record['id'] as String),
      throwsA(isA<AppFailure>()),
    );
    await session.close();
  });
  test(
    'undo reconciles an interrupted restore without overwriting a newer edit',
    () async {
      final (state, core, _) = fixture();
      final history = MatchHistory(state),
          id = workflowId(),
          photo = state.photos.first;
      final before = Recipe().data, after = (Recipe()..setValue(1, 12)).data;
      core.drafts[photo.path] = before;
      await history.archive.write(id, {
        'created': 1,
        'photos': [
          {
            'path': photo.path,
            'sourceSha': core.sha(photo.path),
            'before': before,
            'after': after,
            'restoring': before,
          },
        ],
      });
      expect(await history.undo(id), 0);
      expect((await history.archive.read(id))['photos'][0]['undone'], isTrue);
      expect(core.calls.where((x) => x.$1 == 'draft.save'), isEmpty);
    },
  );
  test(
    'malformed receipt cannot hide other records or escape owner directory',
    () async {
      final (state, _, _) = fixture();
      final archive = WorkflowArchive(CreativeStore(state), 'cards'),
          id = workflowId();
      await archive.write(id, {'created': 1});
      File(p.join(archive.directory.path, '${workflowId()}.json'))
          .writeAsStringSync('{broken');
      expect((await archive.list()).length, 1);
      expect(() => archive.file('../escape'), throwsA(isA<AppFailure>()));
    },
  );
  test('cancel a blocked export keeps original and camera; explicit retry uses a new token', () async {
    final (state, core, _) = fixture();
    final original = state.photos.first;
    core.exportGate = Completer<void>();
    await rememberCapturePlan(state, original, plan());
    final worker = resumeCapturePlans(state);
    await core.exportStarted.future;
    final store = CreativeStore(state),
        old = (await store.read())['captureJobs'][original.path]['token'];
    await changeCaptureJob(state, original.path, retry: false);
    core.exportGate!.complete();
    await worker;
    expect(core.imports, 0);
    expect(
      (await store.read())['captureJobs'][original.path]['phase'],
      'canceled',
    );
    await resumeCapturePlans(state);
    expect(core.calls.where((x) => x.$1 == 'media.export').length, 1);
    await changeCaptureJob(state, original.path, retry: true);
    await resumeCapturePlans(state);
    final job = (await store.read())['captureJobs'][original.path];
    expect(job['phase'], 'complete');
    expect(job['token'], isNot(old));
    expect(File(original.path).existsSync(), isTrue);
    expect(core.calls.where((x) => x.$1.startsWith('camera.')), isEmpty);
  });
  test('failed jobs wait for explicit retry and do not rerun merely by opening plans', () async {
    final (state, core, _) = fixture();
    final original = state.photos.first;
    core.failExport = true;
    await rememberCapturePlan(state, original, plan());
    await resumeCapturePlans(state);
    await resumeCapturePlans(state);
    expect(core.calls.where((x) => x.$1 == 'media.export').length, 1);
    core.failExport = false;
    await retryCapturePlans(state);
    expect(
      (await CreativeStore(state)
          .read())['captureJobs'][original.path]['phase'],
      'complete',
    );
  });
  test('deleting active custom plan stops future auto output but keeps frozen jobs and results', () async {
    final (state, _, _) = fixture();
    final store = CreativeStore(state);
    await rememberCapturePlan(state, state.photos.first, plan());
    await store.update((data) {
      data['plans'] = [plan().data];
      data['activePlan'] = plan().id;
    });
    final jobs = workflowCopy(object((await store.read())['captureJobs']));
    await deleteCapturePlan(state, plan().id);
    final data = await store.read();
    expect(data['plans'], isEmpty);
    expect(data['activePlan'], isNull);
    expect(data['captureJobs'], jobs);
    await expectLater(
      deleteCapturePlan(state, 'portrait'),
      throwsA(isA<AppFailure>()),
    );
  });
  test('removed output can be regenerated while completed existing output cannot duplicate', () async {
    final (state, _, _) = fixture();
    final original = state.photos.first;
    await rememberCapturePlan(state, original, plan());
    await resumeCapturePlans(state);
    await expectLater(
      changeCaptureJob(state, original.path, retry: true),
      throwsA(isA<AppFailure>()),
    );
    final store = CreativeStore(state),
        output = (await CreativeStore(state)
            .read())['captureJobs'][original.path]['output'];
    state.photos.removeWhere((photo) => photo.path == output);
    await changeCaptureJob(state, original.path, retry: true);
    await resumeCapturePlans(state);
    final row = (await store.read())['captureJobs'][original.path];
    expect(row['phase'], 'complete');
    expect(state.photos.any((photo) => photo.path == row['output']), isTrue);
  });
  test(
    'generated card is retained in the library before any share dialog opens',
    () async {
      final (state, _, _) = fixture();
      final controller = EditorCreativeController(
        state: state,
        photo: state.photos.first,
        owner: state.signedInOwner,
        recipe: Recipe().data,
        mode: 'recipe',
        isCurrent: () => true,
        onPreview: (_, _) {},
      );
      final files = await controller.generateCard();
      final library = RecipeCardLibrary(state),
          record = (await RecipeCardLibrary(state).archive.list()).single;
      expect(files.image, library.image(record['id'] as String).path);
      expect(files.bundle, library.bundle(record['id'] as String).path);
      expect(
        readRecipeCard(await File(files.image).readAsBytes()),
        readRecipeCard(await File(files.bundle).readAsBytes()),
      );
      controller.dispose();
    },
  );
  test('card library keeps original PNG recipe, supports rename and scoped deletion', () async {
    final (state, _, root) = fixture();
    final library = RecipeCardLibrary(state),
        row = await card(RecipeCardLibrary(state), root),
        id = row['id'] as String;
    final bytes = library.image(id).readAsBytesSync();
    expect(readRecipeCard(bytes)['name'], '测试配方');
    expect((await RecipeCardLibrary(state).archive.list()).length, 1);
    await library.rename(id, '我的配方');
    expect((await library.archive.read(id))['name'], '我的配方');
    final exported = library.image(id).copySync('${root.path}/exported.png');
    await library.remove(id);
    expect(await library.archive.list(), isEmpty);
    expect(library.image(id).existsSync(), isFalse);
    expect(exported.readAsBytesSync(), bytes);
    expect(File(state.photos.first.path).existsSync(), isTrue);
  });
  test('phone deletion requires identity equality; changed asset never reaches deletion', () async {
    final (state, core, _) = fixture();
    await state.linkPhonePhoto(state.photos.first, {
      'id': 'phone-source',
      'name': 'source.png',
    });
    final review = PendingPhotoReview(state);
    await review.store.update(
      (data) => data['review'] = {state.photos.first.path: 'pending'},
    );
    final selected = await review.prepareDeletion({state.photos.first.path});
    expect(
      (await review.verifiedPhoneSources(selected)).single['id'],
      'phone-source',
    );
    core.wrongPhone = true;
    await expectLater(
      review.verifiedPhoneSources(selected),
      throwsA(isA<AppFailure>()),
    );
    expect(core.calls.where((x) => x.$1.contains('delete')), isEmpty);
    expect(File(state.photos.first.path).existsSync(), isTrue);
    expect((await review.load()).length, 1);
  });
  testWidgets('card management remains usable at narrow width and large text', (
    tester,
  ) async {
    final (state, _, root) = fixture();
    await tester.runAsync(() => card(RecipeCardLibrary(state), root));
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.8)),
          child: child!,
        ),
        home: RecipeCardsPage(state: state, choose: true),
      ),
    );
    for (var i = 0; i < 30 && find.text('在当前照片预览').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('在当前照片预览'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
