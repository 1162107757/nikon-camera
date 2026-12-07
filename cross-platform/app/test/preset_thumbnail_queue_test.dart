import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor_presets.dart';
import 'package:huevia/preset_thumbnail_queue.dart';

Preset preset(String id) => Preset({'id': id, 'name': id});

void main() {
  test(
    'Rapid base changes retire the backlog and render only the latest sample',
    () async {
      final renders = <Json>[], removed = <String>[], cancelled = <String>[];
      final gate = Completer<String>();
      final queue = PresetThumbnailQueue(
        valid: () => true,
        debounce: const Duration(milliseconds: 20),
        render: (_, recipe, job, current) async {
          renders.add(recipe);
          if (renders.length == 1) return gate.future;
          return '/latest.jpg';
        },
        cancel: (job) async {
          cancelled.add(job);
        },
        remove: (path) async {
          removed.add(path);
        },
      );
      final first = queue.acquire(preset('a'), {
        'values': [0],
      });
      final rejected = expectLater(
        first.future,
        throwsA(isA<PresetThumbnailRetired>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      PresetThumbnailLease? latest;
      for (var i = 1; i <= 20; i++) {
        latest = queue.acquire(preset('a'), {
          'values': [i],
        });
      }
      gate.complete('/stale.jpg');
      expect(await latest!.future, '/latest.jpg');
      await rejected;
      expect(renders, hasLength(2));
      expect(renders.last['values'], [20]);
      expect(removed, contains('/stale.jpg'));
      expect(cancelled, isNotEmpty);
      queue.dispose();
    },
  );

  test('Releasing an offscreen request prevents native work', () async {
    var renders = 0;
    final queue = PresetThumbnailQueue(
      valid: () => true,
      render: (_, _, _, _) async {
        renders++;
        return '/unused';
      },
      cancel: (_) async {},
      remove: (_) async {},
    );
    final ticket = queue.acquire(preset('a'), {});
    final rejected = expectLater(
      ticket.future,
      throwsA(isA<PresetThumbnailRetired>()),
    );
    ticket.release();
    await rejected;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(renders, 0);
    queue.dispose();
  });

  test(
    'Shared visible consumers pin files; LRU evicts only dormant entries',
    () async {
      final removed = <String>[];
      var renders = 0;
      final queue = PresetThumbnailQueue(
        valid: () => true,
        limit: 1,
        render: (p, _, _, _) async {
          renders++;
          return '/${p!.id}.jpg';
        },
        cancel: (_) async {},
        remove: (p) async {
          removed.add(p);
        },
      );
      final a = queue.acquire(preset('a'), {}),
          duplicate = queue.acquire(preset('a'), {});
      expect(await a.future, '/a.jpg');
      expect(await duplicate.future, '/a.jpg');
      final b = queue.acquire(preset('b'), {});
      await b.future;
      expect(renders, 2);
      expect(removed, isEmpty);
      a.release();
      expect(removed, isEmpty);
      duplicate.release();
      expect(removed, ['/a.jpg']);
      final hit = queue.acquire(preset('b'), {});
      await hit.future;
      expect(renders, 2);
      hit.release();
      b.release();
      queue.dispose();
    },
  );

  test(
    'Selected preset metadata and strength do not regenerate the list',
    () async {
      var renders = 0;
      final queue = PresetThumbnailQueue(
        valid: () => true,
        render: (_, recipe, _, _) async {
          renders++;
          expect(recipe['strength'], 100);
          return '/a.jpg';
        },
        cancel: (_) async {},
        remove: (_) async {},
      );
      final a = queue.acquire(preset('a'), {
        'presetId': 'old',
        'presetName': 'old',
        'presetCameraName': 'X',
        'strength': 20,
        'values': [1],
      });
      await a.future;
      a.release();
      final b = queue.acquire(preset('a'), {
        'presetId': 'other',
        'presetName': 'other',
        'presetCameraName': 'Y',
        'strength': 80,
        'values': [1],
      });
      await b.future;
      expect(renders, 1);
      b.release();
      queue.dispose();
    },
  );

  test('A failed thumbnail is retryable without poisoning the queue', () async {
    var renders = 0;
    final queue = PresetThumbnailQueue(
      valid: () => true,
      render: (_, _, _, _) async {
        if (renders++ == 0) throw const AppFailure('失败');
        return '/ok.jpg';
      },
      cancel: (_) async {},
      remove: (_) async {},
    );
    final first = queue.acquire(preset('a'), {});
    await expectLater(first.future, throwsA(isA<AppFailure>()));
    first.release();
    final next = queue.acquire(preset('a'), {});
    expect(await next.future, '/ok.jpg');
    next.release();
    queue.dispose();
  });

  test('Dispose cancels active work and removes a late native file', () async {
    final gate = Completer<String>(), removed = <String>[];
    final queue = PresetThumbnailQueue(
      valid: () => true,
      render: (_, _, _, _) => gate.future,
      cancel: (_) async {},
      remove: (p) async {
        removed.add(p);
      },
    );
    final ticket = queue.acquire(preset('a'), {});
    final rejected = expectLater(
      ticket.future,
      throwsA(isA<PresetThumbnailRetired>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    queue.dispose();
    await rejected;
    gate.complete('/late.jpg');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(removed, ['/late.jpg']);
  });

  testWidgets('Only viewport cards render despite a large scroll cache', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'huevia-filter-visible-',
    );
    final core = _VisibleCore(directory.path);
    final state = AppState(core),
        photo = const Photo('/private/originals/source.jpg', '照片', {});
    final model = EditorPresets(state, photo), scroll = ScrollController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 200,
              height: 80,
              child: ListView.builder(
                controller: scroll,
                scrollDirection: Axis.horizontal,
                scrollCacheExtent: const ScrollCacheExtent.pixels(1000),
                itemCount: 60,
                itemBuilder: (_, i) => SizedBox(
                  width: 80,
                  child: EditorPresetThumbnail(
                    catalog: model,
                    preset: preset('p$i'),
                    recipe: Recipe().data,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(core.renders.length, inInclusiveRange(1, 4));
    expect(core.renders.every((id) => int.parse(id.substring(1)) < 4), true);
    scroll.jumpTo(1600);
    await tester.pumpAndSettle();
    expect(core.renders.length, lessThanOrEqualTo(9));
    expect(core.renders.any((id) => int.parse(id.substring(1)) >= 20), true);
    await tester.pumpWidget(const SizedBox());
    model.dispose();
    state.dispose();
    scroll.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    expect(tester.takeException(), isNull);
    if (Platform.isWindows) {
      debugPrint('FIXTURE_CLEANUP_AFTER_PROCESS ${jsonEncode(directory.path)}');
    } else {
      directory.deleteSync(recursive: true);
    }
  });
}

class _VisibleCore extends HueviaCore {
  _VisibleCore(String location) {
    root = location;
  }
  final renders = <String>[];
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'media.reviewPreview') {
      final id = object(payload['recipe'])['presetId'] as String;
      renders.add(id);
      final file = File('$root/previews/$id.jpg');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1ioAAAAASUVORK5CYII=',
        ),
      );
      return {'path': file.path};
    }
    throw AppFailure(op);
  }
}
