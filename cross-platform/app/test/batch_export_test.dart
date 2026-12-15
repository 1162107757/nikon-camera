import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/album_batch.dart';
import 'package:huevia/batch_export.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/raw_appearance.dart';
import 'package:huevia/theme.dart';
import 'package:path/path.dart' as p;

class BatchReferenceCore extends HueviaCore {
  Json? developed;
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'media.rawDevelop') developed = payload;
    throw const AppFailure('Stop after inspecting the native RAW request');
  }
}

class AiBatchCore extends HueviaCore {
  final exports = <Json>[];
  int publications = 0;
  bool fail = false;

  String digest(String path) =>
      sha256.convert(File(path).readAsBytesSync()).toString();

  @override
  Future<Json> gallerySavePermission() async => {'granted': true};

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'media.info') return {'raw': false};
    if (operation == 'draft.load') {
      final path = payload['path'] as String;
      final recipe = Recipe()..setValue(0, File(path).readAsBytesSync().first);
      return {'recipe': recipe.data, 'sourceSha': digest(path)};
    }
    if (operation == 'media.export') {
      exports.add(payload);
      if (fail) throw const AppFailure('暂停测试导出');
      final output = File(p.join(root, 'photo-versions', 'output.jpg'));
      await output.parent.create(recursive: true);
      await output.writeAsBytes([1, 2, 3]);
      return {'id': 'c' * 64, 'path': output.path};
    }
    if (operation == 'gallery.publish') {
      publications++;
      // The gallery accepted its copy, but the local index cannot read it.
      await File(p.join(root, 'photo-versions', 'output.jpg')).delete();
      return {'published': true, 'identifier': 'saved'};
    }
    throw AppFailure(operation);
  }
}

class BatchCore extends HueviaCore {
  final calls = <String>[];
  final recipes = <Json>[];
  bool failSecond = false;
  bool realOutputs = false;
  int secondExposure = 3;
  Future<void> Function()? afterFirst;
  @override
  Future<void> cancel(String jobId) async {}
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    final path = payload['path'] as String;
    calls.add('$operation:$path');
    if (operation == 'draft.load') {
      final recipe = Recipe();
      recipe.setValue(0, path.endsWith('a.jpg') ? 2 : secondExposure);
      return {'recipe': recipe.data};
    }
    if (operation == 'media.export') {
      recipes.add(object(payload['recipe']));
      if (path.endsWith('a.jpg')) await afterFirst?.call();
      if (path.endsWith('b.jpg') && failSecond) {
        throw const AppFailure('测试编码失败');
      }
      if (realOutputs) {
        final file = File(p.join(root, 'photo-versions', p.basename(path)));
        await file.parent.create(recursive: true);
        await file.writeAsBytes([1, 2, 3]);
        return {'path': file.path};
      }
      return {'path': '/private/versions/${path.split('/').last}'};
    }
    throw AppFailure(operation);
  }
}

void main() {
  (AppState, AiBatchCore, Photo) aiSetup() {
    final directory = Directory.systemTemp.createTempSync('huevia-ai-batch-');
    addTearDown(() => directory.delete(recursive: true));
    final core = AiBatchCore()..root = directory.path;
    final file = File(p.join(core.root, 'originals', 'source.jpg'));
    file.parent.createSync();
    file.writeAsBytesSync([2]);
    final original = Photo(file.path, 'source.jpg', {});
    final state = AppState(core)..photos = [original];
    addTearDown(state.dispose);
    return (state, core, original);
  }

  Future<Photo> selectAi(
    AppState state,
    AiBatchCore core,
    Photo original,
    int value,
  ) async {
    final input = File(p.join(core.root, 'generated.jpg'))
      ..writeAsBytesSync([value]);
    return state.importPhoto(
      XFile(input.path),
      aiSource: AiPhotoSource(original, '', core.digest(original.path)),
    );
  }

  test(
    'AI export retries preserve pixels and adjustments until a new task starts',
    () async {
      final (state, core, original) = aiSetup();
      final first = await selectAi(state, core, original, 5);
      BatchExport open() => BatchExport(
        state,
        [
          {'id': original.path},
        ],
        phone: false,
        currentEffects: true,
      );
      final failed = open();
      core.fail = true;
      await failed.run();
      expect(failed.failed, 1);
      failed.dispose();
      final second = await selectAi(state, core, original, 7);
      core.fail = false;
      final resumed = open();
      await resumed.run();
      expect(resumed.done, true);
      resumed.dispose();
      final fresh = open();
      await fresh.run();
      expect(fresh.done, true);
      fresh.dispose();
      expect(core.exports.map((e) => e['path']), [
        first.path,
        first.path,
        second.path,
      ]);
      expect(core.exports.map((e) => e['recipe']['values'][0]), [5, 5, 7]);
      for (final request in core.exports) {
        expect(request['snapshot'], true);
        expect(
          request['expectedSourceSha'],
          core.digest(request['path'] as String),
        );
      }
      expect(state.photos.single.path, original.path);
    },
  );

  test('RAW current effects use the working JPEG’s AI edit and a local index failure never republishes', () async {
    final (state, core, working) = aiSetup();
    final raw = Photo(
      p.join(core.root, 'originals', 'first.nef'),
      'first.nef',
      {'raw': true, 'lastDevelopment': rawCameraReferenceSettings},
    );
    File(raw.path).writeAsBytesSync([9]);
    final jpeg = Photo(working.path, working.name, {
      'rawSource': raw.path,
      'development': rawCameraReferenceSettings,
      'rawColorStatus': rawCameraReferenceAppearance,
      'editingBase': 'RAW_LINEAR_16',
    });
    state.photos = [raw, jpeg];
    final result = await selectAi(state, core, jpeg, 6);
    final batch = BatchExport(
      state,
      [
        {'id': raw.path},
      ],
      phone: false,
      currentEffects: true,
    );
    addTearDown(batch.dispose);
    await batch.run(systemAlbum: true);
    await batch.run(systemAlbum: true);
    expect(batch.done, true);
    expect(batch.failed, 0);
    expect(batch.items.single.receipt?['appAlbumUpdated'], false);
    expect(core.exports.single['path'], result.path);
    expect(core.publications, 1);
  });

  test('a changed AI input cannot silently export the original', () async {
    final (state, core, original) = aiSetup();
    await selectAi(state, core, original, 5);
    File(original.path).writeAsBytesSync([4]);
    final batch = BatchExport(
      state,
      [
        {'id': original.path},
      ],
      phone: false,
      currentEffects: true,
    );
    addTearDown(batch.dispose);
    await batch.run();
    expect(batch.failed, 1);
    expect(core.exports, isEmpty);
  });

  (AppState, BatchCore, List<Json>) setup() {
    final core = BatchCore();
    final directory = Directory.systemTemp.createTempSync('huevia-batch-');
    core.root = directory.path;
    addTearDown(() => directory.delete(recursive: true));
    final state = AppState(core)
      ..photos = [
        const Photo('/private/originals/a.jpg', '第一张.jpg', {}),
        const Photo('/private/originals/b.jpg', '第二张.jpg', {}),
      ];
    return (
      state,
      core,
      state.photos
          .map(
            (photo) => <String, dynamic>{
              'id': photo.path,
              'name': photo.name,
              'date': 0,
            },
          )
          .toList(),
    );
  }

  test('Batch freezes every recipe before export and retains per-photo adjustments', () async {
    final (state, core, rows) = setup();
    core.afterFirst = () async => core.secondExposure = 12;
    final batch = BatchExport(state, rows, phone: false);
    addTearDown(batch.dispose);
    await batch.run(presetId: 'preset', amount: 42);
    expect(
      core.calls.take(2).every((call) => call.startsWith('draft.load')),
      isTrue,
    );
    expect(core.recipes.map((recipe) => (recipe['values'] as List).first), [
      2,
      3,
    ]);
    expect(
      core.recipes.every(
        (recipe) => recipe['presetId'] == 'preset' && recipe['strength'] == 42,
      ),
      isTrue,
    );
    expect(batch.completed, 2);
  });

  test('A new current-effect export snapshots fresh edits after the previous export completed', () async {
    final (state, core, rows) = setup();
    core.realOutputs = true;
    final first = BatchExport(state, rows, phone: false, currentEffects: true);
    await first.run();
    expect(first.done, isTrue);
    final operations = first.items.map((item) => item.operation).toList();
    first.dispose();
    core.secondExposure = 12;
    final next = BatchExport(state, rows, phone: false, currentEffects: true);
    expect(next.locked, isFalse);
    expect(
      next.items.every((item) => item.recipe == null && item.output == null),
      isTrue,
    );
    expect(
      next.items.map((item) => item.operation).toList(),
      isNot(operations),
    );
    await next.run();
    expect((core.recipes.last['values'] as List)[0], 12);
    expect(next.done, isTrue);
    next.dispose();
    state.dispose();
  });

  test('Current-effect export cannot silently replace the selected photos with a unified preset', () async {
    final (state, core, rows) = setup();
    final batch = BatchExport(state, rows, phone: false, currentEffects: true);
    await expectLater(
      batch.run(presetId: 'replacement'),
      throwsA(isA<AppFailure>()),
    );
    expect(core.recipes, isEmpty);
    batch.dispose();
    state.dispose();
  });

  test('RAW current-effect export reuses the existing developed photo and its saved adjustments', () async {
    final (state, core, _) = setup();
    final directory = Directory(p.join(core.root, 'originals'))..createSync();
    final source = File(p.join(directory.path, 'raw.nef'))
      ..writeAsBytesSync([9, 8, 7]);
    final working = File(p.join(directory.path, 'working.jpg'))
      ..writeAsBytesSync([3, 2, 1]);
    const settings = rawCameraReferenceSettings;
    state.photos = [
      Photo(source.path, 'RAW.NEF', {'raw': true, 'lastDevelopment': settings}),
      Photo(working.path, 'RAW.jpg', {
        'rawSource': source.path,
        'development': settings,
        'rawColorStatus': rawCameraReferenceAppearance,
        'editingBase': 'RAW_LINEAR_16',
      }),
    ];
    final batch = BatchExport(
      state,
      [
        {'id': source.path},
      ],
      phone: false,
      currentEffects: true,
    );
    await batch.prepare(batch.items.single);
    expect(batch.items.single.photo!.path, working.path);
    expect(
      (batch.items.single.recipe!['values'] as List)[0],
      core.secondExposure,
    );
    expect(
      core.calls.any((call) => call.startsWith('media.rawDevelop')),
      isFalse,
    );
    expect(source.readAsBytesSync(), [9, 8, 7]);
    batch.dispose();
    state.dispose();
  });
  test('Batch retries failures without repeating completed outputs or changing frozen settings', () async {
    final (state, core, rows) = setup();
    core.failSecond = true;
    final batch = BatchExport(state, rows, phone: false);
    addTearDown(batch.dispose);
    await batch.run();
    expect(batch.completed, 1);
    expect(batch.failed, 1);
    core.failSecond = false;
    core.secondExposure = 20;
    await batch.run(presetId: 'must-not-replace', exportSize: 'share');
    expect(batch.completed, 2);
    expect(batch.failed, 0);
    expect(
      core.calls
          .where((call) => call == 'media.export:/private/originals/a.jpg')
          .length,
      1,
    );
    expect((core.recipes.last['values'] as List).first, 3);
    expect(core.recipes.last['presetId'], '');
    expect(batch.size, 'full');
  });
  test(
    'Cancellation keeps completed outputs and resumes only remaining photos',
    () async {
      final (state, core, rows) = setup();
      final batch = BatchExport(state, rows, phone: false);
      addTearDown(batch.dispose);
      core.afterFirst = batch.cancel;
      await batch.run();
      expect(batch.completed, 1);
      expect(batch.stopped, isTrue);
      expect(core.recipes.length, 1);
      core.afterFirst = null;
      await batch.run();
      expect(batch.completed, 2);
      expect(core.recipes.length, 2);
    },
  );
  test(
    'Changing account prevents remaining exports and all later retries',
    () async {
      final (state, core, rows) = setup();
      final batch = BatchExport(state, rows, phone: false);
      addTearDown(batch.dispose);
      core.afterFirst = () async {
        state.session = {
          'user': {'id': 'other'},
        };
        state.notifyListeners();
      };
      await batch.run();
      expect(batch.accountInvalid, isTrue);
      expect(core.recipes.length, 1);
      await batch.run();
      expect(core.recipes.length, 1);
    },
  );
  test('Batch refuses duplicate sources and an unbounded selection', () {
    final (state, _, rows) = setup();
    expect(
      () => BatchExport(state, [rows.first, rows.first], phone: false),
      throwsA(isA<AppFailure>()),
    );
    expect(
      () => BatchExport(
        state,
        List.generate(101, (i) => {'id': '$i'}),
        phone: false,
      ),
      throwsA(isA<AppFailure>()),
    );
  });
  test('Batch RAW preparation carries the persisted JPEG reference into the current private root', () async {
    final core = BatchReferenceCore()..root = '/new';
    final state = AppState(core)
      ..photos = [
        Photo('/new/originals/source.nef', 'SOURCE.NEF', {
          'raw': true,
          'rawJpegReference': {
            'relativePath': 'originals/reference.jpg',
            'name': 'PAIR.JPG',
            'sha256': 'a' * 64,
            'sourceSha': 'b' * 64,
          },
        }),
      ];
    final batch = BatchExport(state, [
      {'id': state.photos.first.path},
    ], phone: false);
    await expectLater(
      batch.prepare(batch.items.first),
      throwsA(isA<AppFailure>()),
    );
    expect(
      core.developed?['reference']['path'],
      p.normalize('/new/originals/reference.jpg'),
    );
    expect(core.developed?['reference']['sha256'], 'a' * 64);
    expect(core.developed?['reference']['sourceSha'], 'b' * 64);
    expect(
      core.developed?['settings']['appearance'],
      rawCameraReferenceAppearance,
    );
    batch.dispose();
    state.dispose();
  });
  for (final viewport in const [
    (Size(375, 812), 1.0),
    (Size(375, 812), 2.0),
    (Size(812, 375), 2.0),
  ]) {
    testWidgets(
      'Album selection groups photos and opens a full-page batch with fixed actions at $viewport',
      (tester) async {
        final (state, _, rows) = setup();
        tester.view.physicalSize = viewport.$1;
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(viewport.$2)),
              child: child!,
            ),
            home: AlbumSelectionPage(state: state, rows: rows, phone: false),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '批量编辑'))
              .onPressed,
          isNull,
        );
        await tester.tap(find.byTooltip('日期未知，共 2 张，选择整组'));
        await tester.pumpAndSettle();
        expect(find.text('已选 2 张'), findsOneWidget);
        await tester.tap(find.text('批量编辑'));
        await tester.pumpAndSettle();
        expect(find.text('开始批量导出'), findsOneWidget);
        final batch =
            tester
                    .widget<ListenableBuilder>(
                      find.byWidgetPredicate(
                        (widget) =>
                            widget is ListenableBuilder &&
                            widget.listenable is BatchExport,
                      ),
                    )
                    .listenable
                as BatchExport;
        await tester.tap(find.text('开始批量导出'));
        expect(batch.busy, isTrue);
        // Journal IO needs the real event loop; its existing Future chain and
        // UI listeners also need the widget zone's microtasks to be pumped.
        final elapsed = Stopwatch()..start();
        while (batch.busy && elapsed.elapsed < const Duration(seconds: 15)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(batch.busy, isFalse, reason: 'Journal IO did not finish');
        expect(batch.completed, 2);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('已保存成品 2/2 张'),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('已保存成品 2/2 张'), findsOneWidget);
        expect(find.text('分享已完成的 2 张'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        state.dispose();
      },
    );
  }
}
