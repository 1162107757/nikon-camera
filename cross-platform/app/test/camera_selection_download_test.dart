import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_grid.dart';
import 'package:huevia/camera_previews.dart';
import 'package:huevia/camera_selection_download.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/sync_tools_dock.dart';
import 'package:huevia/theme.dart';

import 'camera_reconnect_226_test.dart' as fixtures;

class SelectionCameraCore extends fixtures.ReconnectCore226 {
  bool catalogOnly = false;
  bool catalogOriginalsAvailable = false;
  @override
  Json snapshot({String? session, bool? isConnected}) => {
    ...super.snapshot(session: session, isConnected: isConnected),
    'inventoryReady': true,
  };

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'gallery.exportAlbums') {
      return {
        'items': ['DCIM/旅行/'],
      };
    }
    if (operation == 'camera.page') {
      calls.add((operation, Map<String, dynamic>.of(payload), jobId));
      return {
        'catalogOnly': catalogOnly,
        'items': [
          for (var handle = 1; handle <= 3; handle++)
            {
              'handle': handle,
              'storage': 1,
              'name': 'DSC_000$handle.JPG',
              'bytes': 5000,
              'width': 2400,
              'height': 1600,
              'raw': false,
              if (catalogOnly) ...{
                'catalogOnly': true,
                'descriptor': handle.toString().padLeft(64, '0'),
              },
            },
        ],
        'nextOffset': 3,
        'hasMore': false,
      };
    }
    if (operation == 'camera.catalog.prepareDownload') {
      calls.add((operation, Map.of(payload), jobId));
      return {
        'session': payload['session'],
        'originalsUnavailable': !catalogOriginalsAvailable,
        if (catalogOriginalsAvailable)
          'items': [
            for (final item in payload['items'] as List)
              {
                ...(item as Map),
                'name': 'DSC_0001.JPG',
                'bytes': 42,
                'raw': false,
                'storage': 1,
              },
          ],
      };
    }
    return super.call(operation, payload, jobId);
  }
}

void main() {
  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'Download circle paints a dark 56dp disc and white icon under conflicting ${brightness.name} button themes',
      (tester) async {
        for (final enabled in [true, false]) {
          var downloads = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: hueviaTheme(brightness).copyWith(
                iconButtonTheme: const IconButtonThemeData(
                  style: ButtonStyle(
                    backgroundColor: WidgetStatePropertyAll(Colors.transparent),
                    foregroundColor: WidgetStatePropertyAll(Colors.black),
                  ),
                ),
                iconTheme: const IconThemeData(color: Colors.black, size: 14),
              ),
              home: Scaffold(
                body: Center(
                  child: CameraSelectionDownload(
                    count: 137,
                    onPressed: enabled ? () => downloads++ : null,
                  ),
                ),
              ),
            ),
          );
          final action = find.byKey(const Key('camera-selection-download'));
          expect(tester.getSize(action), const Size(56, 56));
          final surface = find.descendant(
            of: action,
            matching: find.byType(Material),
          );
          expect(surface, findsOneWidget);
          final material = tester.widget<Material>(surface);
          expect(material.color, const Color(0xff242420));
          expect(material.shape, isA<CircleBorder>());
          expect(material.clipBehavior, Clip.antiAlias);
          final physicalShape = find.descendant(
            of: surface,
            matching: find.byType(PhysicalShape),
          );
          expect(physicalShape, findsOneWidget);
          final paint = tester.renderObject<RenderPhysicalShape>(physicalShape);
          expect(paint.color, const Color(0xff242420));
          expect(paint.size, const Size(56, 56));
          final outline = paint.clipper!.getClip(paint.size);
          expect(outline.contains(const Offset(28, 28)), true);
          expect(outline.contains(const Offset(28, 2)), true);
          expect(outline.contains(const Offset(1, 1)), false);
          final icon = tester.widget<Icon>(
            find.descendant(of: action, matching: find.byType(Icon)),
          );
          expect(icon.icon, Icons.download_rounded);
          expect(icon.color, Colors.white);
          expect(icon.size, 28);
          expect(find.text('99+'), findsOneWidget);
          final gesture = await tester.startGesture(tester.getCenter(action));
          await tester.pump();
          expect(paint.color, const Color(0xff242420));
          expect(icon.color, Colors.white);
          await gesture.up();
          await tester.pump(const Duration(milliseconds: 500));
          expect(downloads, enabled ? 1 : 0);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets('Catalog original refusal keeps the user on the selection', (
    tester,
  ) async {
    final core = SelectionCameraCore()
      ..connected = true
      ..platform = 'android'
      ..catalogOnly = true;
    final state = fixtures.ReconnectState226(core);
    addTearDown(() => fixtures.closeReconnect226(tester, state, core));
    await fixtures.mountCamera226(tester, state);
    await fixtures.untilReconnect(
      tester,
      () => find.text('DSC_0001.JPG').evaluate().isNotEmpty,
      'Camera catalog entries must load',
    );
    await tester.tap(find.text('选择'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('camera-photo-selection-1')));
    await tester.pump();
    expect(find.text('已选 1 张'), findsOneWidget);
    await tester.tap(find.byKey(const Key('camera-selection-download')));
    await fixtures.untilReconnect(
      tester,
      () => find.textContaining('相机未开放所选照片的原片读取').evaluate().isNotEmpty,
      'The refusal must explain the problem without switching tabs',
    );
    final request = core.operations('camera.catalog.prepareDownload').single.$2;
    expect(request['items'], [
      {'handle': 1, 'descriptor': '1'.padLeft(64, '0')},
    ]);
    expect(core.operations('camera.live.start'), isEmpty);
    expect(core.operations('camera.download'), isEmpty);
    expect(find.text('已选 1 张'), findsOneWidget);
  });

  testWidgets(
    'Photo and checkbox stay independent in selection mode, including after viewing a photo',
    (tester) async {
      final core = SelectionCameraCore()
        ..connected = true
        ..platform = 'android'
        ..catalogOnly = true
        ..catalogOriginalsAvailable = true;
      final state = fixtures.ReconnectState226(core);
      addTearDown(() => fixtures.closeReconnect226(tester, state, core));
      await fixtures.mountCamera226(tester, state);
      await fixtures.untilReconnect(
        tester,
        () => find.text('DSC_0001.JPG').evaluate().isNotEmpty,
        'Camera photos must actually be loaded',
      );
      expect(find.byKey(const Key('camera-selection-download')), findsNothing);
      await tester.longPress(find.text('DSC_0001.JPG'));
      await tester.pump();
      expect(find.text('已选 1 张'), findsOneWidget);
      expect(find.byType(CameraPhotoViewer), findsNothing);
      final second = find.byKey(const Key('camera-photo-selection-2'));
      expect(tester.getSize(second), const Size.square(48));
      final checkSemantics = find
          .descendant(of: second, matching: find.byType(Semantics))
          .first;
      expect(
        tester.widget<Semantics>(checkSemantics).properties.checked,
        isFalse,
      );
      await tester.tapAt(tester.getCenter(find.byType(CameraThumbnail).at(1)));
      await tester.pumpAndSettle();
      expect(find.text('相机预览'), findsOneWidget);
      expect(
        tester
            .widget<CameraPhotoViewer>(find.byType(CameraPhotoViewer))
            .photo['handle'],
        2,
      );
      expect(core.operations('camera.download'), isEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('已选 1 张'), findsOneWidget);
      expect(
        tester.widget<Semantics>(checkSemantics).properties.checked,
        isFalse,
      );
      await tester.tap(second);
      await tester.pump();
      expect(find.text('已选 2 张'), findsOneWidget);
      expect(find.byType(CameraPhotoViewer), findsNothing);
      expect(
        tester.widget<Semantics>(checkSemantics).properties.checked,
        isTrue,
      );
      expect(find.textContaining('接收 2 张'), findsNothing);
      expect(core.operations('camera.download'), isEmpty);
      final action = find.byKey(const Key('camera-selection-download'));
      final circle = tester.getRect(action);
      final tools = tester.getRect(find.byKey(const Key('sync-tools-dock')));
      expect(circle.width, 56);
      expect(circle.height, circle.width);
      expect(circle.center.dx, closeTo(tools.center.dx, .01));
      expect(tools.top - circle.bottom, 12);
      await tester.tap(action);
      await fixtures.untilReconnect(
        tester,
        () => find.text('接收原文件到哪里').hitTestable().evaluate().isNotEmpty,
        'The floating action must use the real download destination flow',
      );
      expect(core.operations('camera.live.start'), isEmpty);
      expect(
        core.operations('camera.catalog.prepareDownload').single.$2['items'],
        hasLength(2),
      );
      final destinationDialog = find.byType(SimpleDialog);
      final destinations = find.descendant(
        of: destinationDialog,
        matching: find.byType(SimpleDialogOption),
      );
      expect(
        find.descendant(of: destinations.at(0), matching: find.text('应用相册')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: destinations.at(1), matching: find.text('系统相册')),
        findsOneWidget,
      );
      await tester.tap(find.text('应用相册 + 系统相册'));
      await tester.pumpAndSettle();
      expect(find.text('选择手机相册'), findsOneWidget);
      expect(find.text('旅行'), findsOneWidget);
      Navigator.of(tester.element(find.byType(Dialog))).pop();
      await tester.pumpAndSettle();
      expect(find.text('已选 2 张'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(find.byKey(const Key('camera-selection-download')), findsNothing);
      expect(find.text('选择'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Selection circle fits a narrow large-text screen and yields to the expanded tools panel',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var downloads = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              floatingActionButton: SyncToolsDock(
                selectionCount: 100,
                onDownloadSelection: () => downloads++,
                onDownloads: () {},
                onRemote: () {},
                onSlots: () {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('camera-selection-download')));
      await tester.pump();
      expect(downloads, 1);
      await tester.tap(find.byKey(const Key('sync-tools-dock')));
      await tester.pump();
      expect(
        find.byKey(const Key('camera-selection-download')).hitTestable(),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('camera-selection-download')), findsNothing);
      expect(find.byKey(const Key('sync-tools-panel')), findsOneWidget);
      await tester.tap(find.byTooltip('收起相机工具'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('camera-selection-download')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
