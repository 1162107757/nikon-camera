import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/pending_photo_review.dart';
import 'package:huevia/theme.dart';

class ReviewCore extends HueviaCore {
  final starred = <String>{}, calls = <String>[];
  String? fail;
  void Function()? afterStar;
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add(operation);
    if (operation == 'draft.load') {
      return {'sourceSha': 'fixture', 'recipe': Recipe().data};
    }
    if (operation == 'photo.star') {
      if (payload['path'] == fail) throw const AppFailure('模拟标星失败');
      starred.add(payload['path'] as String);
      afterStar?.call();
      return {'keys': starred.toList()};
    }
    throw AppFailure('Unexpected $operation');
  }
}

(AppState, ReviewCore, Directory) setup() {
  final root = Directory.systemTemp.createTempSync('huevia-pending-review-');
  final core = ReviewCore()..root = root.path;
  final a = File('${root.path}/a.png'), b = File('${root.path}/b.png');
  final image = File('test/fixtures/creative-analysis.png').readAsBytesSync();
  a.writeAsBytesSync(image);
  b.writeAsBytesSync(image);
  final state = AppState(core)
    ..photos = [
      Photo(a.path, '一号照片.png', {'width': 64, 'height': 64}),
      Photo(b.path, '二号照片.png', {'width': 64, 'height': 64}),
    ];
  return (state, core, root);
}

void main() {
  test('legacy pending journal completes without modifying original bytes or unrelated records', () async {
    final (state, core, root) = setup();
    addTearDown(() {
      state.dispose();
      root.deleteSync(recursive: true);
    });
    final review = PendingPhotoReview(state);
    expect(await review.load(), isEmpty);
    final a = state.photos[0],
        b = state.photos[1],
        original = File(a.path).readAsBytesSync();
    await review.store.update(
      (data) => data['review'] = {
        a.path: 'pending',
        b.path: 'pending',
        'missing': 'pending',
      },
    );
    expect((await review.load()).map((x) => x.path), [a.path, b.path]);
    expect(await review.complete({a.path}, star: false), 1);
    expect(core.calls, isEmpty);
    expect(File(a.path).readAsBytesSync(), original);
    expect((await review.load()).map((x) => x.path), [b.path]);
    expect((await review.store.read())['review']['missing'], 'pending');
  });
  test('RAW working aliases collapse into the original and clear together after starring', () async {
    final (state, core, root) = setup();
    addTearDown(() {
      state.dispose();
      root.deleteSync(recursive: true);
    });
    final original = state.photos[0],
        carrier = Photo('${root.path}/working.jpg', 'carrier.jpg', {
          'rawSource': state.photos[0].path,
        });
    state.photos.add(carrier);
    final review = PendingPhotoReview(state);
    await review.store.update(
      (data) =>
          data['review'] = {original.path: 'pending', carrier.path: 'pending'},
    );
    expect((await review.load()).map((x) => x.path), [original.path]);
    expect(await review.complete({original.path}, star: true), 1);
    expect(core.starred, {original.path});
    expect((await review.store.read())['review'], isEmpty);
    expect(File(original.path).existsSync(), isTrue);
  });
  test('native failure retains unfinished records and account switches cannot clear the prior journal', () async {
    final (state, core, root) = setup();
    addTearDown(() {
      state.dispose();
      root.deleteSync(recursive: true);
    });
    final a = state.photos[0],
        b = state.photos[1],
        review = PendingPhotoReview(state);
    await review.store.update(
      (data) => data['review'] = {a.path: 'pending', b.path: 'pending'},
    );
    core.fail = b.path;
    await expectLater(
      review.complete({a.path, b.path}, star: true),
      throwsA(isA<AppFailure>()),
    );
    expect((await review.load()).map((x) => x.path), [b.path]);
    core.fail = null;
    final journalBefore = review.store.file.readAsStringSync();
    core.afterStar = () => state.session = {
      'user': {'id': 'other'},
    };
    await expectLater(
      review.complete({b.path}, star: true),
      throwsA(isA<AppFailure>()),
    );
    expect(review.store.file.readAsStringSync(), journalBefore);
    expect(await PendingPhotoReview(state).load(), isEmpty);
  });
  testWidgets(
    'review grid supports long press and completion on a compact screen',
    (tester) async {
      final (state, _, root) = setup();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        state.dispose();
        root.deleteSync(recursive: true);
      });
      final review = PendingPhotoReview(state), photo = state.photos.first;
      await tester.runAsync(
        () => review.store.update(
          (data) => data['review'] = {photo.path: 'pending'},
        ),
      );
      tester.view.physicalSize = const Size(320, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: PendingPhotoReviewPage(state: state),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('1 张待复核'), findsOneWidget);
      await tester.longPress(find.byKey(ValueKey('photo-${photo.path}')));
      await tester.pump();
      expect(find.text('标星保留'), findsOneWidget);
      await tester.tap(find.text('完成复核'));
      for (var i = 0; i < 200 && find.text('暂无待复核照片').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final dynamic view = tester.state(find.byType(PendingPhotoReviewPage));
      expect(view.error, isNull);
      expect(find.text('暂无待复核照片'), findsOneWidget);
      expect(find.text('已完成 1 张复核，原片仍在相册。'), findsOneWidget);
      expect(File(photo.path).existsSync(), isTrue);
      expect(await tester.runAsync(() => review.load()), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
