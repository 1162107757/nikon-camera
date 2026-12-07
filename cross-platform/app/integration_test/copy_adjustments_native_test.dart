import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/copy_adjustments.dart';
import 'package:huevia/adjusted_photo_thumbnail.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/photo_grid.dart';
import 'package:huevia/theme.dart';
import 'package:integration_test/integration_test.dart';

import 'preset_preview_fixtures.dart';

Future<String> pixelHash(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return '${image.width}x${image.height}:${sha256.convert(data!.buffer.asUint8List())}';
  } finally {
    image.dispose();
    codec.dispose();
  }
}

Uint8List? memoryBytes(WidgetTester tester, Finder parent) {
  for (final image in tester.widgetList<Image>(
    find.descendant(of: parent, matching: find.byType(Image)),
  )) {
    var provider = image.image;
    if (provider is ResizeImage) provider = provider.imageProvider;
    if (provider is MemoryImage) return provider.bytes;
  }
  return null;
}

Future<void> waitAdjusted(WidgetTester tester, Finder parent) async {
  final end = DateTime.now().add(const Duration(seconds: 25));
  while (memoryBytes(tester, parent) == null && DateTime.now().isBefore(end)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 70)),
    );
    await tester.pump();
  }
  expect(memoryBytes(tester, parent), isNotNull);
}

Future<String> expectedPixels(
  HueviaCore core,
  String source,
  Json recipe,
  int edge,
) async {
  final identity = await core.call('draft.load', {'owner': '', 'path': source});
  final result = await core.call('media.reviewPreview', {
    'owner': '',
    'path': source,
    'recipe': recipe,
    'maxEdge': edge,
    'snapshot': true,
    'expectedSourceSha': identity['sourceSha'],
  });
  final file = File(result['path'] as String);
  try {
    return await pixelHash(await file.readAsBytes());
  } finally {
    await file.delete();
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Native photo thumbnails copy the frozen preset and support undo', (
    tester,
  ) async {
    final core = HueviaCore();
    await core.initialize();
    final directory = await Directory(
      '${core.root}/originals/copy-ui-${DateTime.now().microsecondsSinceEpoch}',
    ).create(recursive: true);
    final added = <String>[];
    final presets = <Preset>[];
    final photos = <Photo>[];
    final imageHashes = <String>{};
    AppState? state;
    final large = ValueNotifier(false);
    try {
      for (final fixture in presetPreviewFixtures) {
        final file = File('${directory.path}/${fixture['sha256']}.NP3');
        await file.writeAsBytes(base64Decode(fixture['data'] as String));
        final imported = await core.call('library.import', {
          'owner': '',
          'path': file.path,
          'name': '${fixture['name']}.NP3',
        });
        final preset = Preset(object(imported['record']));
        if (imported['added'] == true) added.add(preset.id);
        presets.add(preset);
        final original = await core.call('media.showcase', {
          'owner': '',
          'id': preset.id,
          'category': fixture['category'],
          'original': true,
          'edge': 480,
        });
        final bytes = await File(original['path'] as String).readAsBytes();
        if (!imageHashes.add(sha256.convert(bytes).toString())) continue;
        final image = await ui.instantiateImageCodec(bytes);
        final frame = await image.getNextFrame();
        final path = '${directory.path}/photo-${photos.length}.jpg';
        await File(path).writeAsBytes(bytes);
        photos.add(
          Photo(path, photos.isEmpty ? '来源照片.jpg' : '照片 ${photos.length}.jpg', {
            'width': frame.image.width,
            'height': frame.image.height,
          }),
        );
        frame.image.dispose();
        image.dispose();
        if (photos.length == 4 && presets.length >= 2) break;
      }
      expect(photos, hasLength(4));
      final recipe = Recipe().data
        ..['presetId'] = presets.first.id
        ..['strength'] = 65
        ..['values'] = [0, 12, ...List.filled(15, 0)];
      await core.call('draft.save', {
        'owner': '',
        'path': photos.first.path,
        'recipe': {
          ...recipe,
          'strength': 15,
          'values': [0, -20, ...List.filled(15, 0)],
        },
      });
      for (final photo in photos.skip(1)) {
        await core.call('draft.save', {
          'owner': '',
          'path': photo.path,
          'recipe': {
            ...Recipe().data,
            'presetId': presets[1].id,
            'strength': 35,
            'values': [0, -8, ...List.filled(15, 0)],
            'geometry': {'turns': 1},
          },
        });
      }
      state = AppState(core)
        ..photos = photos
        ..presets = presets;
      Json? receipt;
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: large,
          builder: (context, value, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: hueviaTheme(value ? Brightness.dark : Brightness.light),
            themeAnimationDuration: Duration.zero,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(value ? 1.3 : 1)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      receipt = await Navigator.push<Json>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => CopyAdjustmentsPage(
                            state: state!,
                            source: photos.first,
                            recipe: recipe,
                            owner: '',
                          ),
                        ),
                      );
                    },
                    child: const Text('打开复制调色'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开复制调色'));
      await tester.pumpAndSettle();
      for (final photo in photos.skip(1)) {
        final target = find.byKey(ValueKey('copy-target-${photo.path}'));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      final sourcePreview = find.byWidgetPredicate(
        (widget) =>
            widget is AdjustedPhotoThumbnail &&
            widget.row['id'] == photos.first.path,
      );
      await waitAdjusted(tester, sourcePreview);
      expect(
        await pixelHash(memoryBytes(tester, sourcePreview)!),
        await expectedPixels(core, photos.first.path, recipe, 256),
      );
      final targetPreview = find.byKey(
        ValueKey('copy-target-${photos[1].path}'),
      );
      await waitAdjusted(tester, targetPreview);
      final targetRecipe = object(
        (await core.call('draft.load', {
          'owner': '',
          'path': photos[1].path,
        }))['recipe'],
      );
      expect(
        await pixelHash(memoryBytes(tester, targetPreview)!),
        await expectedPixels(core, photos[1].path, targetRecipe, 512),
      );
      debugPrint(
        'PASS native adjusted thumbnails: frozen current source and saved target match native editor pixels',
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('copy-adjustments-light');
      large.value = true;
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('copy-adjustments-dark-large');
      await tester.tap(find.text('应用到 3 张照片'));
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (receipt == null && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      expect(receipt?['changed'], 3);
      for (final photo in photos.skip(1)) {
        final draft = object(
          (await core.call('draft.load', {
            'owner': '',
            'path': photo.path,
          }))['recipe'],
        );
        expect(draft['presetId'], presets.first.id);
        expect(draft['strength'], 65);
        expect((draft['values'] as List)[1], 12);
        expect(object(draft['geometry'])['turns'], 1);
      }
      final undo = await core.call('photo.copyUndo', {
        'owner': '',
        'receipt': receipt!['receipt'],
      });
      expect(undo['restored'], 3);
      for (final photo in photos.skip(1)) {
        final draft = object(
          (await core.call('draft.load', {
            'owner': '',
            'path': photo.path,
          }))['recipe'],
        );
        expect(draft['presetId'], presets[1].id);
        expect(draft['strength'], 35);
        expect((draft['values'] as List)[1], -8);
      }
      debugPrint(
        'PASS native copy: 3 photo thumbnails; frozen preset/strength and colour; target geometry preserved; undo restored all 3',
      );
      final phoneOriginal = await File(photos.last.path).readAsBytes();
      final phoneOriginalPath = await core.importFile(
        XFile(photos.last.path),
        preset: false,
      );
      final publication = await core.call('gallery.publishOriginal', {
        'owner': '',
        'path': phoneOriginalPath,
        'expectedSourceSha': sha256.convert(phoneOriginal).toString(),
        'filename': 'Huevia-copy-phone-QA.jpg',
        'operationId': sha256
            .convert(utf8.encode(directory.path))
            .toString()
            .substring(0, 32),
      }, 'copy-phone-publication');
      expect(publication['published'], true);
      final browse = await core.call('gallery.page', {
        'offset': 0,
        'added': true,
        'oldest': false,
        'refresh': true,
        'category': 'image',
        'album': '',
        'query': '',
      });
      final phoneRows = (browse['items'] as List).map(object).toList();
      final phoneId =
          phoneRows.firstWhere(
                (row) =>
                    (row['name'] as String).startsWith('Huevia-copy-phone-QA'),
              )['id']
              as String;
      receipt = null;
      large.value = false;
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开复制调色'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('手机相册'));
      await tester.tap(find.text('手机相册'));
      final phoneTarget = find.byKey(ValueKey('copy-target-$phoneId'));
      final phoneDeadline = DateTime.now().add(const Duration(seconds: 25));
      while (phoneTarget.evaluate().isEmpty &&
          DateTime.now().isBefore(phoneDeadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      expect(phoneTarget, findsOneWidget);
      await tester.ensureVisible(phoneTarget);
      await tester.tap(phoneTarget);
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 600)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('copy-phone-targets-light');
      await tester.tap(find.text('应用到 1 张照片'));
      final copyDeadline = DateTime.now().add(const Duration(seconds: 30));
      while (receipt == null && DateTime.now().isBefore(copyDeadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      expect(receipt?['changed'], 1);
      final phonePhoto = state.photos.singleWhere(
        (photo) => (photo.info['gallerySources'] as List? ?? []).any(
          (row) => row['id'] == phoneId,
        ),
      );
      final phoneDraft = object(
        (await core.call('draft.load', {
          'owner': '',
          'path': phonePhoto.path,
        }))['recipe'],
      );
      expect(phoneDraft['presetId'], presets.first.id);
      expect(phoneDraft['strength'], 65);
      expect((phoneDraft['values'] as List)[1], 12);
      final navigator = Navigator.of(tester.element(find.text('打开复制调色')));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => Scaffold(
              appBar: AppBar(title: const Text('调整后的相册预览')),
              body: Row(
                children: [
                  Expanded(
                    child: AspectRatio(
                      aspectRatio: .75,
                      child: KeyedSubtree(
                        key: const ValueKey('adjusted-app-native'),
                        child: albumSelectionThumbnail(
                          core,
                          {...phonePhoto.info, 'id': phonePhoto.path},
                          phone: false,
                          state: state,
                          cacheWidth: 512,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: AspectRatio(
                      aspectRatio: .75,
                      child: KeyedSubtree(
                        key: const ValueKey('adjusted-phone-native'),
                        child: albumSelectionThumbnail(
                          core,
                          phoneRows.firstWhere((row) => row['id'] == phoneId),
                          phone: true,
                          state: state,
                          cacheWidth: 512,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final appPreview = find.byKey(const ValueKey('adjusted-app-native'));
      final phonePreview = find.byKey(const ValueKey('adjusted-phone-native'));
      await waitAdjusted(tester, appPreview);
      await waitAdjusted(tester, phonePreview);
      final expected = await expectedPixels(
        core,
        phonePhoto.path,
        phoneDraft,
        512,
      );
      expect(await pixelHash(memoryBytes(tester, appPreview)!), expected);
      expect(await pixelHash(memoryBytes(tester, phonePreview)!), expected);
      await binding.takeScreenshot('adjusted-album-previews');
      debugPrint(
        'PASS native adjusted album previews: app and linked phone pixels match copied preset and colour',
      );
      navigator.pop();
      await tester.pumpAndSettle();
      expect(
        sha256.convert(await File(photos.last.path).readAsBytes()).toString(),
        sha256.convert(phoneOriginal).toString(),
      );
      final phoneUndo = await core.call('photo.copyUndo', {
        'owner': '',
        'receipt': receipt!['receipt'],
      });
      expect(phoneUndo['restored'], 1);
      debugPrint(
        'PASS native phone copy: MediaStore thumbnail selection; selected original imported; preset 65% and exposure copied; source bytes preserved; undo restored',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      state?.dispose();
      large.dispose();
      for (final id in added) {
        await core.call('library.remove', {'owner': '', 'id': id});
      }
      await directory.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
