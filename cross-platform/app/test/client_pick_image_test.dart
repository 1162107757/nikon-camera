import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/client_pick_image.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/domain.dart';
import 'package:path/path.dart' as p;

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1ioAAAAASUVORK5CYII=',
);

class _PickCore extends HueviaCore {
  final calls = <(String, Json)>[];
  final previews = <File>[];
  final cancelled = <String>[];
  Completer<void>? blocked;
  bool unsupported = false;
  Json? recipe;

  File image(String folder, String id) {
    final file = File(p.join(root, folder, id));
    file.parent.createSync(recursive: true);
    return file..writeAsBytesSync(_pixel);
  }

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    calls.add((op, payload));
    switch (op) {
      case 'draft.load':
        return {'sourceSha': 'b' * 64, 'recipe': recipe};
      case 'media.reviewPreview':
        if (unsupported) throw const AppFailure('缺少完整机内预览');
        final file = image('previews', '${previews.length}.png');
        previews.add(file);
        if (blocked != null) await blocked!.future;
        return {'path': file.path};
      case 'media.rawThumbnail':
        return {'path': image('raw-thumbnails', 'raw.png').path};
      default:
        throw StateError('Unexpected operation $op');
    }
  }

  @override
  Future<void> cancel(String jobId) async => cancelled.add(jobId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppState app;
  late _PickCore core;
  late Photo raw, jpeg, output;
  setUp(() {
    root = Directory.systemTemp.createTempSync('huevia-client-image-');
    core = _PickCore()..root = root.path;
    raw = Photo(core.image('originals', 'a.nef').path, 'A.NEF', {'raw': true});
    jpeg = Photo(core.image('originals', 'b.jpg').path, 'B.JPG', {});
    output = Photo(core.image('originals', 'c.jpg').path, 'C.JPG', {
      'captureSource': jpeg.path,
    });
    app = AppState(core)
      ..session = {
        'user': {'id': 'alice'},
      }
      ..photos = [raw, jpeg, output];
  });
  tearDown(() {
    app.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester,
    Photo photo, {
    bool thumb = false,
    String project = '',
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox.square(
          dimension: 240,
          child: ClientPickImage(
            state: app,
            photo: photo,
            thumbnail: thumb,
            projectId: project,
          ),
        ),
      ),
    ),
  );
  Future<void> wait(WidgetTester tester, [bool Function()? condition]) async {
    for (var i = 0; i < 50; ++i) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (condition?.call() ?? find.byType(Image).evaluate().isNotEmpty) return;
    }
    fail('Timed out, operations: ${core.calls.map((c) => c.$1)}');
  }

  Image image(WidgetTester tester) => tester.widget(find.byType(Image));
  String source(WidgetTester tester) =>
      ((image(tester).image as ResizeImage).imageProvider as FileImage)
          .file
          .path;

  testWidgets('RAW workbench edits use the original and independent sizes', (
    tester,
  ) async {
    core.recipe = Recipe().data..['strength'] = 58;
    await mount(tester, raw, thumb: true);
    await wait(tester);
    expect(image(tester).fit, BoxFit.cover);
    await mount(tester, raw);
    expect(find.byType(Image), findsNothing);
    await wait(tester);
    expect(image(tester).fit, BoxFit.contain);
    expect(image(tester).image, isA<MemoryImage>());
    final renders = core.calls
        .where((c) => c.$1 == 'media.reviewPreview')
        .map((c) => c.$2);
    expect(renders.map((r) => r['maxEdge']), [320, 1280]);
    for (final render in renders) {
      expect(render['recipe'], core.recipe);
      expect(render['path'], raw.path);
      expect(render['snapshot'], true);
      expect(render['expectedSourceSha'], 'b' * 64);
      expect(render['owner'], 'alice');
    }
    expect(core.previews.any((file) => file.existsSync()), false);
    await mount(tester, raw);
    expect(core.calls.map((c) => c.$1), [
      'draft.load',
      'media.reviewPreview',
      'draft.load',
      'media.reviewPreview',
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Plain JPEG and RAW use local originals without crossing frames',
    (tester) async {
      await mount(tester, jpeg);
      await wait(tester);
      expect(source(tester), jpeg.path);
      expect(image(tester).fit, BoxFit.contain);
      await mount(tester, raw);
      expect(find.byType(Image), findsNothing);
      await wait(tester);
      expect(image(tester).image, isA<MemoryImage>());
      expect(core.calls.last.$2['maxEdge'], 1280);
      await mount(tester, raw, thumb: true);
      await wait(tester);
      expect(p.basename(source(tester)), 'raw.png');
      expect(core.calls.last.$1, 'media.rawThumbnail');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Unsupported unedited RAW falls back to a catalog preview', (
    tester,
  ) async {
    core.unsupported = true;
    await mount(tester, raw);
    await wait(tester);
    expect(p.basename(source(tester)), 'raw.png');
    expect(core.calls.map((c) => c.$1), [
      'draft.load',
      'media.reviewPreview',
      'media.rawThumbnail',
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'A late edit cannot reveal a previous owner or leak its temporary file',
    (tester) async {
      core.recipe = Recipe().data;
      core.blocked = Completer<void>();
      await mount(tester, jpeg);
      await wait(tester, () => core.previews.isNotEmpty);
      app.session = {
        'user': {'id': 'bob'},
      };
      app.notifyListeners();
      core.blocked!.complete();
      await wait(tester, () => !core.previews.single.existsSync());
      expect(core.cancelled, isNotEmpty);
      expect(find.byType(Image), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Completed capture JPEG is scoped to its project and refreshes locally',
    (tester) async {
      await mount(tester, jpeg, project: 'studio');
      await wait(tester);
      expect(source(tester), jpeg.path);
      await tester.runAsync(
        () => CreativeStore(app).update((data) {
          data['captureJobs'] = {
            'studio|${jpeg.path}': {
              'phase': 'complete',
              'projectId': 'studio',
              'photo': {'path': jpeg.path},
              'output': output.path,
            },
          };
        }),
      );
      await wait(tester, () => source(tester) == output.path);
      await mount(tester, jpeg, project: 'outdoor');
      expect(find.byType(Image), findsNothing);
      await wait(tester);
      expect(source(tester), jpeg.path);
      expect(core.calls.map((c) => c.$1), ['draft.load']);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
