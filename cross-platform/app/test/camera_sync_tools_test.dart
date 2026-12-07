import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera.dart';
import 'package:huevia/camera_downloads.dart';
import 'package:huevia/camera_live.dart';
import 'package:huevia/camera_live_workbench.dart';
import 'package:huevia/camera_workbench_projects.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/main.dart';
import 'package:huevia/project_presets.dart';
import 'package:huevia/sync_tools_dock.dart';
import 'package:huevia/theme.dart';

import 'camera_reconnect_226_test.dart' as reconnect;
import 'camera_test.dart' as fixtures;

class _HotspotRecoveryCore extends reconnect.ReconnectCore226 {
  final recovery = Completer<void>();
  final stopAck = Completer<void>();
  String? recoveredFrom;

  @override
  Json snapshot({String? session, bool? isConnected}) => {
    ...super.snapshot(session: session, isConnected: isConnected),
    'transport': 'wifi',
    'wifiMode': 'phoneHotspot',
    if (recoveredFrom != null) 'recoveredFromSession': recoveredFrom,
  };

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'camera.recover') {
      calls.add((op, Map.of(payload), jobId));
      await recovery.future;
      return snapshot();
    }
    if (op == 'camera.live.stop') {
      final result = super.call(op, payload, jobId);
      await stopAck.future;
      return result;
    }
    return super.call(op, payload, jobId);
  }

  void replaceSession() {
    recoveredFrom = photoSession;
    photoSession = 'hotspot-recovered';
    connected = true;
  }
}

class SyncCore extends fixtures.CameraCore {
  SyncCore(super.preview);
  final events = StreamController<dynamic>.broadcast();
  @override
  Stream<dynamic> get operationProgress => events.stream;
  final pages = <Json>[];
  final next = Completer<Json>();
  bool failNext = false;
  bool connected = true;
  String notice = '';
  int statusCalls = 0;
  bool showQueue = false;
  final queueGet = Completer<Json>();
  final cancelled = <String>[];
  final shootingProjects = <Json>[];
  final listedProjects = <Json>[];
  final openedProjects = <Json>[];
  final createdProjects = <Json>[];

  Json batch(int first, int count, {bool more = true, int? offset}) => {
    'items': [
      for (var i = first; i < first + count; i++)
        {
          'handle': i,
          'name': 'DSC_$i.JPG',
          'bytes': 1024,
          'width': 100,
          'height': 100,
        },
    ],
    'nextOffset': offset ?? first + count - 1,
    'hasMore': more,
  };

  @override
  Future<void> cancel(String id) async => cancelled.add(id);

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'camera.page') {
      pages.add(Map.of(payload));
      if (payload['offset'] == 0) return batch(1, 24);
      if (failNext) throw const AppFailure('后续目录读取失败');
      return next.future;
    }
    if (op == 'downloads.list') {
      return {
        'items': showQueue
            ? [
                {'id': 'owned-queue', 'done': 0, 'count': 1, 'phase': 'ready'},
              ]
            : [],
      };
    }
    if (op == 'downloads.get') return queueGet.future;
    if (op == 'project.list') {
      listedProjects.add(Map.of(payload));
      return {'items': shootingProjects};
    }
    if (op == 'project.open') {
      openedProjects.add(Map.of(payload));
      return {
        ...?shootingProjects
            .where((p) => p['id'] == payload['projectId'])
            .firstOrNull,
        'photos': [],
        'tasks': [],
      };
    }
    if (op == 'project.create') {
      createdProjects.add(Map.of(payload));
      final project = {'id': 'new-shoot', 'name': payload['name']};
      shootingProjects.add(project);
      return project;
    }
    if (op == 'camera.live.start' || op == 'project.live.start') {
      calls.add((op, Map.of(payload)));
      throw StateError('Unexpected start: $op');
    }
    if (op == 'camera.live.stop' || op == 'project.live.stop') {
      calls.add((op, Map.of(payload)));
      return {'connected': connected};
    }
    if (op == 'gallery.access') return {'access': 'none'};
    if (op == 'photo.stars') return {'keys': []};
    if (op == 'camera.status') {
      statusCalls++;
      return {
        'connected': connected,
        'session': connected ? 'z6-fixture' : '',
        'model': connected ? 'Z 6_2' : '',
        'connectionNotice': notice,
        'mode': connected ? 'photos' : 'none',
        'inventoryReady': pages.isNotEmpty,
      };
    }
    if (op == 'camera.thumbnail') {
      return super.call(op, payload, jobId);
    }
    return {};
  }
}

class SyncTestState extends AppState {
  SyncTestState(super.core);
  void signIn(String id) {
    session = {
      'user': {'id': id},
    };
    notifyListeners();
  }
}

Future<SyncCore> syncCore() async {
  final base = await fixtures.fixture();
  final core = SyncCore(base.preview);
  addTearDown(core.events.close);
  return core;
}

void main() {
  Future<void> beginRecovery(
    WidgetTester tester,
    _HotspotRecoveryCore core,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    core.connected = false;
    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await reconnect.untilReconnect(
      tester,
      () => core.operations('camera.recover').isNotEmpty,
      'foreground recovery must request a new hotspot session',
    );
    core.replaceSession();
  }

  Future<(AppState, _HotspotRecoveryCore)> openHotspot(
    WidgetTester tester,
  ) async {
    final core = _HotspotRecoveryCore()..connected = true;
    final state = SyncTestState(core)..signIn('owner');
    addTearDown(() async {
      if (!core.recovery.isCompleted) core.recovery.complete();
      if (!core.stopAck.isCompleted) core.stopAck.complete();
      await tester.pumpWidget(const SizedBox());
      if (state.cameraLiveActive) await state.cameraLive.stop();
      state.dispose();
      await core.close();
    });
    await fixtures.open(tester, state);
    return (state, core);
  }

  testWidgets(
    'Maintenance can read the recovered album before foreground returns without a second first page',
    (tester) async {
      final (_, core) = await openHotspot(tester);
      expect(core.operations('camera.page'), hasLength(1));
      await beginRecovery(tester, core);
      final album = core.holdPage();
      core.maintenance();
      await reconnect.untilReconnect(
        tester,
        () => core.operations('camera.page').length == 2,
        'maintenance must start the unread first page while recovery returns',
      );
      core.recovery.complete();
      core.maintenance();
      await tester.pump();
      album.complete(reconnect.ReconnectCore226.emptyPage);
      await tester.pumpAndSettle();
      core.maintenance();
      await tester.pumpAndSettle();
      expect(
        core
            .operations('camera.page')
            .map((c) => (c.$2['session'], c.$2['offset'])),
        [(core.recoveredFrom, 0), (core.photoSession, 0)],
      );
    },
  );

  testWidgets(
    'Recovered live reception yields the connected album only after the user stops it',
    (tester) async {
      final (state, core) = await openHotspot(tester);
      await state.cameraLive.start('project-one', '拍摄项目');
      await beginRecovery(tester, core);
      core.recovery.complete();
      final action = find.byKey(
        const Key('sync-open-camera-photos-after-live'),
      );
      await reconnect.untilReconnect(
        tester,
        () =>
            state.cameraLive.active &&
            state.cameraLive.session == core.photoSession &&
            action.evaluate().isNotEmpty,
        'recovery must resume the watch and offer an action in camera photos',
      );
      expect(find.text('结束接收并读取照片'), findsOneWidget);
      expect(core.operations('camera.live.start'), hasLength(2));
      expect(core.operations('camera.page'), hasLength(1));
      await reconnect.tapReconnectUi(tester, action);
      await reconnect.untilReconnect(
        tester,
        () => core.operations('camera.live.stop').isNotEmpty,
        'the camera must finish stopping its restored watch before album access',
      );
      expect(core.operations('camera.page'), hasLength(1));
      core.stopAck.complete();
      // Draining the restored subscriptions also uses the host event loop.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await reconnect.untilReconnect(
        tester,
        () => !state.cameraLive.active,
        'the restored file receiver must release the session after its stop acknowledgement',
      );
      await tester.pumpAndSettle();
      expect(state.cameraLiveActive, isFalse);
      expect(action, findsNothing);
      expect(
        core
            .operations('camera.page')
            .map((c) => (c.$2['session'], c.$2['offset'])),
        [(core.recoveredFrom, 0), (core.photoSession, 0)],
      );
      expect(
        core.operations('camera.live.stop').single.$2['preserveConnection'],
        isNot(false),
      );
      expect(core.operations('camera.disconnect'), isEmpty);
      expect(core.connected, isTrue);
    },
  );

  testWidgets(
    'A late queue-history result never installs another account record into the floating window',
    (tester) async {
      final core = (await syncCore())..showQueue = true;
      final state = SyncTestState(core)..signIn('first-owner');
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: CameraDownloadsPage(state: state, embedded: true),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('0 / 1 张'));
      await tester.pump();
      core.showQueue = false;
      state.signIn('second-owner');
      await tester.pumpAndSettle();
      core.queueGet.complete({
        'id': 'owned-queue',
        'phase': 'done',
        'items': [
          {'name': 'from-first-account.jpg', 'phase': 'completed'},
        ],
      });
      await tester.pumpAndSettle();
      expect(state.cameraDownloads.current, isNull);
      expect(find.text('0 / 1 张'), findsNothing);
      expect(find.text('from-first-account.jpg'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );
  testWidgets(
    'Background maintenance events do not resume previews and foreground rechecks the connection',
    (tester) async {
      final core = await syncCore();
      final state = AppState(core);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await fixtures.open(tester, state);
      final before = core.statusCalls;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      core.connected = false;
      core.notice = '相机 Wi-Fi 连接已断开，请重新连接后继续。';
      core.events.add({'kind': 'cameraConnectionChanged'});
      await tester.pumpAndSettle();
      expect(core.statusCalls, before);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(core.statusCalls, before + 1);
      expect(find.text(core.notice), findsOneWidget);
      expect(core.pages, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );
  testWidgets(
    'Idle connection loss updates the visible Sync page without retrying or reconnecting',
    (tester) async {
      final core = await syncCore();
      final state = AppState(core);
      await fixtures.open(tester, state);
      core.connected = false;
      core.notice = '相机 Wi-Fi 连接已断开，请重新连接后继续。';
      core.events.add({'kind': 'cameraConnectionChanged'});
      await tester.pumpAndSettle();
      expect(find.text('未连接'), findsOneWidget);
      expect(find.text(core.notice), findsOneWidget);
      expect(core.pages, hasLength(1));
      expect(core.calls.where((c) => c.$1 == 'camera.connect'), isEmpty);
      expect(core.cancelled, isEmpty);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );
  testWidgets(
    'Camera photos load next page on scroll once and deduplicate handles',
    (tester) async {
      final core = await syncCore();
      final state = AppState(core);
      await fixtures.open(tester, state);
      expect(core.pages, hasLength(1));
      expect(find.text('读取更多照片'), findsNothing);
      final scroll = find.byKey(const PageStorageKey('sync-camera-photos'));
      await tester.drag(scroll, const Offset(0, -2400));
      await tester.pump();
      expect(core.pages, hasLength(2));
      expect(core.pages.last['offset'], 24);
      await tester.drag(scroll, const Offset(0, -400));
      await tester.pump();
      expect(core.pages, hasLength(2));
      core.next.complete(core.batch(24, 24, more: false, offset: 48));
      await fixtures.settleImages(tester);
      await tester.drag(scroll, const Offset(0, 1800));
      await fixtures.settleImages(tester);
      expect(find.text('47 张'), findsOneWidget);
      expect(core.pages, hasLength(2));
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Failed next page preserves loaded photos and waits for explicit retry',
    (tester) async {
      final core = (await syncCore())..failNext = true;
      final state = AppState(core);
      await fixtures.open(tester, state);
      final scroll = find.byKey(const PageStorageKey('sync-camera-photos'));
      await tester.drag(scroll, const Offset(0, -1400));
      await fixtures.settleImages(tester);
      expect(core.pages, hasLength(2));
      await tester.drag(scroll, const Offset(0, -400));
      await fixtures.settleImages(tester);
      expect(core.pages, hasLength(2));
      expect(find.text('重试加载'), findsOneWidget);
      core.failNext = false;
      core.next.complete(core.batch(25, 12, more: false, offset: 36));
      await tester.ensureVisible(find.text('重试加载'));
      await tester.tap(find.text('重试加载'));
      await fixtures.settleImages(tester);
      expect(core.pages, hasLength(3));
      await tester.drag(scroll, const Offset(0, 2000));
      await fixtures.settleImages(tester);
      expect(find.text('36 张'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Sync tool sheets close without replacing the grid or disconnecting the camera',
    (tester) async {
      final core = await syncCore();
      final state = AppState(core);
      await fixtures.open(tester, state);
      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载队列'));
      await tester.pumpAndSettle();
      expect(find.byType(CameraDownloadsPage), findsOneWidget);
      await tester.tap(find.byTooltip('关闭下载队列'));
      await tester.pumpAndSettle();
      expect(find.text('24+ 张'), findsOneWidget);
      expect(core.pages, hasLength(1));
      expect(core.cancelled, isEmpty);
      expect(core.calls.where((c) => c.$1 == 'camera.disconnect'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Sync floating tools reuse the receiving project when opening and closing the workbench',
    (tester) async {
      final core = await syncCore();
      core.shootingProjects.add({'id': 'shoot', 'name': '拍摄项目'});
      final state = SyncTestState(core)..signIn('shoot-owner');
      await fixtures.open(tester, state);
      final live = state.cameraLive
        ..owner = 'shoot-owner'
        ..projectId = 'shoot'
        ..projectName = '拍摄项目'
        ..session = 'z6-fixture'
        ..phase = CameraLivePhase.watching
        ..active = true;

      const entryKey = Key('sync-tool-workbench');
      expect(find.byKey(entryKey), findsNothing);
      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      final entry = find.byKey(entryKey);
      expect(entry.hitTestable(), findsOneWidget);
      expect(find.text('联机工作台').hitTestable(), findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();

      final workbench = find.byType(CameraLiveWorkbenchPage);
      expect(find.byType(CameraWorkbenchProjectsPage), findsOneWidget);
      expect(workbench, findsNothing);
      expect(core.openedProjects, isEmpty);
      await tester.tap(find.byKey(const ValueKey('workbench-project-shoot')));
      await tester.pumpAndSettle();
      expect(workbench, findsOneWidget);
      expect(
        tester.widget<CameraLiveWorkbenchPage>(workbench).live,
        same(live),
      );
      expect(core.openedProjects, [
        {'owner': 'shoot-owner', 'projectId': 'shoot'},
      ]);
      expect(core.listedProjects.single['owner'], 'shoot-owner');
      expect(find.text('正在接收'), findsOneWidget);
      expect(find.text('前往边拍边传'), findsNothing);

      await tester.tap(find.byTooltip('返回项目列表'));
      await tester.pumpAndSettle();
      expect(workbench, findsNothing);
      expect(find.byType(CameraWorkbenchProjectsPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('相机工具'), findsOneWidget);
      expect(live.active, isTrue);
      expect(core.calls.where((c) => c.$1.endsWith('live.start')), isEmpty);
      live.active = false;
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Sync workbench asks for a project even after selecting one in Live',
    (tester) async {
      final core = await syncCore();
      core.shootingProjects.addAll([
        {'id': 'first', 'name': '第一个项目'},
        {'id': 'second', 'name': '第二个项目'},
      ]);
      final state = SyncTestState(core)..signIn('shoot-owner');
      await fixtures.open(tester, state);
      await tester.tap(find.text('边拍边传').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('project-first')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第二个项目').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('project-second')), findsOneWidget);
      await tester.tap(find.text('相机照片').first);
      await tester.pumpAndSettle();

      core.connected = false;
      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sync-tool-workbench')));
      await tester.pumpAndSettle();
      expect(find.byType(CameraLiveWorkbenchPage), findsNothing);
      await tester.tap(find.byKey(const ValueKey('workbench-project-first')));
      await tester.pumpAndSettle();
      final page = tester.widget<CameraLiveWorkbenchPage>(
        find.byType(CameraLiveWorkbenchPage),
      );
      expect(page.projectId, 'first');
      expect(core.openedProjects.last['projectId'], 'first');
      expect(core.createdProjects, isEmpty);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Switching workbench projects requires confirmation and preserves the connection',
    (tester) async {
      final core = await syncCore();
      core.shootingProjects.addAll([
        {'id': 'shoot', 'name': '棚拍人像'},
        {'id': 'next-shoot', 'name': '秋日街拍'},
      ]);
      final state = SyncTestState(core)..signIn('shoot-owner');
      await fixtures.open(tester, state);
      final live = state.cameraLive
        ..owner = 'shoot-owner'
        ..projectId = 'shoot'
        ..projectName = '棚拍人像'
        ..session = 'z6-fixture'
        ..watchId = 'watch'
        ..token = 'lease'
        ..phase = CameraLivePhase.watching
        ..active = true;

      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sync-tool-workbench')));
      await tester.pumpAndSettle();
      final next = find.byKey(const ValueKey('workbench-project-next-shoot'));
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(find.text('切换拍摄项目？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(live.active, isTrue);
      expect(core.openedProjects, isEmpty);

      await tester.tap(next);
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换项目'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CameraLiveWorkbenchPage>(
              find.byType(CameraLiveWorkbenchPage),
            )
            .projectId,
        'next-shoot',
      );
      expect(
        core.calls
            .singleWhere((call) => call.$1 == 'project.live.stop')
            .$2['projectId'],
        'shoot',
      );
      expect(
        core.calls
            .singleWhere((call) => call.$1 == 'camera.live.stop')
            .$2['preserveConnection'],
        isNot(false),
      );
      expect(
        core.calls.where((call) => call.$1 == 'camera.disconnect'),
        isEmpty,
      );

      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Sync workbench opens an explicitly selected project without a camera',
    (tester) async {
      final core = (await syncCore())..connected = false;
      core.shootingProjects.add({'id': 'recent', 'name': '最近的拍摄项目'});
      final state = SyncTestState(core)..signIn('shoot-owner');
      final live = state.cameraLive
        ..owner = 'previous-owner'
        ..projectId = 'previous-owner-project';
      await fixtures.open(tester, state);

      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sync-tool-workbench')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workbench-project-recent')));
      await tester.pumpAndSettle();

      final workbench = find.byType(CameraLiveWorkbenchPage);
      expect(workbench, findsOneWidget);
      expect(
        tester.widget<CameraLiveWorkbenchPage>(workbench).live,
        same(live),
      );
      expect(core.listedProjects.single['owner'], 'shoot-owner');
      expect(core.openedProjects, [
        {'owner': 'shoot-owner', 'projectId': 'recent'},
      ]);
      expect(find.text('最近的拍摄项目'), findsOneWidget);
      expect(live.active, isFalse);

      await tester.tap(find.byKey(const Key('workbench-receive-action')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CameraPage>(find.byType(CameraPage)).configuration,
        isTrue,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(workbench, findsOneWidget);
      expect(live.active, isFalse);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets('Sync workbench creates the first project in place', (
    tester,
  ) async {
    final core = (await syncCore())..connected = false;
    final state = SyncTestState(core)..signIn('shoot-owner');
    await fixtures.open(tester, state);

    await tester.tap(find.byTooltip('相机工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sync-tool-workbench')));
    await tester.pumpAndSettle();

    expect(find.byType(CameraLiveWorkbenchPage), findsNothing);
    expect(core.createdProjects, isEmpty);
    await tester.tap(find.byKey(const Key('workbench-create-project')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('workbench-project-name')),
      '联机棚拍',
    );
    await tester.tap(find.byKey(const Key('workbench-project-submit')));
    await tester.pumpAndSettle();

    expect(find.byType(CameraLiveWorkbenchPage), findsOneWidget);
    expect(find.byType(ProjectPresetsPage), findsNothing);
    expect(core.createdProjects, [
      {'owner': 'shoot-owner', 'name': '联机棚拍'},
    ]);
    expect(core.openedProjects, [
      {'owner': 'shoot-owner', 'projectId': 'new-shoot'},
    ]);
    expect(find.text('联机棚拍'), findsOneWidget);
    expect(state.cameraLive.active, isFalse);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'Camera tools appear only on Sync and stay local when tabs switch',
    (tester) async {
      final core = await syncCore();
      final state = AppState(core)..ready = true;
      await tester.pumpWidget(HueviaApp(state: state));
      await tester.pumpAndSettle();
      expect(find.byType(SyncToolsDock), findsNothing);
      await tester.tap(find.text('同步').last);
      await fixtures.settleImages(tester);
      expect(find.byType(SyncToolsDock), findsOneWidget);
      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      for (final tab in ['预设', '相册', '设置']) {
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        expect(find.byType(SyncToolsDock), findsNothing);
      }
      expect(core.cancelled, isEmpty);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Dock remains usable on small phones with large text and reduced motion',
    (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.dark),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(375, 667),
              textScaler: TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomRight,
                child: SyncToolsDock(
                  onDownloads: () {},
                  onRemote: () {},
                  onSlots: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('相机工具'));
      await tester.pumpAndSettle();
      expect(find.text('遥控拍照'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
