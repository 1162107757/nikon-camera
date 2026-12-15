import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_retouch_photo.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/versions.dart';
import 'package:path/path.dart' as p;

class _Core extends HueviaCore {
  _Core(String dir) {
    root = dir;
  }
  final calls = <(String, Json, String?)>[];
  int width = 90;
  bool fail = false, wrongFile = false, damaged = false;
  Uint8List jpeg = Uint8List.fromList([
    255,
    216,
    255,
    224,
    0,
    4,
    9,
    9,
    255,
    218,
    0,
    2,
    1,
    2,
    255,
    217,
  ]);
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add((operation, payload, jobId));
    if (operation == 'source.inspect') {
      expect(payload['owner'], 'owner');
      expect(payload['expectedSourceSha'], 'a' * 64);
      return {
        'sourceSha': damaged ? 'f' * 64 : 'a' * 64,
        'path': wrongFile ? 'wrong-file' : payload['path'],
      };
    }
    if (operation == 'media.retouchChange') {
      expect(payload['action'], 'beforeZones');
      expect(payload['localData'], 'manual-with-zones');
      expect(payload['expectedSourceSha'], 'a' * 64);
      expect(payload['owner'], 'owner');
      return damaged ? {} : {'localData': 'manual-only'};
    }
    if (operation == 'version.list') {
      return {
        'items': [
          {
            'id': 'abc',
            'name': 'AI 修图副本',
            'width': 90,
            'height': 60,
            'createdAt': 123,
            'generated': true,
            'sourceAvailable': true,
          },
        ],
      };
    }
    final base = p.join(root, 'previews', 'ai-${payload['token']}');
    final output = File('$base.jpg');
    final result = <String, dynamic>{
      'width': width,
      'height': 60,
      'sourceSha': 'a' * 64,
      'bytes': jpeg.length,
      'sha256': sha256.convert(jpeg).toString(),
      'path': wrongFile ? payload['path'] : output.path,
    };
    if (operation == 'media.aiSave') {
      return {
        ...result,
        'id': 'f' * 64,
        'generated': true,
        'sha256': damaged ? 'changed' : payload['generatedSha'],
      };
    }
    expect(payload['owner'], 'owner');
    expect(payload['expectedSourceSha'], 'a' * 64);
    if (operation == 'media.aiPrepare') {
      expect(await File('$base.input').readAsBytes(), jpeg);
    }
    await output.writeAsBytes(jpeg);
    if (fail) throw const AppFailure('failed');
    if (damaged) result['sha256'] = '0' * 64;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Core core;
  late Directory dir;
  late Photo photo;
  late Json recipe;
  late AiRetouchPhoto source;
  AiRetouchPhoto make() => AiRetouchPhoto(
    core: core,
    photo: photo,
    owner: 'owner',
    sourceSha: 'a' * 64,
    recipe: recipe,
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('huevia-ai-test-');
    core = _Core(dir.path);
    photo = Photo(p.join(dir.path, 'original.jpg'), 'original.jpg', {});
    await File(photo.path).writeAsString('original');
    recipe = {
      'values': <int>[6],
    };
    source = make();
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  bool clean() => Directory(p.join(dir.path, 'previews')).listSync().isEmpty;
  test('whole-image requests remove only portrait zones without touching the source draft', () async {
    expect(await source.withoutPortraitZones(), same(source));
    expect(core.calls, isEmpty);
    recipe['localData'] = 'manual-with-zones';
    final original = make();
    final base = await original.withoutPortraitZones(job: 'before-patches');
    expect(core.calls.single.$3, 'before-patches');
    await base.render(maxEdge: 2048);
    expect(core.calls.last.$2['recipe']['localData'], 'manual-only');
    expect(core.calls.last.$2['recipe']['values'], [6]);
    await original.render(maxEdge: 1280);
    expect(core.calls.last.$2['recipe']['localData'], 'manual-with-zones');
    expect(recipe['localData'], 'manual-with-zones');
    core.damaged = true;
    await expectLater(
      original.withoutPortraitZones(),
      throwsA(isA<AppFailure>()),
    );
    expect(core.calls.last.$1, 'media.retouchChange');
  });
  test('reference reuse verifies source identity and honors edge, aspect and cache retirement', () async {
    final cache = AiReferenceCache();
    AiRetouchPhoto withCache() => AiRetouchPhoto(
      core: core,
      photo: photo,
      owner: 'owner',
      sourceSha: 'a' * 64,
      recipe: recipe,
      references: cache,
    );
    int renders() =>
        core.calls.where((item) => item.$1 == 'media.aiRender').length;
    core.width = 601;
    final first = await withCache().render(maxEdge: 2048);
    expect(() => first[3] = 0, throwsUnsupportedError);
    int hits = 0;
    final second = await withCache().render(
      maxEdge: 2048,
      onReuse: () => hits++,
    );
    expect(identical(first, second), isTrue);
    expect(hits, 1);
    expect(core.calls.last.$1, 'source.inspect');
    expect(renders(), 1);
    await expectLater(
      withCache().render(maxEdge: 2048, maxAspectRatio: 10),
      throwsA(isA<AppFailure>()),
    );
    core.damaged = true;
    await expectLater(
      withCache().render(maxEdge: 2048),
      throwsA(isA<AppFailure>()),
    );
    core.damaged = false;
    core.wrongFile = true;
    await expectLater(
      withCache().render(maxEdge: 2048),
      throwsA(isA<AppFailure>()),
    );
    core.wrongFile = false;
    expect(renders(), 1);
    await withCache().render(maxEdge: 1280);
    expect(renders(), 2);
    cache.clear();
    await withCache().render(maxEdge: 1280);
    expect(renders(), 3);
    expect(clean(), true);
  });

  test(
    'AI preview fits display pixels, without resizing the saved result',
    () async {
      core.width = 2400;
      final prepared = await source.prepare(core.jpeg);
      expect(prepared.previewWidth(const Size(360, 640), 3), 1080);
      expect(prepared.previewWidth(const Size(1024, 1024), 2), isNull);
      expect(prepared.width, 2400);
      expect(await File(prepared.path).readAsBytes(), core.jpeg);
      await prepared.dispose();
      expect(clean(), true);
    },
  );
  test(
    'rejects excessively wide reference photos and clears the temporary JPEG',
    () async {
      core.width = 601;
      await expectLater(
        source.render(maxEdge: 1280, maxAspectRatio: 10),
        throwsA(
          isA<AppFailure>().having((e) => e.message, 'ratio', contains('10:1')),
        ),
      );
      expect(clean(), isTrue);
      core.width = 600;
      expect(await source.render(maxEdge: 1280, maxAspectRatio: 10), core.jpeg);
      expect(clean(), isTrue);
    },
  );
  test('renders one immutable snapshot at both supported edges and removes private files', () async {
    (recipe['values'] as List)[0] = 99;
    for (final edge in [1280, 2048]) {
      expect(await source.render(maxEdge: edge, job: 'test'), core.jpeg);
      final (op, body, job) = core.calls.last;
      expect(op, 'media.aiRender');
      expect(job, 'test');
      expect(body['maxEdge'], edge);
      expect(body['recipe']['values'], [6]);
      expect(clean(), isTrue);
    }
    await expectLater(source.render(maxEdge: 4096), throwsA(isA<AppFailure>()));
    expect(core.calls, hasLength(2));
  });
  test(
    'rejects metadata, replaced JPEG and paths pointing to original',
    () async {
      core.jpeg[3] = 225;
      await expectLater(
        source.render(maxEdge: 1280),
        throwsA(isA<AppFailure>()),
      );
      core.jpeg[3] = 224;
      core.damaged = true;
      await expectLater(
        source.render(maxEdge: 1280),
        throwsA(isA<AppFailure>()),
      );
      core.damaged = false;
      core.wrongFile = true;
      await expectLater(
        source.render(maxEdge: 1280),
        throwsA(isA<AppFailure>()),
      );
      expect(await File(photo.path).readAsString(), 'original');
      expect(clean(), isTrue);
    },
  );
  test(
    'remote image is staged, only its cleaned JPEG survives until dispose',
    () async {
      final result = await source.prepare(core.jpeg);
      expect(core.calls.single.$1, 'media.aiPrepare');
      expect(File(result.path).existsSync(), isTrue);
      expect(Directory(p.dirname(result.path)).listSync(), hasLength(1));
      await expectLater(make().save(result), throwsA(isA<AppFailure>()));
      expect((await source.save(result))['generated'], isTrue);
      expect(core.calls.last.$1, 'media.aiSave');
      expect(core.calls.last.$2['token'], core.calls.first.$2['token']);
      core.damaged = true;
      await expectLater(source.save(result), throwsA(isA<AppFailure>()));
      await result.dispose();
      await result.dispose();
      await expectLater(source.save(result), throwsA(isA<AppFailure>()));
      expect(clean(), isTrue);
    },
  );
  test('failed decode removes both input and partial output', () async {
    core.fail = true;
    await expectLater(source.prepare(core.jpeg), throwsA(isA<AppFailure>()));
    expect(clean(), isTrue);
    await expectLater(
      source.prepare(Uint8List(16 * 1024 * 1024 + 1)),
      throwsA(isA<AppFailure>()),
    );
    expect(core.calls, hasLength(1));
  });
  testWidgets('generated versions keep view and share without recipe restore', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VersionsPage(core: core, owner: 'owner', path: photo.path),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('AI 修图副本'), findsOneWidget);
    await tester.tap(find.byTooltip('版本操作'));
    await tester.pumpAndSettle();
    expect(find.text('查看成品'), findsOneWidget);
    expect(find.text('分享成品'), findsOneWidget);
    expect(find.text('恢复此配方'), findsNothing);
  });
}
