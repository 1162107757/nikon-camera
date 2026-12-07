import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor_presets.dart';
import 'package:integration_test/integration_test.dart';

import 'copy_adjustments_native_test.dart' show pixelHash;
import 'preset_preview_fixtures.dart';
import '../test/preset_thumbnail_queue_test.dart' as queue;

class TimedFilterCore extends HueviaCore {
  final thumbnails = <Json>[];
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'media.reviewPreview' && payload['maxEdge'] == 160) {
      thumbnails.add(object(jsonDecode(jsonEncode(payload))));
    }
    return super.call(op, payload, jobId);
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Native 24MP filter thumbnails reuse clean sampled pixels and coalesce live edits',
    (tester) async {
      final core = TimedFilterCore();
      await core.initialize();
      final fixture = File('${core.root}/originals/filter-benchmark.jpg');
      expect(
        fixture.existsSync(),
        true,
        reason: 'Seed only the owned QA emulator before launch',
      );
      final area = await Directory(
        '${core.root}/originals/filter-performance-${DateTime.now().microsecondsSinceEpoch}',
      ).create();
      final source = await fixture.copy('${area.path}/source.jpg');
      final added = <String>[], presets = <Preset>[], disposable = <File>[];
      final scroll = ScrollController(),
          base = ValueNotifier<Json>(Recipe().data);
      AppState? state;
      EditorPresets? model;
      try {
        final info = await core.call('media.info', {'path': source.path});
        expect(info['width'], 6000);
        expect(info['height'], 4000);
        final original = sha256.convert(await source.readAsBytes()).toString();
        for (final f in presetPreviewFixtures.take(8)) {
          final file = File('${area.path}/${f['sha256']}.NP3');
          await file.writeAsBytes(base64Decode(f['data'] as String));
          final result = await core.call('library.import', {
            'owner': '',
            'path': file.path,
            'name': '${f['name']}.NP3',
          });
          final record = Preset(object(result['record']));
          presets.add(record);
          if (result['added'] == true) added.add(record.id);
        }
        final identity = await core.call('draft.load', {
          'owner': '',
          'path': source.path,
        });
        final durations = <int>[];
        Future<Json> render(Preset preset, int edge) async {
          final clock = Stopwatch()..start();
          final result = await core.call('media.reviewPreview', {
            'owner': '',
            'path': source.path,
            'recipe': {
              ...Recipe().data,
              'presetId': preset.id,
              'strength': 100,
            },
            'maxEdge': edge,
            'snapshot': true,
            'expectedSourceSha': identity['sourceSha'],
          });
          if (edge == 160) durations.add(clock.elapsedMilliseconds);
          disposable.add(File(result['path'] as String));
          return result;
        }

        final mainBefore = await render(presets.first, 1280);
        final first = await render(presets.first, 160);
        final firstPixels = await pixelHash(
          await File(first['path'] as String).readAsBytes(),
        );
        await render(presets[1], 160);
        final repeat = await render(presets.first, 160);
        expect(
          await pixelHash(await File(repeat['path'] as String).readAsBytes()),
          firstPixels,
          reason: 'Changing presets must never mutate the shared neutral base',
        );
        for (final preset in presets) {
          await render(preset, 160);
        }
        final mainAfter = await render(presets.first, 1280);
        expect(
          (mainAfter['width'] as int) > 256 ||
              (mainAfter['height'] as int) > 256,
          true,
        );
        expect(
          await pixelHash(
            await File(mainBefore['path'] as String).readAsBytes(),
          ),
          await pixelHash(
            await File(mainAfter['path'] as String).readAsBytes(),
          ),
        );
        state = AppState(core)
          ..photos = [Photo(source.path, '2400 万像素测试照片.jpg', info)]
          ..presets = presets;
        model = EditorPresets(state, state.photos.first);
        await binding.convertFlutterSurfaceToImage();
        final start = core.thumbnails.length;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(title: const Text('预设效果列表性能校验')),
              body: Column(
                children: [
                  Expanded(
                    child: Image.file(
                      File(mainBefore['path'] as String),
                      fit: BoxFit.contain,
                    ),
                  ),
                  const Text('小尺寸效果预览 · 主图保持原渲染规格'),
                  SizedBox(
                    width: 260,
                    height: 100,
                    child: ValueListenableBuilder<Json>(
                      valueListenable: base,
                      builder: (_, recipe, _) => ListView.builder(
                        controller: scroll,
                        scrollDirection: Axis.horizontal,
                        scrollCacheExtent: const ScrollCacheExtent.pixels(1000),
                        itemCount: 80,
                        itemBuilder: (_, i) => SizedBox(
                          width: 80,
                          child: EditorPresetThumbnail(
                            catalog: model!,
                            preset: presets[i % presets.length],
                            recipe: recipe,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 600)),
        );
        await tester.pumpAndSettle();
        final initial = core.thumbnails.length - start;
        expect(
          initial,
          inInclusiveRange(1, 4),
          reason: 'A large scroll cache must not render offscreen cards',
        );
        scroll.jumpTo(4000);
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 500)),
        );
        await tester.pumpAndSettle();
        final beforeBurst = core.thumbnails.length;
        for (var value = 1; value <= 20; value++) {
          base.value = {
            ...Recipe().data,
            'values': [0, value, ...List.filled(15, 0)],
          };
          await tester.pump(const Duration(milliseconds: 8));
        }
        final end = DateTime.now().add(const Duration(seconds: 12));
        while (!core.thumbnails
                .skip(beforeBurst)
                .any((p) => (object(p['recipe'])['values'] as List)[1] == 20) &&
            DateTime.now().isBefore(end)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 80)),
          );
          await tester.pump();
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 600)),
        );
        await tester.pumpAndSettle();
        final burst = core.thumbnails.length - beforeBurst;
        expect(
          burst,
          inInclusiveRange(1, 8),
          reason: '20 slider samples must collapse into the current visible previews',
        );
        expect(
          core.thumbnails
              .skip(beforeBurst)
              .any((p) => (object(p['recipe'])['values'] as List)[1] == 20),
          true,
        );
        await binding.takeScreenshot('filter-thumbnail-fast-strip');
        expect(sha256.convert(await source.readAsBytes()).toString(), original);
        final after = await core.call('draft.load', {
          'owner': '',
          'path': source.path,
        });
        expect(after['recipe'], isNull);
        final warm = durations.skip(1).toList()..sort();
        final measurements = {
          'sourceSha256': original,
          'sourcePixels': 24000000,
          'thumbnailEdge': 160,
          'coldMs': durations.first,
          'warmMedianMs': warm[warm.length ~/ 2],
          'nativeSampleMs': durations,
          'initialVisibleRenders': initial,
          'sliderUpdates': 20,
          'rendersAfterSliderBurst': burst,
          'pixelEquality': true,
          'mainPreviewUnchanged': true,
          'draftUnchanged': true,
        };
        (binding.reportData ??= {}).addAll(measurements);
        debugPrint(
          'PASS native filter performance ${jsonEncode(measurements)}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        model?.dispose();
        state?.dispose();
        scroll.dispose();
        base.dispose();
        for (final file in disposable) {
          if (await file.exists()) await file.delete();
        }
        for (final id in added) {
          await core.call('library.remove', {'owner': '', 'id': id});
        }
        await area.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
  group('Thumbnail scheduling', queue.main);
}
