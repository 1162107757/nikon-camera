import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_grid.dart';
import 'package:huevia/camera_previews.dart';
import 'package:huevia/camera_transfer.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';

import 'camera_test.dart' as camera;

class _CatalogCamera extends camera.CameraCore {
  _CatalogCamera(super.preview);

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'camera.thumbnail' &&
        payload['handle'] == 1 &&
        payload['refresh'] != true) {
      calls.add((operation, payload));
      return {
        'session': payload['session'],
        'handle': 1,
        'catalogPreviewUnavailable': true,
      };
    }
    return super.call(operation, payload, jobId);
  }
}

class _SlowScrollCamera extends camera.CameraCore {
  _SlowScrollCamera(super.preview);

  final firstReply = Completer<void>();
  final reads = <int>[];

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'camera.thumbnail') {
      reads.add(payload['handle'] as int);
      if (reads.length == 1) await firstReply.future;
    }
    return super.call(operation, payload, jobId);
  }
}

Json _photo(int handle) => {
  'handle': handle,
  'name': 'DSC_$handle.JPG',
  'catalogOnly': true,
  'bytes': 1000000,
};

Future<(_CatalogCamera, CameraPreviews, CameraTransfer)> _fixture() async {
  final core = _CatalogCamera((await camera.fixture()).preview);
  final state = AppState(core);
  final previews = CameraPreviews(core)..setSession('hotspot-one');
  final transfer = CameraTransfer(state);
  addTearDown(() {
    transfer.dispose();
    previews.dispose();
    state.dispose();
  });
  return (core, previews, transfer);
}

void main() {
  testWidgets('scrolling back reads the visible rows before abandoned rows', (
    tester,
  ) async {
    final core = _SlowScrollCamera((await camera.fixture()).preview);
    final state = AppState(core);
    final previews = CameraPreviews(core)..setSession('slow-session');
    final transfer = CameraTransfer(state);
    final scroll = ScrollController();
    addTearDown(() async {
      if (!core.firstReply.isCompleted) core.firstReply.complete();
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
      previews.dispose();
      transfer.dispose();
      state.dispose();
    });
    final items = List.generate(320, (index) => _photo(index + 1));
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: Scaffold(
          body: CustomScrollView(
            controller: scroll,
            slivers: [
              CameraPhotoGrid(
                items: items,
                previews: previews,
                transfer: transfer,
                onDownload: (_) async => fail('Unexpected original download'),
                sliver: true,
              ),
            ],
          ),
        ),
      ),
    );
    expect(core.reads, [1]);
    for (final fraction in [.13, .26, .39, .52, .65, .78, 1.0, 0.0]) {
      scroll.jumpTo(scroll.position.maxScrollExtent * fraction);
      await tester.pump();
    }
    expect(core.reads, [1], reason: 'Keep the camera reads serialized');
    core.firstReply.complete();
    await camera.settleImages(tester);
    expect(core.reads.take(3), [1, 2, 3]);
    expect(core.reads, everyElement(lessThan(35)));
    expect(core.reads.where((handle) => handle == 1), hasLength(1));
    expect(find.byType(CircularProgressIndicator), findsNothing);

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await camera.settleImages(tester);
    expect(core.reads, contains(320));
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets(
    'a missing catalog thumbnail does not prevent visible rows after a scroll or reconnect from loading',
    (tester) async {
      final (core, previews, transfer) = await _fixture();
      final items = List.generate(100, (index) => _photo(index + 1));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      Future<void> show() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            home: Scaffold(
              body: CustomScrollView(
                controller: scroll,
                slivers: [
                  CameraPhotoGrid(
                    items: items,
                    previews: previews,
                    transfer: transfer,
                    onDownload: (_) async =>
                        fail('Browsing should only load thumbnails'),
                    sliver: true,
                  ),
                ],
              ),
            ),
          ),
        );
        await camera.settleImages(tester);
      }

      bool read(String session, int handle) => core.calls.any(
        (call) =>
            call.$1 == 'camera.thumbnail' &&
            call.$2['session'] == session &&
            call.$2['handle'] == handle,
      );
      await show();
      expect(read('hotspot-one', 1), isTrue);
      expect(read('hotspot-one', 2), isTrue);
      expect(read('hotspot-one', 100), isFalse);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await camera.settleImages(tester);
      expect(read('hotspot-one', 100), isTrue);
      expect(
        find.byWidgetPredicate(
          (w) => w is Image && w.semanticLabel == 'DSC_100.JPG 缩略图',
        ),
        findsOneWidget,
      );

      // A new connection can reuse both handles and the inventory snapshot.
      previews.setSession('hotspot-two');
      await show();
      expect(read('hotspot-two', 100), isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a viewer can retry one missing catalog preview without reconnecting',
    (tester) async {
      final (core, previews, transfer) = await _fixture();
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: CameraPhotoViewer(
            photo: _photo(1),
            previews: previews,
            transfer: transfer,
            onDownload: () async =>
                fail('Preview retry should not download an original'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('当前手机热点会话未开放照片预览'), findsNothing);
      await tester.tap(find.text('这张照片暂无预览，点此重试'));
      await camera.settleImages(tester);
      expect(core.calls.last.$2['refresh'], isTrue);
      expect(
        find.byWidgetPredicate(
          (w) => w is Image && w.semanticLabel == 'DSC_1.JPG 相机预览',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('photo body opens a pinch-zoomable preview in selection mode', (
    tester,
  ) async {
    final (_, previews, transfer) = await _fixture();
    final selected = <int>{1};
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: Scaffold(
          body: CameraPhotoGrid(
            items: [_photo(1), _photo(2)],
            previews: previews,
            transfer: transfer,
            selection: selected,
            onSelect: (photo) => selected.add(photo['handle'] as int),
            onDownload: (_) async => fail('Zoom must not download originals'),
          ),
        ),
      ),
    );
    await camera.settleImages(tester);
    await tester.tapAt(tester.getCenter(find.byType(CameraThumbnail).last));
    await camera.settleImages(tester);
    final preview = find.byType(InteractiveViewer);
    final center = tester.getCenter(preview);
    final left = await tester.startGesture(center - const Offset(25, 0));
    final right = await tester.startGesture(center + const Offset(25, 0));
    await left.moveBy(const Offset(-35, 0));
    await right.moveBy(const Offset(35, 0));
    await tester.pump();
    final transform = tester
        .widget<InteractiveViewer>(preview)
        .transformationController!;
    expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
    await left.up();
    await right.up();
    expect(selected, {1});
    await tester.pumpWidget(const SizedBox());
  });
}
