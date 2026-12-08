import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/pending_photo_review.dart';
import 'package:huevia/theme.dart';
import 'package:path/path.dart' as p;

class DeleteReviewCore extends HueviaCore {
  final calls = <(String, Json)>[];
  final receipts = <String, Json>{};
  String? failPath;
  File? phoneOriginal;
  bool denyPhoneDeletion = false;
  @override
  Future<void> cancel(String jobId) async {}
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    calls.add((op, Map.of(payload)));
    final file = payload['path'] is String
        ? File(payload['path'] as String)
        : null;
    if (op == 'gallery.access') return {'access': 'full'};
    if (op == 'gallery.import') {
      return {'path': '$root/originals/scene.png', 'name': 'phone.png'};
    }
    if (op == 'gallery.identity') {
      return {
        'sourceSha': sha256
            .convert(phoneOriginal!.readAsBytesSync())
            .toString(),
      };
    }
    if (op == 'gallery.delete') {
      if (denyPhoneDeletion) throw const AppFailure('模拟系统拒绝删除');
      final id = payload['operationId'] as String;
      if (receipts.containsKey(id)) return receipts[id]!;
      expect(
        p.isWithin(Directory.systemTemp.path, phoneOriginal!.path),
        isTrue,
      );
      await phoneOriginal!.delete();
      return receipts[id] = {'deleted': true};
    }
    if (op == 'draft.load') {
      return {
        'sourceSha': sha256.convert(file!.readAsBytesSync()).toString(),
        'recipe': Recipe().data,
      };
    }
    if (op == 'media.rawThumbnail') {
      return {'path': '$root/preview.png', 'width': 64, 'height': 64};
    }
    if (op == 'album.deleteOriginal') {
      if (!p.isWithin(p.join(root, 'originals'), file!.path)) {
        throw const AppFailure('Invalid test deletion scope');
      }
      if (file.path == failPath) throw const AppFailure('模拟照片正在使用');
      final id = payload['operationId'] as String;
      if (receipts.containsKey(id)) return receipts[id]!;
      expect(
        sha256.convert(file.readAsBytesSync()).toString(),
        payload['expectedSourceSha'],
      );
      await file.delete();
      return receipts[id] = {'deleted': true};
    }
    throw AppFailure('Unexpected $op');
  }
}

class DeleteFixture {
  DeleteFixture({bool raw = false}) {
    root = Directory.systemTemp.createTempSync('huevia-review-delete-');
    core = DeleteReviewCore()..root = p.join(root.path, 'app');
    Directory(p.join(core.root, 'originals')).createSync(recursive: true);
    final image = File('test/fixtures/creative-analysis.png').readAsBytesSync();
    File(p.join(core.root, 'preview.png')).writeAsBytesSync(image);
    original = File(
      p.join(core.root, 'originals', raw ? 'scene.nef' : 'scene.png'),
    )..writeAsBytesSync(image);
    other = File(p.join(core.root, 'originals', 'unselected.png'))
      ..writeAsBytesSync(image);
    system = File(p.join(root.path, 'phone-original.jpg'))
      ..writeAsBytesSync([4, 5, 6]);
    camera = File(p.join(root.path, 'camera-original.nef'))
      ..writeAsBytesSync([7, 8, 9]);
    version = File(p.join(core.root, 'exported.jpg'))
      ..writeAsBytesSync([10, 11, 12]);
    state = AppState(core)
      ..photos = [
        Photo(original.path, '待复核照片', {'raw': raw, 'width': 64, 'height': 64}),
        Photo(other.path, '没有选中的照片', {'width': 64, 'height': 64}),
      ];
    if (raw) {
      working = File(p.join(core.root, 'originals', 'working.jpg'))
        ..writeAsBytesSync(image);
      state.photos.add(
        Photo(working!.path, '显影副本', {
          'rawSource': original.path,
          'width': 64,
          'height': 64,
        }),
      );
    }
    review = PendingPhotoReview(state);
  }
  late final Directory root;
  late final DeleteReviewCore core;
  late final AppState state;
  late final File original, other, system, camera, version;
  File? working;
  late final PendingPhotoReview review;
  Future<void> seed() => review.store.update(
    (data) => data['review'] = {
      original.path: 'pending',
      other.path: 'pending',
      if (working != null) working!.path: 'pending',
    },
  );
  void close() {
    state.dispose();
    expect(p.isWithin(Directory.systemTemp.path, root.path), isTrue);
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException catch (failure) {
      // Windows image codecs can retain a handle after the widget is disposed.
      // Only defer retirement of this verified synthetic temp directory.
      if (failure.osError?.errorCode != 32) rethrow;
    }
  }
}

Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 250 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

Future<void> showReview(
  WidgetTester tester,
  DeleteFixture f, {
  double scale = 1,
}) async {
  await tester.runAsync(f.seed);
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    f.close();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: PendingPhotoReviewPage(state: f.state),
    ),
  );
  await pumpUntil(
    tester,
    () =>
        find.byKey(ValueKey('photo-${f.original.path}')).evaluate().isNotEmpty,
  );
  await tester.longPress(find.byKey(ValueKey('photo-${f.original.path}')));
  await tester.pump();
  await tester.tap(find.text('删除所选'));
  await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isNotEmpty);
}

void main() {
  testWidgets(
    'linked phone source offers a separate scope and cancel preserves every copy',
    (tester) async {
      final f = DeleteFixture();
      await tester.runAsync(
        () => f.state.linkPhonePhoto(f.state.photos.first, {
          'id': 'phone-original',
          'name': 'phone.png',
        }),
      );
      await showReview(tester, f);
      expect(find.text('选择删除范围'), findsOneWidget);
      await tester.tap(
        find
            .descendant(of: find.byType(AlertDialog), matching: find.text('取消'))
            .last,
      );
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      expect(f.original.existsSync(), isTrue);
      expect(f.system.existsSync(), isTrue);
      expect(f.core.calls.where((x) => x.$1.contains('delete')), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
  testWidgets(
    'system denial keeps phone original app copy and pending review',
    (tester) async {
      final f = DeleteFixture();
      f.system.writeAsBytesSync(f.original.readAsBytesSync());
      f.core.phoneOriginal = f.system;
      f.core.denyPhoneDeletion = true;
      await tester.runAsync(
        () => f.state.linkPhonePhoto(f.state.photos.first, {
          'id': 'phone-original',
          'name': 'phone.png',
        }),
      );
      await showReview(tester, f);
      await tester.tap(find.text('同时删除手机原片'));
      await pumpUntil(
        tester,
        () => find.textContaining('将删除所选关联').evaluate().isNotEmpty,
      );
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(tester, () => find.text('未完成删除').evaluate().isNotEmpty);
      await tester.tap(find.text('关闭'));
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      expect(f.original.existsSync(), isTrue);
      expect(f.system.existsSync(), isTrue);
      expect(
        f.core.calls.where((x) => x.$1.startsWith('album.delete')),
        isEmpty,
      );
      expect(
        (await tester.runAsync(f.review.load))!.map((x) => x.path),
        contains(f.original.path),
      );
    },
  );
  testWidgets(
    'confirmed system deletion and canceled app cleanup leave an explicit pending copy',
    (tester) async {
      final f = DeleteFixture();
      f.system.writeAsBytesSync(f.original.readAsBytesSync());
      f.core.phoneOriginal = f.system;
      await tester.runAsync(
        () => f.state.linkPhonePhoto(f.state.photos.first, {
          'id': 'phone-original',
          'name': 'phone.png',
        }),
      );
      await showReview(tester, f);
      await tester.tap(find.text('同时删除手机原片'));
      await pumpUntil(
        tester,
        () => find.textContaining('将删除所选关联').evaluate().isNotEmpty,
      );
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(
        tester,
        () => find.textContaining('已确认删除 1 张手机原片').evaluate().isNotEmpty,
      );
      await tester.tap(
        find
            .descendant(of: find.byType(AlertDialog), matching: find.text('取消'))
            .last,
      );
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      expect(f.system.existsSync(), isFalse);
      expect(f.original.existsSync(), isTrue);
      expect(
        f.core.calls.where((x) => x.$1.startsWith('album.delete')),
        isEmpty,
      );
      expect(
        (await tester.runAsync(f.review.load))!.map((x) => x.path),
        contains(f.original.path),
      );
      expect(f.camera.existsSync(), isTrue);
      expect(f.version.existsSync(), isTrue);
    },
  );
  testWidgets(
    'an older broad deletion journal cannot authorize system or exported-copy deletion',
    (tester) async {
      final f = DeleteFixture();
      final name =
          '${sha256.convert(utf8.encode(jsonEncode([
            '',
            false,
            [f.original.path],
          ])))}.json';
      final journal = File(p.join(f.core.root, 'album-delete-tasks', name));
      journal.parent.createSync(recursive: true);
      journal.writeAsStringSync(
        jsonEncode({
          'owner': '',
          'phone': false,
          'locked': true,
          'originals': true,
          'versions': true,
          'system': true,
          'items': [
            {
              'id': f.original.path,
              'done': false,
              'prepared': true,
              'sourceSha': 'old',
              'systemIds': ['phone-original'],
            },
          ],
        }),
      );
      await showReview(tester, f);
      expect(find.textContaining('删除选中的 1 张照片'), findsOneWidget);
      expect(
        f.core.calls.any(
          (x) => x.$1.startsWith('album.delete') || x.$1 == 'gallery.delete',
        ),
        isFalse,
      );
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      await pumpUntil(
        tester,
        () => find.textContaining('已删除 1 张应用内照片').evaluate().isNotEmpty,
      );
      expect(
        f.core.calls.any(
          (x) => x.$1 == 'gallery.delete' || x.$1 == 'album.deleteVersions',
        ),
        isFalse,
      );
      expect(f.system.existsSync(), isTrue);
      expect(f.version.existsSync(), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
  test('frozen RAW deletion includes carriers and repairs pending aliases after partial success', () async {
    final f = DeleteFixture(raw: true);
    addTearDown(f.close);
    await f.seed();
    final snapshot = await f.review.prepareDeletion({f.original.path});
    expect(snapshot.photos.map((x) => x.path).toSet(), {
      f.original.path,
      f.working!.path,
    });
    expect(snapshot.workingCopies, 1);
    await f.original.delete();
    await f.state.removePhotos({f.original.path});
    await f.review.reconcileDeletion(snapshot, {f.original.path});
    expect((await f.review.load()).map((x) => x.path).toSet(), {
      f.working!.path,
      f.other.path,
    });
    await f.working!.delete();
    await f.state.removePhotos({f.working!.path});
    await f.review.reconcileDeletion(snapshot, {f.working!.path});
    expect((await f.review.store.read())['review'], {f.other.path: 'pending'});
    expect(f.system.readAsBytesSync(), [4, 5, 6]);
    expect(f.camera.readAsBytesSync(), [7, 8, 9]);
    expect(f.version.existsSync(), isTrue);
  });
  test(
    'deletion cleanup is account scoped and ignores unrelated confirmed paths',
    () async {
      final f = DeleteFixture();
      addTearDown(f.close);
      await f.seed();
      final snapshot = await f.review.prepareDeletion({f.original.path});
      await f.review.reconcileDeletion(snapshot, {'unrelated'});
      final before = await f.review.store.read();
      f.state.session = {
        'user': {'id': 'other'},
      };
      await expectLater(
        f.review.reconcileDeletion(snapshot, {f.original.path}),
        throwsA(isA<AppFailure>()),
      );
      expect(f.review.store.file.readAsStringSync(), contains('pending'));
      expect(before['review'].length, 2);
      expect(await PendingPhotoReview(f.state).load(), isEmpty);
      expect(f.original.existsSync(), isTrue);
    },
  );
  testWidgets('cancel preserves selection records and every original', (
    tester,
  ) async {
    final f = DeleteFixture();
    await showReview(tester, f, scale: 1.8);
    expect(find.textContaining('手机相册、相机中的原片'), findsOneWidget);
    expect(f.core.calls.any((x) => x.$1.startsWith('album.delete')), isFalse);
    await tester.tap(find.text('取消').last);
    await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    expect(f.original.existsSync(), isTrue);
    expect((await tester.runAsync(f.review.load))!.length, 2);
    expect(find.textContaining('已选 1 张'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets(
    'confirmed deletion removes app photo and review record while preserving all other copies',
    (tester) async {
      final f = DeleteFixture();
      await showReview(tester, f);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      await pumpUntil(
        tester,
        () => find.textContaining('已删除 1 张应用内照片').evaluate().isNotEmpty,
      );
      expect(f.original.existsSync(), isFalse);
      expect(f.other.existsSync(), isTrue);
      final saved = await tester.runAsync(f.review.store.read);
      expect(saved!['review'], {f.other.path: 'pending'});
      expect(f.system.readAsBytesSync(), [4, 5, 6]);
      expect(f.camera.readAsBytesSync(), [7, 8, 9]);
      expect(f.version.existsSync(), isTrue);
      expect(
        f.core.calls.any(
          (x) => x.$1 == 'gallery.delete' || x.$1 == 'album.deleteVersions',
        ),
        isFalse,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
  testWidgets(
    'partial RAW deletion can retry its carrier using the same operation identity',
    (tester) async {
      final f = DeleteFixture(raw: true);
      f.core.failPath = f.working!.path;
      await showReview(tester, f);
      expect(find.textContaining('含 1 张 RAW 显影副本'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(tester, () => find.text('重试未完成项').evaluate().isNotEmpty);
      expect(f.original.existsSync(), isFalse);
      expect(f.working!.existsSync(), isTrue);
      final failId = f.core.calls
          .lastWhere((x) => x.$1 == 'album.deleteOriginal')
          .$2['operationId'];
      f.core.failPath = null;
      await tester.tap(find.text('重试未完成项'));
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      await pumpUntil(
        tester,
        () => find.textContaining('已删除 2 张应用内照片').evaluate().isNotEmpty,
      );
      expect(f.working!.existsSync(), isFalse);
      expect(
        f.core.calls
            .lastWhere((x) => x.$1 == 'album.deleteOriginal')
            .$2['operationId'],
        failId,
      );
      expect((await tester.runAsync(f.review.load))!.map((x) => x.path), [
        f.other.path,
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
  testWidgets('switching accounts on confirmation disables deletion', (
    tester,
  ) async {
    final f = DeleteFixture();
    await showReview(tester, f);
    f.state.session = {
      'user': {'id': 'other'},
    };
    f.state.acceptPhotoStars('other', []);
    await tester.pump();
    expect(find.text('账号已改变，请返回重新选择。'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '删除'), findsNothing);
    await tester.tap(find.text('关闭'));
    await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    expect(f.original.existsSync(), isTrue);
    expect(f.core.calls.any((x) => x.$1 == 'album.deleteOriginal'), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets(
    'closing a partial deletion retains its working copy for a later review retry',
    (tester) async {
      final f = DeleteFixture(raw: true);
      f.core.failPath = f.working!.path;
      await showReview(tester, f);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(tester, () => find.text('重试未完成项').evaluate().isNotEmpty);
      await tester.tap(find.text('关闭'));
      await pumpUntil(
        tester,
        () => find.textContaining('仍有 1 张未删除，保留待复核').evaluate().isNotEmpty,
      );
      final rows = await tester.runAsync(f.review.load);
      expect(rows!.map((x) => x.path).toSet(), {f.working!.path, f.other.path});
      expect(f.original.existsSync(), isFalse);
      f.core.failPath = null;
      await tester.ensureVisible(
        find.byKey(ValueKey('photo-${f.working!.path}')),
      );
      await tester.longPress(find.byKey(ValueKey('photo-${f.working!.path}')));
      await tester.pump();
      await tester.tap(find.text('删除所选'));
      await pumpUntil(
        tester,
        () => find.widgetWithText(FilledButton, '删除').evaluate().isNotEmpty,
      );
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      await pumpUntil(
        tester,
        () => find.textContaining('对应待复核记录已清除').evaluate().isNotEmpty,
      );
      expect((await tester.runAsync(f.review.load))!.map((x) => x.path), [
        f.other.path,
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );
}
