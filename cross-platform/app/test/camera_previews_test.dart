import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_previews.dart';
import 'package:huevia/domain.dart';
import 'package:path/path.dart' as p;

class PreviewCore extends HueviaCore {
  PreviewCore() {
    root = p.join(p.current, 'camera-fixture');
  }
  final calls = <Json>[];
  final replies = <Completer<Json>>[];
  int cancellations = 0;
  @override
  Future<void> cancel(String id) async {
    cancellations++;
  }

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) {
    expect(operation, 'camera.thumbnail');
    calls.add(payload);
    final reply = Completer<Json>();
    replies.add(reply);
    return reply.future;
  }

  Json response(int i) => {
    'session': calls[i]['session'],
    'handle': calls[i]['handle'],
    'path': p.join(root, 'camera-previews', '${calls[i]['handle']}.jpg'),
  };
}

const previewPhoto = <String, dynamic>{
  'handle': 1,
  'name': 'DSC_6522.NEF',
  'bytes': 27000000,
};

void main() {
  test(
    'Catalog grid and detail previews use independent cache entries',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'huevia-grid-cache-',
      );
      final cache = Directory(p.join(directory.path, 'camera-previews'))
        ..createSync();
      final small = File(p.join(cache.path, 'small.jpg'))
        ..writeAsBytesSync([1]);
      final large = File(p.join(cache.path, 'large.jpg'))
        ..writeAsBytesSync([2]);
      final core = PreviewCore()..root = directory.path;
      final previews = CameraPreviews(core)..setSession('hotspot');
      addTearDown(() {
        previews.dispose();
        directory.deleteSync(recursive: true);
      });
      final photo = {...previewPhoto, 'catalogOnly': true};

      final tile = previews.watch(photo);
      final viewer = previews.load(photo, priority: true, detail: true);
      expect(core.calls.single['gridPreview'], isTrue);
      core.replies[0].complete({...core.response(0), 'path': small.path});
      expect((await tile.future).path, small.path);
      expect(core.calls[1].containsKey('gridPreview'), isFalse);
      core.replies[1].complete({...core.response(1), 'path': large.path});
      expect((await viewer).path, large.path);
      tile.dispose();

      final missing = previews.load({...photo, 'handle': 2});
      core.replies[2].complete({
        ...core.response(2),
        'catalogPreviewUnavailable': true,
        'catalogPreviewTransportLost': true,
      });
      expect((await missing).unavailable, isTrue);
      expect(previews.catalogUnavailable, isTrue);

      final revisited = previews.watch(photo);
      expect((await revisited.future).path, small.path);
      expect((await previews.load(photo, detail: true)).path, large.path);
      expect(core.calls, hasLength(3));
      revisited.dispose();
    },
  );

  test(
    'A preview whose native cache file was evicted is loaded again',
    () async {
      final directory = Directory.systemTemp.createTempSync('huevia-preview-');
      final cache = Directory(p.join(directory.path, 'camera-previews'))
        ..createSync();
      final file = File(p.join(cache.path, '1.jpg'))..writeAsBytesSync([1]);
      final core = PreviewCore()..root = directory.path;
      final previews = CameraPreviews(core)..setSession('session');
      addTearDown(() {
        previews.dispose();
        if (file.existsSync()) file.deleteSync();
        cache.deleteSync();
        directory.deleteSync();
      });

      final first = previews.load(previewPhoto);
      core.replies.first.complete(core.response(0));
      expect((await first).path, file.path);
      expect(previews.load(previewPhoto), same(first));
      file.deleteSync();

      final reopened = previews.watch(previewPhoto);
      final viewer = previews.load(previewPhoto, priority: true);
      expect(reopened.future, isNot(same(first)));
      expect(viewer, same(reopened.future));
      expect(core.calls, hasLength(2));
      file.writeAsBytesSync([2]);
      core.replies[1].complete(core.response(1));
      expect((await viewer).path, file.path);
      reopened.dispose();
      expect(core.cancellations, 0);
    },
  );

  test(
    'An unsupported session skips other catalog reads until reconnection',
    () async {
      final core = PreviewCore();
      final previews = CameraPreviews(core)..setSession('hotspot');
      final photo = {...previewPhoto, 'catalogOnly': true};
      final active = previews.load(photo);
      final queued = previews.load({...photo, 'handle': 2});
      core.replies.first.complete({
        'session': 'hotspot',
        'handle': 1,
        'catalogPreviewUnavailable': true,
        'catalogPreviewSessionUnavailable': true,
      });
      expect((await active).unavailable, isTrue);
      expect((await queued).unavailable, isTrue);
      previews.reset('hotspot');
      expect((await previews.load(photo, refresh: true)).unavailable, isTrue);
      expect(core.calls, hasLength(1));

      previews.setSession('camera-hotspot');
      final next = previews.load(photo);
      core.replies[1].complete(core.response(1));
      expect((await next).path, isNotNull);
      previews.dispose();
    },
  );
  for (final failedHandle in [1, 3]) {
    test(
      'A missing catalog preview at $failedHandle affects only that photo',
      () async {
        final core = PreviewCore();
        var recoveries = 0;
        final previews = CameraPreviews(
          core,
          onTransportLost: () => recoveries++,
        )..setSession('hotspot');
        final photos = [
          for (var handle = 1; handle <= 5; handle++)
            {...previewPhoto, 'handle': handle, 'catalogOnly': true},
        ];
        final reads = photos.map((photo) => previews.load(photo)).toList();
        for (var index = 0; index < photos.length; index++) {
          expect(core.calls, hasLength(index + 1));
          expect(core.calls[index]['handle'], index + 1);
          if (index + 1 == failedHandle) {
            core.replies[index].complete({
              'session': 'hotspot',
              'handle': failedHandle,
              'catalogPreviewUnavailable': true,
            });
            expect((await reads[index]).unavailable, isTrue);
          } else {
            core.replies[index].complete(core.response(index));
            expect((await reads[index]).path, isNotNull);
          }
        }
        expect(previews.catalogUnavailable, isFalse);
        expect(recoveries, 0);
        final photo = photos[failedHandle - 1];
        expect(
          identical(reads[failedHandle - 1], previews.load(photo)),
          isTrue,
        );
        final retry = previews.load(photo, refresh: true);
        expect(core.calls.last['handle'], failedHandle);
        expect(core.calls.last['refresh'], isTrue);
        core.replies.last.complete(core.response(5));
        expect((await retry).path, isNotNull);
        previews.dispose();
      },
    );
  }
  test(
    'A stale catalog reply after refresh cannot suppress the new list',
    () async {
      final core = PreviewCore();
      final previews = CameraPreviews(core)..setSession('hotspot');
      final photo = {...previewPhoto, 'catalogOnly': true};
      final previous = previews.load(photo);
      previews.reset('hotspot');
      final current = previews.load(photo);
      core.replies.first.complete({
        'session': 'hotspot',
        'handle': photo['handle'],
        'catalogPreviewUnavailable': true,
        'catalogPreviewSessionUnavailable': true,
      });
      expect((await previous).unavailable, isFalse);
      expect(previews.catalogUnavailable, isFalse);
      core.replies.last.complete(core.response(1));
      expect((await current).path, isNotNull);
      previews.dispose();
    },
  );
  test('Visible thumbnails share one serialized camera read and one future per object', () async {
    final core = PreviewCore();
    final loader = CameraPreviews(core)..setSession('session');
    final first = loader.load(previewPhoto);
    expect(identical(first, loader.load(previewPhoto)), isTrue);
    final second = loader.load({...previewPhoto, 'handle': 2});
    expect(core.calls, hasLength(1));
    core.replies[0].complete(core.response(0));
    expect((await first).path, isNotNull);
    expect(core.calls, hasLength(2));
    core.replies[1].complete(core.response(1));
    expect((await second).path, isNotNull);
    expect(core.cancellations, 0);
    loader.dispose();
  });
  test(
    'A changed session retires queued reads and discards an old active reply',
    () async {
      final core = PreviewCore();
      final previews = CameraPreviews(core)..setSession('old');
      final active = previews.load(previewPhoto);
      final queued = previews.load({...previewPhoto, 'handle': 2});
      previews.setSession('new');
      expect((await queued).path, isNull);
      final next = previews.load(previewPhoto);
      core.replies[0].complete(core.response(0));
      expect((await active).path, isNull);
      expect(core.calls.last['session'], 'new');
      core.replies[1].complete(core.response(1));
      expect((await next).path, isNotNull);
      expect(core.cancellations, 0);
      previews.dispose();
    },
  );
  test('Wrong-session and external preview paths are rejected and explicit retry refreshes', () async {
    final core = PreviewCore();
    final previews = CameraPreviews(core)..setSession('session');
    final first = previews.load(previewPhoto);
    core.replies[0].complete({...core.response(0), 'session': 'old'});
    expect((await first).error, isNotNull);
    final outside = previews.load(previewPhoto, refresh: true);
    expect(core.calls.last['refresh'], isTrue);
    core.replies[1].complete({
      ...core.response(1),
      'path': p.join(core.root, 'originals', 'source.nef'),
    });
    expect((await outside).path, isNull);
    final retry = previews.load(previewPhoto, refresh: true);
    core.replies[2].complete(core.response(2));
    expect((await retry).path, isNotNull);
    previews.dispose();
  });
  test('Disposing a thumbnail list drains its active read without disconnecting the camera', () async {
    final core = PreviewCore();
    final previews = CameraPreviews(core)..setSession('session');
    final first = previews.load(previewPhoto);
    final queued = previews.load({...previewPhoto, 'handle': 2});
    previews.dispose();
    expect((await queued).path, isNull);
    core.replies[0].complete(core.response(0));
    expect((await first).path, isNull);
    expect(core.calls, hasLength(1));
    expect(core.cancellations, 0);
  });
  test('A failed preview is retained until explicit retry instead of flooding the camera', () async {
    final core = PreviewCore();
    final previews = CameraPreviews(core)..setSession('session');
    final first = previews.load(previewPhoto);
    core.replies[0].completeError(const AppFailure('相机缩略图读取失败'));
    expect((await first).error, contains('读取失败'));
    expect(identical(first, previews.load(previewPhoto)), isTrue);
    expect(core.calls, hasLength(1));
    previews.dispose();
  });
}
