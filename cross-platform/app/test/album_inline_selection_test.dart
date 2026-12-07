import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/album_batch.dart';
import 'package:huevia/album_export_action.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/photo_grid.dart';
import 'package:huevia/photos.dart';
import 'package:huevia/theme.dart';

class _AlbumCore extends HueviaCore {
  final calls = <String>[];
  final rows = [
    for (var i = 0; i < 18; i++)
      <String, dynamic>{
        'id': '/unavailable/$i.jpg',
        'name': '$i.jpg',
        'date': 0,
        'raw': false,
      },
  ];
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add(operation);
    if (operation == 'photo.stars') return {'keys': <String>[]};
    if (operation == 'gallery.access') return {'access': 'all'};
    if (operation == 'gallery.page') {
      return {'items': rows, 'nextOffset': 18, 'hasMore': false};
    }
    throw AppFailure(operation);
  }
}

void main() {
  for (final phone in [false, true]) {
    testWidgets(
      '${phone ? 'Phone' : 'App'} selection retains the existing grid and scroll, then back only exits selection',
      (tester) async {
        tester.view.physicalSize = phone
            ? const Size(812, 375)
            : const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final core = _AlbumCore();
        final state = AppState(core)
          ..photos = core.rows
              .map(
                (r) => Photo(r['id'] as String, r['name'] as String, const {}),
              )
              .toList()
          ..uiPreferences = {
            'album': {'source': phone ? 'phone' : 'app'},
          };
        final notifications = <bool>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            home: NotificationListener<AlbumSelectionChanged>(
              onNotification: (n) {
                notifications.add(n.active);
                return true;
              },
              child: PhotosPage(state: state),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(find.byType(PhotoMasonry), const Offset(0, -700));
        await tester.pumpAndSettle();
        final element = tester.element(find.byType(PhotoMasonry));
        final scrollable = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(PhotoMasonry),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        final offset = scrollable.position.pixels;
        expect(offset, greaterThan(0));
        await tester.tap(find.text(phone ? '批量修图' : '选择'));
        await tester.pumpAndSettle();
        expect(tester.element(find.byType(PhotoMasonry)), same(element));
        expect(scrollable.position.pixels, closeTo(offset, .1));
        expect(find.byType(AlbumSelectionPage), findsNothing);
        expect(find.text('已选 0 张'), findsOneWidget);
        expect(
          find.byType(AlbumExportAction),
          phone ? findsOneWidget : findsNothing,
        );
        expect(find.text('导出'), phone ? findsOneWidget : findsNothing);
        expect(find.text('套用预设'), phone ? findsOneWidget : findsNothing);
        await tester.tap(find.text('全选'));
        await tester.pump();
        expect(find.text('已选 18 张'), findsOneWidget);
        if (!phone) {
          await tester.tap(find.byTooltip('相册工具'));
          await tester.pumpAndSettle();
          expect(find.text('套用预设'), findsOneWidget);
          expect(find.text('导出'), findsOneWidget);
          expect(find.text('删除'), findsOneWidget);
          await tester.tap(find.byTooltip('收起相册工具'));
          await tester.pumpAndSettle();
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(PhotosPage), findsOneWidget);
        expect(find.byType(AlbumExportAction), findsNothing);
        expect(tester.element(find.byType(PhotoMasonry)), same(element));
        expect(scrollable.position.pixels, closeTo(offset, .1));
        expect(notifications, [true, true, false]);
        expect(
          core.calls.where((c) => c.contains('delete') || c.contains('export')),
          isEmpty,
        );
        await tester.pumpWidget(const SizedBox());
        state.dispose();
      },
    );
  }

  testWidgets(
    'Selection uses the protected delete confirmation and an account switch invalidates selected actions',
    (tester) async {
      final core = _AlbumCore();
      final state = AppState(core)
        ..photos = [const Photo('/unavailable/0.jpg', '0.jpg', {})]
        ..session = {
          'user': {'id': 'alice'},
        };
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: PhotosPage(state: state),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择'));
      await tester.pump();
      await tester.tap(find.text('全选'));
      await tester.pump();
      await tester.tap(find.byTooltip('相册工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('删除选中的 1 张照片？'), findsOneWidget);
      expect(find.text('删除范围'), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(core.calls.where((c) => c.contains('delete')), isEmpty);
      state.acceptAuthenticatedSession({
        'verified': true,
        'user': {'id': 'bob'},
      });
      await tester.pumpAndSettle();
      expect(find.text('账号已改变，请返回重新选择。'), findsOneWidget);
      expect(find.text('删除'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(AlbumExportAction), findsNothing);
      expect(find.text('选择'), findsOneWidget);
      expect(core.calls.where((c) => c.contains('delete')), isEmpty);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );
}
