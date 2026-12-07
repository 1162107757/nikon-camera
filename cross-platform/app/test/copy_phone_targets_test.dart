import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/copy_adjustments.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';

class PhoneCopyCore extends HueviaCore {
  final calls = <(String, Json)>[];
  final cancelled = <String>[];
  String access = 'full';
  bool canAsk = true, failPage = false;
  Completer<Json>? importing, page;
  late String imported;
  @override
  Future<Json> galleryPermission() async {
    access = 'limited';
    return {'access': access, 'canAsk': true};
  }

  @override
  Future<void> cancel(String jobId) async {
    cancelled.add(jobId);
  }

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add((operation, Json.from(payload)));
    switch (operation) {
      case 'draft.load':
        return {'recipe': null};
      case 'gallery.access':
        return {'access': access, 'canAsk': canAsk};
      case 'gallery.page':
        if (page != null) return page!.future;
        if (failPage) throw const AppFailure('读取失败');
        final next = payload['offset'] == 1;
        return {
          'items': [
            {
              'id': next ? 'asset-2' : 'asset-1',
              'name': next ? '手机二.jpg' : '手机一.jpg',
              'bytes': 20,
              'modified': 10,
            },
            if (!next) {'id': 'raw', 'name': '原片.nef', 'raw': true},
          ],
          'nextOffset': next ? 2 : 1,
          'hasMore': !next,
          'albums': [
            {'id': '', 'name': '全部相册'},
          ],
        };
      case 'gallery.thumbnail':
        return {'path': imported};
      case 'gallery.import':
        return importing?.future ?? {'path': imported, 'name': '手机一.jpg'};
      case 'media.info':
        return {'width': 512, 'height': 384};
      case 'photo.copy':
        return {
          'changed': (payload['paths'] as List).length,
          'skipped': 0,
          'receipt': 'phone-copy',
        };
      default:
        throw AppFailure(operation);
    }
  }
}

void main() {
  late Directory directory;
  late PhoneCopyCore core;
  late AppState state;
  late Photo source, target;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('huevia-copy-phone-');
    final originals = Directory('${directory.path}/originals')..createSync();
    core = PhoneCopyCore()..root = directory.path;
    core.imported = '${originals.path}/phone.jpg';
    for (final name in ['source.jpg', 'target.jpg', 'phone.jpg']) {
      File('${originals.path}/$name').writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1ioAAAAASUVORK5CYII=',
        ),
      );
    }
    source = Photo('${originals.path}/source.jpg', '来源.jpg', {});
    target = Photo('${originals.path}/target.jpg', '应用.jpg', {});
    state = AppState(core)..photos = [source, target];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cc.huevia/events'),
          (_) async => null,
        );
  });
  tearDown(() {
    state.dispose();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (Platform.isWindows) {
      // The Windows image decoder can retain handles beyond widget disposal.
      // The launcher removes only these fixture directories after tester exits.
      debugPrint('FIXTURE_CLEANUP_AFTER_PROCESS ${jsonEncode(directory.path)}');
    } else {
      directory.deleteSync(recursive: true);
    }
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              child: const Text('打开'),
              onPressed: () => Navigator.push<Json>(
                context,
                MaterialPageRoute(
                  builder: (_) => CopyAdjustmentsPage(
                    state: state,
                    source: source,
                    owner: '',
                    recipe: Recipe().data
                      ..['presetId'] = 'pinned'
                      ..['strength'] = 65,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    debugPrint('PHONE_QA tap $text');
    await tester.ensureVisible(find.text(text));
    await tester.pumpAndSettle();
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> finishIo(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        if (core.calls.any((call) => call.$1 == 'photo.copy')) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Phone thumbnails page automatically and retain choices across sources; only selected images import with preset',
    (tester) async {
      await open(tester);
      await tap(tester, '应用.jpg');
      await tap(tester, '手机相册');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('原片.nef'), findsNothing);
      await tap(tester, '手机一.jpg');
      await tap(tester, '应用相册');
      expect(find.text('应用到 2 张照片'), findsOneWidget);
      await tap(tester, '手机相册');
      expect(find.text('应用到 2 张照片'), findsOneWidget);
      expect(core.calls.any((call) => call.$1 == 'gallery.import'), isFalse);
      debugPrint('PHONE_QA applying');
      await tester.tap(find.text('应用到 2 张照片'));
      debugPrint('PHONE_QA finishing IO');
      await finishIo(tester);
      debugPrint('PHONE_QA copied');
      final imported = core.calls
          .where((call) => call.$1 == 'gallery.import')
          .toList();
      expect(imported, hasLength(1));
      expect(imported.single.$2, {'id': 'asset-1', 'batchSelection': true});
      final copy = core.calls.singleWhere((call) => call.$1 == 'photo.copy').$2;
      expect(copy['paths'], [target.path, core.imported]);
      expect(copy['preset'], true);
      expect((copy['recipe'] as Map)['strength'], 65);
      expect(
        state.photos.any(
          (photo) => state.phonePhotoMatches(photo, {
            'id': 'asset-1',
            'name': '手机一.jpg',
            'bytes': 20,
            'modified': 10,
          }),
        ),
        isTrue,
      );
      expect(
        File(core.imported).readAsBytesSync(),
        File(source.path).readAsBytesSync(),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Existing linked phone original is reused and deduplicated with app selection',
    (tester) async {
      final row = {
        'id': 'asset-1',
        'name': '手机一.jpg',
        'bytes': 20,
        'modified': 10,
      };
      state.photos = [
        source,
        Photo(target.path, target.name, {
          'gallerySources': [row],
        }),
      ];
      await open(tester);
      await tap(tester, '应用.jpg');
      await tap(tester, '手机相册');
      await tap(tester, '手机一.jpg');
      await tester.tap(find.text('应用到 2 张照片'));
      await finishIo(tester);
      expect(core.calls.where((call) => call.$1 == 'gallery.import'), isEmpty);
      expect(
        core.calls.singleWhere((call) => call.$1 == 'photo.copy').$2['paths'],
        [target.path],
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final canAsk in [true, false]) {
    testWidgets('Phone permission denied explains recovery (canAsk=$canAsk)', (
      tester,
    ) async {
      core.access = 'none';
      core.canAsk = canAsk;
      await open(tester);
      await tap(tester, '手机相册');
      expect(core.calls.where((call) => call.$1 == 'gallery.page'), isEmpty);
      if (canAsk) {
        await tap(tester, '允许访问手机照片');
        expect(find.textContaining('当前仅显示已允许访问的照片'), findsOneWidget);
        expect(find.text('手机一.jpg'), findsOneWidget);
      } else {
        expect(find.textContaining('请在系统设置中允许 Huevia'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Gallery read error can retry without importing', (tester) async {
    core.failPage = true;
    await open(tester);
    await tap(tester, '手机相册');
    core.failPage = false;
    await tap(tester, '重试读取手机照片');
    expect(find.text('手机一.jpg'), findsOneWidget);
    expect(core.calls.where((call) => call.$1 == 'gallery.import'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final changeOwner in [false, true]) {
    testWidgets(
      'Stop during phone import prevents copy (account change=$changeOwner)',
      (tester) async {
        core.importing = Completer<Json>();
        await open(tester);
        await tap(tester, '手机相册');
        await tap(tester, '手机一.jpg');
        await tester.tap(find.text('应用到 1 张照片'));
        await tester.pump();
        if (changeOwner) {
          state.session = {
            'user': {'id': 'bob'},
          };
          state.notifyListeners();
          await tester.pump();
        } else {
          await tester.tap(find.text('取消复制'));
          await tester.pump();
        }
        core.importing!.complete({'path': core.imported, 'name': '手机一.jpg'});
        await tester.pumpAndSettle();
        expect(core.cancelled, isNotEmpty);
        expect(core.calls.where((call) => call.$1 == 'photo.copy'), isEmpty);
        expect(state.photos, hasLength(2));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
