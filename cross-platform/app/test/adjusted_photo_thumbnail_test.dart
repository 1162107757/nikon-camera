import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/adjusted_photo_thumbnail.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/raw_appearance.dart';
import 'package:path/path.dart' as p;

class AdjustedCore extends HueviaCore {
  final calls = <(String, Json)>[], cancelled = <String>[];
  Json? recipe = Recipe().data..['strength'] = 65;
  final drafts = <String, Json>{};
  Completer<Json>? pending;
  bool outside = false;
  int serial = 0;
  final files = <String>[];
  @override
  Future<void> cancel(String id) async {
    cancelled.add(id);
  }

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    calls.add((op, object(jsonDecode(jsonEncode(payload)))));
    if (op == 'draft.load') {
      return drafts[payload['path']] ??
          {'sourceSha': 'a' * 64, 'recipe': recipe};
    }
    if (op == 'media.reviewPreview') {
      final file = File(
        '$root/${outside ? 'outside' : 'previews'}/${serial++}.png',
      );
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1ioAAAAASUVORK5CYII=',
        ),
      );
      files.add(file.path);
      return pending?.future ?? {'path': file.path};
    }
    throw AppFailure(op);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Successful Copy and Undo invalidate previews; a read does not',
    () async {
      final real = HueviaCore();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            HueviaCore.channel,
            (_) async => jsonEncode({'changed': 1}),
          );
      try {
        await real.call('photo.copy');
        expect(real.editRevision.value, 1);
        await real.call('photo.copyUndo');
        expect(real.editRevision.value, 2);
        await real.call('media.info');
        expect(real.editRevision.value, 2);
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(HueviaCore.channel, null);
      }
    },
  );
  late Directory directory;
  late AdjustedCore core;
  late AppState state;
  late Photo photo;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('huevia-adjusted-thumb-');
    core = AdjustedCore()..root = directory.path;
    photo = Photo(
      p.join(directory.path, 'originals', 'photo.jpg'),
      '照片.jpg',
      {},
    );
    state = AppState(core)..photos = [photo];
  });
  tearDown(() {
    state.dispose();
    directory.deleteSync(recursive: true);
  });

  Future<void> show(
    WidgetTester tester, {
    Json? recipe,
    Json? row,
    bool phone = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.square(
            dimension: 200,
            child: AdjustedPhotoThumbnail(
              state: state,
              row: row ?? {'id': photo.path},
              phone: phone,
              original: const Text('原图预览'),
              recipe: recipe,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> settle(WidgetTester tester, {bool waitRender = true}) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (waitRender && find.byType(Image).evaluate().isNotEmpty) return;
      if (!waitRender &&
          (find.text('原图预览').evaluate().isNotEmpty ||
              find.byType(IconButton).evaluate().isNotEmpty)) {
        return;
      }
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Photo resultFor(Photo original, {String owner = '', String? sha}) {
    File(original.path).createSync(recursive: true);
    final path = p.join(directory.path, 'originals', 'ai.jpg');
    File(path).createSync();
    core.drafts[path] = {'sourceSha': 'b' * 64, 'recipe': null};
    return Photo(path, 'ai.jpg', {
      'aiOriginalV1': AiPhotoSource(original, owner, sha ?? 'a' * 64).link,
    });
  }

  Json lastPreview() =>
      core.calls.lastWhere((call) => call.$1 == 'media.reviewPreview').$2;

  testWidgets(
    'AI replaces the album thumbnail without a draft, Undo restores the source edits',
    (tester) async {
      final result = resultFor(photo);
      state.photos = [photo, result];
      await show(tester);
      await settle(tester);
      expect(find.byType(Image), findsOneWidget);
      expect(lastPreview()['path'], result.path);
      expect(lastPreview()['expectedSourceSha'], 'b' * 64);
      expect(lastPreview()['recipe'], Recipe().data);
      state.photos = [photo];
      state.notifyListeners();
      await tester.pump();
      await settle(tester);
      expect(lastPreview()['path'], photo.path);
      expect(lastPreview()['recipe'], core.recipe);
      await close(tester);
    },
  );

  testWidgets(
    'A linked phone RAW uses its developed AI result and only the active account draft',
    (tester) async {
      final row = {'id': 'asset-1', 'bytes': 30, 'modified': 100};
      final raw = Photo(
        p.join(directory.path, 'originals', 'raw.nef'),
        'raw.nef',
        {
          'raw': true,
          'gallerySources': [row],
          'lastDevelopment': {'appearance': rawRenderAppearance},
        },
      );
      final working = Photo(photo.path, photo.name, {
        'rawSource': raw.path,
        'development': rawAppearanceSettings(raw.info['lastDevelopment']),
      });
      final result = resultFor(working, owner: 'alice');
      final edited = Recipe().data..['strength'] = 23;
      core.drafts[result.path]!['recipe'] = edited;
      state.session = {
        'user': {'id': 'alice'},
      };
      state.photos = [raw, working, result];
      await show(tester, phone: true, row: row);
      await settle(tester);
      expect(lastPreview()['path'], result.path);
      expect(lastPreview()['recipe'], edited);
      state.session = {};
      state.notifyListeners();
      await tester.pump();
      await settle(tester);
      expect(lastPreview()['path'], working.path);
      expect(lastPreview()['owner'], '');
      expect(core.calls.where((call) => call.$1 == 'gallery.import'), isEmpty);
      await close(tester);
    },
  );

  testWidgets('Stale AI links never substitute a different source photo', (
    tester,
  ) async {
    final result = resultFor(photo, sha: 'c' * 64);
    state.photos = [photo, result];
    await show(tester);
    await settle(tester);
    expect(lastPreview()['path'], photo.path);
    expect(core.calls.where((call) => call.$2['path'] == result.path), isEmpty);
    await close(tester);
  });

  testWidgets(
    'Saved edits render a bounded read-only image; reuse cache and remove temporary output',
    (tester) async {
      await show(tester);
      await settle(tester);
      expect(find.byType(Image), findsOneWidget);
      final render = core.calls
          .singleWhere((c) => c.$1 == 'media.reviewPreview')
          .$2;
      expect(render['recipe'], core.recipe);
      expect(render['snapshot'], true);
      expect(render['expectedSourceSha'], 'a' * 64);
      expect(render['maxEdge'], 512);
      expect(core.files.every((file) => !File(file).existsSync()), true);
      await close(tester);
      await show(tester);
      await settle(tester);
      expect(
        core.calls.where((c) => c.$1 == 'media.reviewPreview'),
        hasLength(1),
      );
      expect(
        core.calls.where(
          (c) => !['draft.load', 'media.reviewPreview'].contains(c.$1),
        ),
        isEmpty,
      );
      await close(tester);
    },
  );

  testWidgets(
    'Source thumbnail uses the frozen current recipe, including geometry and border',
    (tester) async {
      state.photos = [photo, resultFor(photo)];
      final frozen = Recipe().data
        ..['strength'] = 88
        ..['geometry'] = {'turns': 1}
        ..['border'] = {'style': 'white'};
      await show(tester, recipe: frozen);
      await settle(tester);
      expect(lastPreview()['path'], photo.path);
      expect(
        core.calls
            .singleWhere((c) => c.$1 == 'media.reviewPreview')
            .$2['recipe'],
        frozen,
      );
      await close(tester);
    },
  );

  testWidgets(
    'Linked phone photo shares edited preview; unrelated phone photos never import',
    (tester) async {
      final row = {
        'id': 'asset-1',
        'name': '手机.jpg',
        'bytes': 20,
        'modified': 10,
      };
      state.photos = [
        Photo(photo.path, photo.name, {
          'gallerySources': [row],
        }),
      ];
      await show(tester, phone: true, row: row);
      await settle(tester);
      expect(find.byType(Image), findsOneWidget);
      expect(
        core.calls.singleWhere((c) => c.$1 == 'media.reviewPreview').$2['path'],
        photo.path,
      );
      await show(tester, phone: true, row: {...row, 'modified': 11});
      await settle(tester, waitRender: false);
      expect(find.text('原图预览'), findsOneWidget);
      expect(core.calls.where((c) => c.$1 == 'gallery.import'), isEmpty);
      await close(tester);
    },
  );

  testWidgets(
    'Revision refreshes edited pixels and Undo can return to the original',
    (tester) async {
      await show(tester);
      await settle(tester);
      core.recipe = {...core.recipe!, 'strength': 35};
      core.editRevision.value++;
      await settle(tester);
      // The old frame stays visible while replacing it; wait for the new native call.
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(
        core.calls
            .where((c) => c.$1 == 'media.reviewPreview')
            .last
            .$2['recipe']['strength'],
        35,
      );
      core.recipe = null;
      core.editRevision.value++;
      await settle(tester, waitRender: false);
      expect(find.text('原图预览'), findsOneWidget);
      await close(tester);
    },
  );

  testWidgets('An old account render is discarded and its preview removed', (
    tester,
  ) async {
    state.session = {
      'user': {'id': 'alice'},
    };
    core.pending = Completer<Json>();
    await show(tester);
    for (var i = 0; i < 20 && core.files.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(core.files, hasLength(1));
    state.session = {
      'user': {'id': 'bob'},
    };
    core.recipe = null;
    state.notifyListeners();
    core.pending!.complete({'path': core.files.single});
    await settle(tester, waitRender: false);
    expect(find.byType(Image), findsNothing);
    expect(core.cancelled, isNotEmpty);
    expect(File(core.files.single).existsSync(), false);
    await close(tester);
  });

  testWidgets('An out-of-scope preview path is neither read nor deleted', (
    tester,
  ) async {
    core.outside = true;
    await show(tester);
    await settle(tester, waitRender: false);
    expect(find.byType(Image), findsNothing);
    expect(find.byTooltip('调整后的预览暂不可用，点按重试'), findsOneWidget);
    expect(File(core.files.single).existsSync(), true);
    await close(tester);
  });
}
