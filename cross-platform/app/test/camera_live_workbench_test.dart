import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_live.dart';
import 'package:huevia/camera_live_workbench.dart';
import 'package:huevia/camera_workbench_layout.dart';
import 'package:huevia/client_pick_guard.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/client_pick_store.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/theme.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'editor_workspace_test.dart' show WorkspaceCore;

class _Core extends WorkspaceCore {
  _Core(super.directory) {
    schema = {
      'parameters': List.generate(
        17,
        (index) => {
          'index': index,
          'name': 'BRIGHTNESS',
          'label': index == 1 ? '曝光' : '参数$index',
          'min': -100,
          'max': 100,
        },
      ),
    };
  }

  final project = <Photo>[];
  final events = <(String, Json)>[];
  final savedDrafts = <String, Json>{};
  int reads = 0;
  Completer<void>? holdOpen;
  Completer<void>? holdVersion;
  final rendered = <String, Json>{};
  bool connected = true, supportsLive = true, sendQueue = true;
  String sessionId = 'session';
  AppFailure? pollFailure;
  Json previous = {};
  @override
  Stream<dynamic> get operationProgress =>
      StreamController<dynamic>(onCancel: () async {}).stream;

  List<Json> requests(String name) => [
    for (final event in events)
      if (event.$1 == name) event.$2,
  ];

  Photo photo(String name, {bool raw = false}) => Photo(
    source.copySync('${directory.path}/$name').path,
    name,
    {'width': 800, 'height': 600, if (raw) 'raw': true},
  );

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    events.add((operation, payload));
    switch (operation) {
      case 'camera.status':
        return {
          'connected': connected,
          'supportsLive': supportsLive,
          'cameraId': 'z6',
          'session': sessionId,
          'nikonSendQueue': sendQueue,
          'liveFormats': ['jpeg', 'raw', 'mixed'],
        };
      case 'version.open':
        if (holdVersion != null) await holdVersion!.future;
        return rendered[payload['id']] ?? {};
      case 'project.live.state':
        return previous;
      case 'camera.live.start':
        return {
          ...payload,
          'watchId': 'watch',
          'cursor': payload['cursor'] ?? {},
        };
      case 'camera.live.poll':
        if (pollFailure case final failure?) throw failure;
        return {};
      case 'project.live.start':
        return {...payload, 'token': 'token'};
      case 'project.open':
        expectSync(payload['projectId'], 'shoot');
        reads++;
        if (holdOpen != null) await holdOpen!.future;
        return {
          'name': '拍摄项目',
          'photos': [
            for (final photo in project.reversed) {'path': photo.path},
          ],
        };
      case 'draft.load':
        return {
          'sourceSha': 'a' * 64,
          'recipe': savedDrafts[payload['path']] ?? Recipe().data,
        };
      case 'draft.save':
        savedDrafts[payload['path'] as String] = object(payload['recipe']);
        return {'sourceSha': 'a' * 64, 'recipe': payload['recipe']};
      case 'editor.catalog':
        return {'status': 'ok', 'items': []};
      case 'local.describe':
        return {'regions': [], 'localData': '', 'sha256': 'empty'};
      case 'media.rawThumbnail':
        final folder = Directory('${directory.path}/raw-thumbnails')
          ..createSync(recursive: true);
        return {'path': source.copySync('${folder.path}/preview.jpg').path};
      case 'media.reviewPreview':
      case 'media.preview':
        return {
          'path': copy(),
          'width': 800,
          'height': 600,
          'geometryWidth': 800,
          'geometryHeight': 600,
        };
      default:
        return {};
    }
  }
}

class _Live extends CameraLive {
  _Live(super.state) : super(automatic: false);
  void showProgress(CameraLivePhase value, {int bytes = 0, int size = 0}) {
    phase = value;
    received = bytes;
    total = size;
    notifyListeners();
  }

  void announce(Photo photo) {
    completed++;
    latestPhoto = photo;
    notifyListeners();
  }
}

class _State extends AppState {
  _State(super.core);
  void addPhotos(List<Photo> additions) {
    photos = [...additions.reversed, ...photos];
    notifyListeners();
  }

  void replaceStars(Iterable<Photo> selected) {
    starredPhotos = {for (final photo in selected) photo.starKey};
    notifyListeners();
  }

  void switchAccount() {
    session = {
      'user': {'id': 'another-account'},
    };
    notifyListeners();
  }
}

void main() {
  Future<void> pumpCamera(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() ready, {
    int attempts = 20,
  }) async {
    for (var attempt = 0; attempt < attempts && !ready(); attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await pumpCamera(tester);
    }
  }

  Future<void> openPresetPanel(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('workbench-mode-0'));
    bool ready() =>
        button.evaluate().isNotEmpty &&
        tester.widget<TextButton>(button).onPressed != null;
    await waitUntil(tester, ready);
    expect(ready(), isTrue);
    await tester.tap(button);
    await pumpCamera(tester);
  }

  Future<(_Core, _State, _Live)> open(
    WidgetTester tester, {
    required Size size,
    Brightness brightness = Brightness.dark,
    double textScale = 1,
    bool preset = false,
    bool active = true,
    autoStart = true,
    String initialProjectName = '',
    bool fromProjectList = false,
    Map<String, Object> receivePreferences = const {},
    void Function(_Core core)? configure,
    Future<bool> Function(_Core core)? connect,
    Future<void> Function(_Live live)? prepareLive,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previousPreferences = SharedPreferencesAsyncPlatform.instance;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData(receivePreferences);
    addTearDown(() {
      SharedPreferencesAsyncPlatform.instance = previousPreferences;
    });
    const events = MethodChannel('cc.huevia/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(events, null));
    final folder = Directory.systemTemp.createTempSync('huevia-workbench-');
    final core = _Core(folder);
    configure?.call(core);
    final state = _State(core);
    final live = _Live(state)
      ..projectId = 'shoot'
      ..phase = active ? CameraLivePhase.watching : CameraLivePhase.idle
      ..active = active;
    addTearDown(() async {
      await live.stop();
      live.dispose();
      state.dispose();
      tester.binding.imageCache.clear();
      tester.binding.imageCache.clearLiveImages();
      expect(
        folder.parent.absolute.path.toLowerCase(),
        Directory.systemTemp.absolute.path.toLowerCase(),
      );
      try {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
      } on FileSystemException catch (failure) {
        // Windows can briefly keep a retired preview open for decoding.
        if (!Platform.isWindows || failure.osError?.errorCode != 32) rethrow;
      }
    });
    await prepareLive?.call(live);
    if (preset) {
      final photo = core.photo('existing.jpg');
      core.project.add(photo);
      state.addPhotos([photo]);
      core.savedDrafts[photo.path] = {
        ...Recipe().data,
        'presetId': 'a' * 64,
        'presetName': '已有预设',
        'strength': 60,
      };
    }
    final workbench = CameraLiveWorkbenchPage(
      state: state,
      live: live,
      projectId: 'shoot',
      initialProjectName: initialProjectName,
      autoStart: autoStart,
      onConnect: connect == null ? null : () => connect(core),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: fromProjectList ? const Scaffold(body: Text('项目列表')) : workbench,
        initialRoute: fromProjectList ? '/workbench' : null,
        routes: {if (fromProjectList) '/workbench': (_) => workbench},
      ),
    );
    await pumpCamera(tester);
    return (core, state, live);
  }

  Photo current(WidgetTester tester) =>
      tester.widget<EditorPage>(find.byType(EditorPage)).photo;

  ScrollPosition filmstripPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(
          of: find.byKey(const Key('workbench-filmstrip')),
          matching: find.byType(Scrollable),
        ),
      )
      .position;

  Finder key(String name) => find.byKey(ValueKey(name));
  Future<void> hit(WidgetTester tester, String id) async {
    await tester.tap(key(id).hitTestable());
    await pumpCamera(tester);
  }

  Future<void> pin(WidgetTester tester, String digits) async {
    for (final d in digits.split('')) {
      await tester.tap(key('client-pin-$d').hitTestable());
      await tester.pump();
    }
    await pumpCamera(tester);
  }

  Future<void> enterClient(WidgetTester tester) async {
    await hit(tester, 'workbench-client-picks');
    await waitUntil(tester, () => key('client-pin-1').evaluate().isNotEmpty);
    await pin(tester, '58725872');
    await waitUntil(tester, () => key('client-review').evaluate().isNotEmpty);
    expect(key('client-review'), findsOneWidget);
    expect(find.byType(EditorPage), findsNothing);
    expect(key('workbench-receive-action'), findsNothing);
  }

  testWidgets(
    'customer handoff receives, holds, compares and returns only confirmed local picks',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(1194, 834),
        brightness: Brightness.light,
        fromProjectList: true,
      );
      final photos = [for (int i = 1; i <= 4; i++) core.photo('DSC_083$i.JPG')];
      final outside = core.photo('outside.jpg');
      core.project.addAll(photos);
      state.addPhotos([...photos, outside]);
      state.replaceStars([photos.first]);
      live.announce(photos.last);
      await waitUntil(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      await enterClient(tester);
      expect(find.text('DSC_0834.JPG'), findsOneWidget);
      expect(ClientPickGuard.of(state).active, isTrue);
      expect(key('client-shot-${outside.path}'), findsNothing);
      expect(live.active, isTrue);
      final eventStart = core.events.length;

      void receive(Photo p) {
        core.project.add(p);
        state.addPhotos([p]);
        live.announce(p);
      }

      final fifth = core.photo('DSC_0835.JPG');
      receive(fifth);
      await waitUntil(
        tester,
        () => find.text(fifth.name).evaluate().isNotEmpty,
      );
      expect(find.text(fifth.name), findsOneWidget);
      await hit(tester, 'client-shot-${photos[1].path}');
      await hit(tester, 'client-picked');
      final sixth = core.photo('DSC_0836.JPG');
      receive(sixth);
      await waitUntil(
        tester,
        () => key('client-new-photos').evaluate().isNotEmpty,
      );
      expect(find.text(photos[1].name), findsOneWidget);
      await hit(tester, 'client-new-photos');
      expect(find.text(sixth.name), findsOneWidget);
      await hit(tester, 'client-pending');
      await hit(tester, 'client-compare');
      await hit(tester, 'client-compare-4');
      await hit(tester, 'client-pick-mark-picked-0');
      await hit(tester, 'client-compare-end');
      await hit(tester, 'client-filter');
      await hit(tester, 'client-filter-picked');
      expect(key('client-shot-${photos[1].path}'), findsOneWidget);
      expect(key('client-shot-${photos[2].path}'), findsOneWidget);
      expect(key('client-shot-${photos[0].path}'), findsNothing);
      await hit(tester, 'client-review');
      await hit(tester, 'client-review-image-${photos[2].path}');
      await hit(tester, 'client-review-toggle-${photos[2].path}');
      await hit(tester, 'client-review-back');
      expect(find.text('确认 1 张'), findsOneWidget);
      await hit(tester, 'client-confirm');
      await waitUntil(
        tester,
        () => key('client-return').evaluate().isNotEmpty,
        attempts: 100,
      );
      expect(find.text('已确认 1 张照片'), findsOneWidget);
      final stored = await tester.runAsync(
        () => ClientPickStore(
          root: core.root,
          owner: '',
          projectId: 'shoot',
        ).read(),
      );
      expect(stored!.confirmed, {photos[1].starKey});
      expect(stored.marks, {
        photos[1].starKey: ClientMark.picked,
        sixth.starKey: ClientMark.pending,
      });
      await hit(tester, 'client-return');
      await pin(tester, '1234');
      expect(find.text('密码不正确，请重试'), findsOneWidget);
      expect(ClientPickGuard.of(state).active, isTrue);
      expect(key('workbench-receive-action'), findsNothing);
      expect(
        core.events
            .skip(eventStart)
            .where(
              (e) =>
                  e.$1.startsWith('camera.') ||
                  e.$1.startsWith('cloud.') ||
                  e.$1 == 'photo.star',
            ),
        isEmpty,
      );
      await pin(tester, '5872');
      await waitUntil(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      expect(current(tester).path, photos[1].path);
      expect(ClientPickGuard.of(state).active, isFalse);
      expect(state.starredPhotos, {photos.first.starKey});
      expect(live.active, isTrue);
      await hit(tester, 'workbench-filmstrip-filter');
      await hit(tester, 'workbench-filmstrip-filter-pending');
      expect(current(tester).path, sixth.path);
      await tester.pumpWidget(const SizedBox());
      await pumpCamera(tester);
    },
  );

  testWidgets(
    'customer project keeps receiving while locked and switching accounts removes its photos',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(834, 1194),
        fromProjectList: true,
      );
      await enterClient(tester);
      expect(find.text('本次拍摄还没有照片'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await pumpCamera(tester);
      expect(find.text('返回摄影师工作台'), findsOneWidget);
      expect(find.text('项目列表'), findsNothing);
      final p = core.photo('first.jpg');
      core.project.add(p);
      state.addPhotos([p]);
      live.announce(p);
      await waitUntil(
        tester,
        () => key('client-shot-${p.path}').evaluate().isNotEmpty,
      );
      await hit(tester, 'client-pin-cancel');
      expect(find.text(p.name), findsOneWidget);
      await hit(tester, 'client-picked');
      await hit(tester, 'client-review');
      core.activationPermit = (_, _) => false;
      state.replaceStars([]);
      await pumpCamera(tester);
      expect(key('client-confirm'), findsNothing);
      expect(find.text('请摄影师返回工作台查看使用权限'), findsOneWidget);
      core.activationPermit = null;
      state.replaceStars([]);
      await pumpCamera(tester);
      expect(key('client-confirm'), findsOneWidget);
      state.switchAccount();
      await pumpCamera(tester);
      expect(ClientPickGuard.of(state).active, isFalse);
      expect(find.text('账号已改变，请重新打开拍摄项目。'), findsOneWidget);
      expect(key('client-review'), findsNothing);
      expect(key('client-confirm'), findsNothing);
      expect(find.text(p.name), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'customer mode restores a reopened project without mixing photographer stars or changing drafts',
    (tester) async {
      late Photo a, b;
      late ClientPickStore store;
      final (core, state, _) = await open(
        tester,
        size: const Size(1024, 768),
        autoStart: false,
        active: false,
        prepareLive: (live) async {
          final core = live.state.core as _Core;
          a = core.photo('a.jpg');
          b = core.photo('b.jpg');
          core.project.addAll([a, b]);
          (live.state as _State).addPhotos([a, b]);
          store = ClientPickStore(
            root: core.root,
            owner: '',
            projectId: 'shoot',
          );
          await tester.runAsync(
            () => store.write(
              ClientPickRecord(
                marks: {b.starKey: ClientMark.picked},
                confirmed: {a.starKey},
                confirmedAt: DateTime.now(),
              ),
            ),
          );
        },
      );
      await waitUntil(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      await enterClient(tester);
      await hit(tester, 'client-count-picked');
      expect(find.text('b.jpg'), findsOneWidget);
      expect(key('client-shot-${a.path}'), findsNothing);
      await hit(tester, 'client-handoff');
      await pin(tester, '5872');
      await waitUntil(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      expect(current(tester).path, a.path);
      expect(state.starredPhotos, isEmpty);
      expect((await tester.runAsync(store.read))!.confirmed, {a.starKey});
      expect(core.requests('camera.live.start'), isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'customer confirmation keeps both files of a RAW and JPEG pair across the format tabs',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(1194, 834),
      );
      final jpg = core.photo('DSC_0173.JPG');
      final raw = core.photo('DSC_0173.NEF', raw: true);
      core.project.addAll([jpg, raw]);
      state.addPhotos([jpg, raw]);
      live.announce(raw);
      await waitUntil(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      await enterClient(tester);
      await hit(tester, 'client-picked');
      await hit(tester, 'client-shot-${jpg.path}');
      await hit(tester, 'client-picked');
      await hit(tester, 'client-review');
      expect(find.text('0173 RAW'), findsOneWidget);
      expect(find.text('确认 2 张'), findsOneWidget);
      await hit(tester, 'client-confirm');
      await waitUntil(
        tester,
        () => key('client-return').evaluate().isNotEmpty,
        attempts: 100,
      );
      await hit(tester, 'client-return');
      await pin(tester, '5872');
      expect(find.textContaining('JPEG 1 张、RAW 1 张'), findsOneWidget);
      expect(current(tester).path, jpg.path);
      await hit(tester, 'workbench-format-raw');
      await waitUntil(tester, () => current(tester).path == raw.path);
      expect(current(tester).path, raw.path);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'customer mark stays on the touched shot when the next photo arrives during a tap',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(1194, 834),
        preset: true,
      );
      await enterClient(tester);
      final shot = core.project.single;
      final gesture = await tester.startGesture(
        tester.getCenter(key('client-picked')),
      );
      final next = core.photo('later.jpg');
      core.project.add(next);
      state.addPhotos([next]);
      live.announce(next);
      await waitUntil(
        tester,
        () => key('client-new-photos').evaluate().isNotEmpty,
      );
      await gesture.up();
      await pumpCamera(tester);
      expect(find.text(shot.name), findsOneWidget);
      await hit(tester, 'client-review');
      expect(key('client-review-image-${shot.path}'), findsOneWidget);
      expect(key('client-review-image-${next.path}'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'customer confirmation must finish the local write before showing success and can retry',
    (tester) async {
      final (core, _, _) = await open(
        tester,
        size: const Size(1194, 834),
        preset: true,
      );
      await enterClient(tester);
      final blocked = File('${core.root}/client-picks')
        ..createSync(exclusive: true);
      await hit(tester, 'client-picked');
      await hit(tester, 'client-review');
      await hit(tester, 'client-confirm');
      final failure = find.text('未能保存选片，请检查本机空间后重试。');
      await waitUntil(
        tester,
        () => failure.evaluate().isNotEmpty,
        attempts: 80,
      );
      expect(failure, findsOneWidget);
      expect(key('client-return'), findsNothing);
      expect(blocked.lengthSync(), 0);
      blocked.deleteSync();
      await hit(tester, 'client-confirm');
      await waitUntil(
        tester,
        () => key('client-return').evaluate().isNotEmpty,
        attempts: 80,
      );
      expect(key('client-return'), findsOneWidget);
      final saved = await tester.runAsync(
        () => ClientPickStore(
          root: core.root,
          owner: '',
          projectId: 'shoot',
        ).read(),
      );
      expect(saved!.confirmed, {core.project.single.starKey});
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'customer layout, zoom, photo hold and follow across tablet rotation and phone sizes',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(1280, 800),
        preset: true,
        brightness: Brightness.light,
      );
      final more = List.generate(16, (i) => core.photo('frame-$i.jpg'));
      core.project.addAll(more);
      state.addPhotos(more);
      live.announce(more.last);
      await waitUntil(
        tester,
        () =>
            find.byType(EditorPage).evaluate().isNotEmpty &&
            current(tester).path == more.last.path,
      );
      await enterClient(tester);
      await tester.drag(key('client-filmstrip'), const Offset(0, 450));
      await pumpCamera(tester);
      expect(find.text('恢复跟随'), findsOneWidget);
      await hit(tester, 'client-follow');
      expect(
        key('client-shot-${more.last.path}').hitTestable(),
        findsOneWidget,
      );
      await hit(tester, 'client-zoom');
      final added = core.photo('next.jpg');
      core.project.add(added);
      state.addPhotos([added]);
      live.announce(added);
      await waitUntil(
        tester,
        () => key('client-new-photos').evaluate().isNotEmpty,
      );
      expect(find.text(more.last.name), findsOneWidget);
      await hit(tester, 'client-zoom');
      await hit(tester, 'client-new-photos');
      await hit(tester, 'client-picked');
      await hit(tester, 'client-compare');
      await hit(tester, 'client-compare-2');
      for (final size in [
        const Size(800, 1280),
        const Size(390, 844),
        const Size(844, 390),
        const Size(320, 568),
        const Size(1024, 768),
      ]) {
        tester.view.physicalSize = size;
        await pumpCamera(tester);
        expect(tester.takeException(), isNull);
        expect(key('client-pick-photo-1'), findsOneWidget);
        expect(key('client-review').hitTestable(), findsOneWidget);
      }
      await hit(tester, 'client-compare-end');
      await hit(tester, 'client-fullscreen');
      expect(key('client-filmstrip'), findsNothing);
      await tester.binding.handlePopRoute();
      await pumpCamera(tester);
      expect(key('client-filmstrip'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'filmstrip star filtering preserves chronology and a visible selection',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(960, 600),
        active: false,
        autoStart: false,
      );
      final first = core.photo('DSC_831.jpg');
      final middle = core.photo('DSC_832.jpg');
      final last = core.photo('DSC_833.jpg');
      final unstarredRaw = core.photo('DSC_832.nef', raw: true);
      final raw = core.photo('DSC_833.nef', raw: true);
      final photos = [first, middle, last, unstarredRaw, raw];
      core.project.addAll(photos);
      state.replaceStars([first, last, raw]);
      state.addPhotos(photos);
      live.announce(raw);

      Finder tile(Photo photo) =>
          find.byKey(ValueKey('workbench-shot-${photo.path}'));
      await waitUntil(tester, () => tile(last).evaluate().isNotEmpty);
      expect(tile(middle), findsOneWidget);
      expect(tile(raw), findsNothing);
      await tester.tap(tile(first).hitTestable());
      await waitUntil(tester, () => current(tester).path == first.path);
      expect(current(tester).path, first.path);

      final filter = find.byKey(const Key('workbench-filmstrip-filter'));
      await tester.tap(filter);
      await pumpCamera(tester);
      final all = find.byKey(const Key('workbench-filmstrip-filter-all'));
      final starred = find.byKey(
        const Key('workbench-filmstrip-filter-starred'),
      );
      expect(all, findsOneWidget);
      expect(starred, findsOneWidget);
      await tester.tap(starred);
      await waitUntil(tester, () => tile(middle).evaluate().isEmpty);

      expect(tile(first), findsOneWidget);
      expect(tile(middle), findsNothing);
      expect(tile(last), findsOneWidget);
      expect(tile(raw), findsNothing);
      expect(current(tester).path, first.path);
      expect(
        tester.getTopLeft(tile(first)).dy,
        lessThan(tester.getTopLeft(tile(last)).dy),
      );

      final rawFormat = find.byKey(const Key('workbench-format-raw'));
      await tester.tap(rawFormat);
      await waitUntil(tester, () => tile(raw).evaluate().isNotEmpty);
      expect(tile(first), findsNothing);
      expect(tile(unstarredRaw), findsNothing);
      expect(current(tester).path, raw.path);

      await tester.tap(filter);
      await pumpCamera(tester);
      await tester.tap(all);
      await waitUntil(tester, () => tile(unstarredRaw).evaluate().isNotEmpty);
      expect(tile(unstarredRaw), findsOneWidget);
      expect(tile(raw), findsOneWidget);
      expect(current(tester).path, raw.path);

      await tester.tap(filter);
      await pumpCamera(tester);
      await tester.tap(starred);
      await waitUntil(tester, () => tile(unstarredRaw).evaluate().isEmpty);
      state.replaceStars([first, last]);
      final empty = find.text('还没有星标照片');
      await waitUntil(tester, () => empty.evaluate().isNotEmpty);
      expect(empty, findsOneWidget);
      expect(tile(raw), findsNothing);
      await tester.tap(filter);
      await pumpCamera(tester);
      await tester.tap(all);
      await waitUntil(tester, () => tile(unstarredRaw).evaluate().isNotEmpty);
      expect(tile(raw), findsOneWidget);
      expect(core.requests('camera.live.start'), isEmpty);
      expect(core.requests('camera.download'), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('workbench receive format selects the actual transfer format', (
    tester,
  ) async {
    final (core, _, live) = await open(
      tester,
      size: const Size(375, 760),
      textScale: 1.5,
      active: false,
      autoStart: false,
      configure: (core) => core.sendQueue = false,
    );
    final format = find.byKey(const Key('workbench-receive-format'));
    await waitUntil(tester, () => format.hitTestable().evaluate().isNotEmpty);
    expect(format, findsOneWidget);
    await tester.tap(format);
    await pumpCamera(tester);
    final raw = find.byKey(const Key('workbench-receive-format-raw'));
    expect(
      find.byKey(const Key('workbench-receive-format-jpeg')),
      findsOneWidget,
    );
    expect(raw, findsOneWidget);
    expect(
      find.byKey(const Key('workbench-receive-format-mixed')),
      findsOneWidget,
    );
    await tester.tap(raw);
    await pumpCamera(tester);
    expect(await live.loadWorkbenchReceiveFormat(), CameraLiveFormat.raw);
    final start = find.byKey(const Key('workbench-receive-action'));
    await tester.tap(start);
    await waitUntil(
      tester,
      () => core.requests('camera.live.start').isNotEmpty,
    );
    expect(core.requests('camera.live.start').single['format'], 'raw');
    expect(live.receptionFormat, CameraLiveFormat.raw);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'workbench camera send queue follows the body despite RAW preference',
    (tester) async {
      final (core, _, live) = await open(
        tester,
        size: const Size(960, 600),
        active: false,
        autoStart: false,
        receivePreferences: const {'camera.workbench.receiveFormat': 'raw'},
      );
      final bodyFormat = find.byKey(
        const Key('workbench-receive-format-camera'),
      );
      await waitUntil(tester, () => bodyFormat.evaluate().isNotEmpty);
      expect(bodyFormat, findsOneWidget);
      expect(find.byKey(const Key('workbench-receive-format')), findsNothing);
      await tester.tap(find.byKey(const Key('workbench-receive-action')));
      await waitUntil(
        tester,
        () => core.requests('camera.live.start').isNotEmpty,
      );
      final watch = core.requests('camera.live.start').single;
      expect(watch['format'], 'mixed');
      expect(watch['queueScope'], 'newPhotos');
      expect(live.receptionFormat, CameraLiveFormat.mixed);
      expect(await live.loadWorkbenchReceiveFormat(), CameraLiveFormat.raw);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'puts the filmstrip below the portrait viewer and beside the landscape viewer',
    (tester) async {
      await open(tester, size: const Size(390, 780), preset: true);
      final viewer = find.byKey(const Key('workbench-viewer'));
      final filmstrip = find.byKey(const Key('workbench-filmstrip'));
      final adjust = find.byKey(const ValueKey('workbench-mode-1'));
      final exposure = find.byKey(
        const ValueKey('workbench-adjustment-slider-1-true'),
      );

      expect(filmstripPosition(tester).axis, Axis.horizontal);
      expect(
        tester.getRect(viewer).bottom,
        lessThanOrEqualTo(tester.getRect(filmstrip).top),
      );
      expect(exposure, findsNothing);
      await tester.tap(adjust);
      await pumpCamera(tester);
      expect(exposure, findsOneWidget);
      expect(viewer, findsOneWidget);
      await tester.tap(adjust);
      await pumpCamera(tester);
      expect(exposure, findsNothing);

      tester.view.physicalSize = const Size(840, 430);
      await pumpCamera(tester);
      expect(filmstripPosition(tester).axis, Axis.vertical);
      final export = find.byKey(const Key('workbench-overlay-export'));
      expect(
        tester.getRect(export).right,
        greaterThan(tester.view.physicalSize.width - 20),
      );
      expect(
        tester.getRect(filmstrip).right,
        lessThanOrEqualTo(tester.getRect(viewer).left),
      );
      expect(exposure, findsNothing);
      await tester.tap(adjust);
      await pumpCamera(tester);
      expect(exposure, findsOneWidget);
      expect(
        tester.getRect(filmstrip).right,
        lessThanOrEqualTo(tester.getRect(viewer).left),
      );
      expect(current(tester).name, 'existing.jpg');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('moves the original comparison divider across the same shot', (
    tester,
  ) async {
    final (core, _, _) = await open(
      tester,
      size: const Size(840, 430),
      preset: true,
    );
    final compare = find.byKey(const Key('workbench-compare'));
    final divider = find.byKey(const Key('compare-divider'));
    expect(divider, findsNothing);
    bool canCompare() => tester.widget<TextButton>(compare).onPressed != null;
    await waitUntil(tester, canCompare);
    expect(
      canCompare(),
      isTrue,
      reason: core.events.map((call) => call.$1).join(', '),
    );
    await tester.tap(compare);
    await waitUntil(tester, () => divider.evaluate().isNotEmpty);
    expect(divider, findsOneWidget);
    final before = tester.getCenter(divider);
    await tester.dragFrom(before, const Offset(48, 0));
    await pumpCamera(tester);
    expect(tester.getCenter(divider).dx, greaterThan(before.dx));
    expect(current(tester).name, 'existing.jpg');
    await tester.tap(compare);
    await pumpCamera(tester);
    expect(divider, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (brightness, size) in [
    (Brightness.light, const Size(390, 780)),
    (Brightness.dark, const Size(844, 390)),
  ]) {
    testWidgets(
      'workbench section bar masks scrolling tools in $brightness at $size',
      (tester) async {
        await open(
          tester,
          size: size,
          brightness: brightness,
          textScale: 1.6,
          preset: true,
        );
        await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
        await pumpCamera(tester);

        final bar = find.byKey(const Key('workbench-adjustment-section-bar'));
        final viewport = find.byKey(const Key('workbench-adjustment-viewport'));
        final headerScroll = find.descendant(
          of: bar,
          matching: find.byType(SingleChildScrollView),
        );
        final list = find.descendant(
          of: viewport,
          matching: find.byType(SingleChildScrollView),
        );
        final box = tester.widget<ColoredBox>(bar);
        final theme = Theme.of(tester.element(bar));
        expect(theme.brightness, brightness);
        expect(box.color, theme.colorScheme.surface);
        expect(box.color.a, 1);
        expect(
          tester.widget<SingleChildScrollView>(headerScroll).clipBehavior,
          Clip.hardEdge,
        );
        expect(tester.widget<ClipRect>(viewport).clipBehavior, Clip.hardEdge);

        final barRect = tester.getRect(bar);
        final listRect = tester.getRect(list);
        expect(listRect.top, greaterThanOrEqualTo(barRect.bottom));
        final listScroll = find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        );
        await tester.dragFrom(
          Offset(listRect.left + 8, listRect.bottom - 20),
          const Offset(0, -160),
        );
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(listScroll).position.pixels,
          greaterThan(0),
        );
        expect(tester.getRect(bar), barRect);

        final advanced = find.byKey(
          const ValueKey('workbench-adjustment-section-3'),
        );
        await tester.ensureVisible(advanced);
        expect(advanced.hitTestable(), findsOneWidget);
        await tester.tap(advanced);
        await pumpCamera(tester);
        final curve = find.text('曲线');
        final curveInk = Material.of(tester.element(curve));
        expect(curveInk, isNot(same(Material.of(tester.element(bar)))));
        final scrollMaterial = find.byKey(
          const Key('workbench-adjustment-scroll-surface'),
        );
        expect(
          find.descendant(of: scrollMaterial, matching: curve),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'shows the selected project title during opening, when empty and when shooting',
    (tester) async {
      final gate = Completer<void>();
      final (core, state, live) = await open(
        tester,
        size: const Size(360, 760),
        initialProjectName: '列表里的项目',
        fromProjectList: true,
        configure: (core) => core.holdOpen = gate,
      );
      final title = find.byKey(const Key('workbench-project-title'));
      expect(tester.widget<Text>(title).data, '列表里的项目');
      expect(find.byTooltip('返回项目列表'), findsOneWidget);
      gate.complete();
      await pumpCamera(tester);
      expect(tester.widget<Text>(title).data, '拍摄项目');
      final export = find.byKey(const Key('workbench-overlay-export'));
      expect(tester.widget<FilledButton>(export).onPressed, isNull);
      final photo = core.photo('DSC_043.jpg');
      core.project.add(photo);
      state.addPhotos([photo]);
      live.announce(photo);
      await pumpCamera(tester);
      expect(current(tester).path, photo.path);
      expect(tester.widget<Text>(title).data, '拍摄项目');
      expect(find.byTooltip('返回项目列表'), findsOneWidget);
      await waitUntil(
        tester,
        () => tester.widget<FilledButton>(export).onPressed != null,
      );
      expect(tester.widget<FilledButton>(export).onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
      await pumpCamera(tester);
      final exposure = tester.widget<Slider>(
        find.byKey(const ValueKey('workbench-adjustment-slider-1-true')),
      );
      exposure.onChangeStart!(exposure.value);
      exposure.onChanged!(21);
      exposure.onChangeEnd!(21);
      await tester.tap(find.byTooltip('返回项目列表'));
      await pumpCamera(tester);
      expect(find.text('项目列表'), findsOneWidget);
      expect(core.savedDrafts[photo.path]?['values'][1], 21);
      expect(live.active, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'shows compact transfer progress and counts only committed files',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(360, 780),
        textScale: 1.3,
      );
      final action = find.byKey(const Key('workbench-receive-action'));
      final restingHeight = tester.getSize(action).height;
      live.showProgress(CameraLivePhase.receiving, bytes: 55, size: 100);
      await tester.pump();
      final bar = find.byKey(const Key('workbench-receive-progress'));
      expect(tester.widget<LinearProgressIndicator>(bar).value, 0.55);
      expect(find.text('接收 55%'), findsOneWidget);
      expect(find.text('已收 0 个文件'), findsOneWidget);
      expect(tester.getSize(action).height, restingHeight);
      live.showProgress(CameraLivePhase.importing, bytes: 100, size: 100);
      await tester.pump();
      expect(bar, findsNothing);
      expect(find.text('正在保存'), findsOneWidget);
      expect(find.text('已收 1 个文件'), findsNothing);
      final photo = core.photo('saved.jpg');
      core.project.add(photo);
      state.addPhotos([photo]);
      live.announce(photo);
      await pumpCamera(tester);
      expect(find.text('已收 1 个文件'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'shows one format at a time and reuses the selected RAW thumbnail',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(960, 600),
      );
      final jpeg = core.photo('DSC_001.jpg');
      final raw = core.photo('DSC_001.nef', raw: true);
      core.project.addAll([jpeg, raw]);
      state.addPhotos([jpeg, raw]);
      live.announce(jpeg);
      live.announce(raw);
      await pumpCamera(tester);
      final jpegTile = find.byKey(ValueKey('workbench-shot-${jpeg.path}'));
      final rawTile = find.byKey(ValueKey('workbench-shot-${raw.path}'));
      expect(jpegTile, findsOneWidget);
      expect(rawTile, findsNothing);
      expect(current(tester).path, jpeg.path);
      expect(core.requests('media.rawThumbnail'), isEmpty);

      Future<void> selectFormat(String value) async {
        await tester.tap(find.byKey(ValueKey('workbench-format-$value')));
        await pumpCamera(tester);
      }

      await selectFormat('raw');
      expect(jpegTile, findsNothing);
      expect(rawTile, findsOneWidget);
      expect(current(tester).path, raw.path);
      expect(
        tester
            .widget<EditorPage>(find.byType(EditorPage))
            .workbench
            ?.initialPreview,
        isNotNull,
      );
      await waitUntil(
        tester,
        () => core.requests('media.rawThumbnail').isNotEmpty,
      );
      expect(core.requests('media.rawThumbnail'), hasLength(1));
      await selectFormat('jpeg');
      expect(current(tester).path, jpeg.path);
      expect(rawTile, findsNothing);
      await selectFormat('raw');
      expect(current(tester).path, raw.path);
      expect(core.requests('media.rawThumbnail'), hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a connected workbench starts fresh, reuses reception on return and stops explicitly',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(390, 800),
        active: false,
      );
      expect(find.text('正在接收'), findsOneWidget);
      final watch = core.requests('camera.live.start').single;
      expect(watch['queueScope'], 'newPhotos');
      expect(watch.containsKey('cursor'), isFalse);
      expect(core.requests('project.live.start').single['mode'], 'fresh');
      await tester.pumpWidget(const SizedBox());
      expect(live.active, isTrue);
      expect(core.requests('camera.live.stop'), isEmpty);
      await tester.pumpWidget(
        MaterialApp(
          home: CameraLiveWorkbenchPage(
            state: state,
            live: live,
            projectId: 'shoot',
          ),
        ),
      );
      await pumpCamera(tester);
      expect(core.requests('camera.live.start'), hasLength(1));
      final action = find.byKey(const Key('workbench-receive-action'));
      expect(tester.widget<OutlinedButton>(action).onPressed, isNotNull);
      expect(find.text('停止接收'), findsOneWidget);
      await tester.tap(action);
      await pumpCamera(tester);
      expect(
        live.active,
        isFalse,
        reason:
            '${live.phase} ${core.events.map((event) => event.$1).join(', ')}',
      );
      expect(core.requests('camera.live.stop').single['watchId'], 'watch');
      expect(core.requests('camera.disconnect'), isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'workbench only-new recovery stops the stale request and rearms a new-only watch',
    (tester) async {
      final (core, _, live) = await open(
        tester,
        size: const Size(960, 600),
        active: false,
        autoStart: false,
        configure: (core) => core.pollFailure = const AppFailure(
          '相机还有开拍前标记的待发送照片。请停止接收，在机身取消旧照片的发送标记后再开始，或选择「接收机身待发送」。',
        ),
      );
      await live.startForWorkbench('shoot', '拍摄项目');
      expect(live.active, isTrue, reason: live.error);
      await live.pollOnce();
      await pumpCamera(tester);

      expect(live.cameraQueueIssue?.reason, CameraLiveQueueBlock.oldPhoto);
      expect(find.text('旧发送标记待清除'), findsOneWidget);
      expect(find.text('接收需确认'), findsNothing);
      final action = find.byKey(const Key('workbench-receive-action'));
      await waitUntil(
        tester,
        () => tester.widget<OutlinedButton>(action).onPressed != null,
      );
      expect(tester.widget<OutlinedButton>(action).onPressed, isNotNull);
      expect(
        find.descendant(of: action, matching: find.text('恢复接收')),
        findsOneWidget,
      );
      await tester.tap(action);
      await pumpCamera(tester);

      expect(find.text('继续接收新照片'), findsOneWidget);
      expect(find.textContaining('取消全部选择？'), findsOneWidget);
      expect(find.text('接收待发送照片'), findsNothing);
      expect(live.active, isFalse);
      expect(core.requests('camera.live.stop'), hasLength(1));
      core.pollFailure = null;
      await tester.tap(find.text('已处理，继续接收'));
      await waitUntil(
        tester,
        () => core.requests('camera.live.start').length == 2,
      );
      expect(
        core.requests('camera.live.start').map((row) => row['queueScope']),
        ['newPhotos', 'newPhotos'],
      );
      expect(core.requests('camera.live.poll'), hasLength(1));
      expect(core.requests('camera.download'), isEmpty);
      expect(core.requests('camera.live.ack'), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'offline project opens immediately and connects or retries in place',
    (tester) async {
      var connections = 0;
      final (core, _, live) = await open(
        tester,
        size: const Size(960, 600),
        active: false,
        preset: true,
        configure: (core) => core.connected = false,
        connect: (core) async {
          connections++;
          if (connections == 1) return false;
          core.connected = true;
          core.supportsLive = false;
          return true;
        },
      );
      expect(current(tester).name, 'existing.jpg');
      expect(connections, 0);
      final action = find.byKey(const Key('workbench-receive-action'));
      expect(find.text('连接相机'), findsOneWidget);
      await tester.tap(action);
      await pumpCamera(tester);
      expect(find.text('连接相机'), findsOneWidget);
      expect(core.requests('camera.live.start'), isEmpty);
      await tester.tap(action);
      await pumpCamera(tester);
      expect(find.text('重试接收'), findsOneWidget);
      core.supportsLive = true;
      await tester.tap(action);
      await pumpCamera(tester);
      expect(connections, 2);
      expect(core.requests('camera.live.start'), hasLength(1));
      expect(live.active, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'an empty session opens the connector and waits for a confirmed session',
    (tester) async {
      var attempts = 0;
      final (core, _, _) = await open(
        tester,
        size: const Size(390, 800),
        active: false,
        configure: (core) => core.sessionId = '',
        connect: (core) async {
          if (++attempts == 2) core.sessionId = 'verified-session';
          return true;
        },
      );
      final action = find.byKey(const Key('workbench-receive-action'));
      expect(find.text('连接相机'), findsOneWidget);
      await tester.tap(action);
      await pumpCamera(tester);
      expect(core.requests('camera.live.start'), isEmpty);
      expect(find.text('连接相机'), findsOneWidget);
      await tester.tap(action);
      await pumpCamera(tester);
      expect(
        core.requests('camera.live.start').single['session'],
        'verified-session',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'workbench only-new recovery replaces a legacy full queue baseline',
    (tester) async {
      final cursor = {'queueScope': 'cameraQueue', 'lastObject': 27};
      final (core, _, live) = await open(
        tester,
        size: const Size(390, 800),
        active: false,
        autoStart: false,
        configure: (core) => core.previous = {
          'active': true,
          'format': 'mixed',
          'cursor': cursor,
        },
      );
      await live.startForWorkbench('shoot', '拍摄项目');
      final watch = core.requests('camera.live.start').single;
      expect(watch['queueScope'], 'newPhotos');
      expect(watch.containsKey('cursor'), isFalse);
      expect(core.requests('project.live.start').single['mode'], 'resume');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('workbench only-new recovery replaces an active full queue', (
    tester,
  ) async {
    final (core, _, live) = await open(
      tester,
      size: const Size(390, 800),
      active: false,
      prepareLive: (live) => live.start(
        'shoot',
        '拍摄项目',
        queueScope: CameraLiveQueueScope.cameraQueue,
      ),
    );
    await waitUntil(
      tester,
      () => core.requests('camera.live.start').length == 2,
    );
    expect(core.requests('camera.live.stop'), hasLength(1));
    expect(core.requests('camera.live.start').map((row) => row['queueScope']), [
      'cameraQueue',
      'newPhotos',
    ]);
    expect(live.receivingCameraQueue, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'receives new photos, follows or locks the selection, and isolates other projects',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(960, 600),
      );
      expect(find.text('相机拍摄后，照片会自动出现在这里。'), findsOneWidget);
      final first = core.photo('first.jpg');
      final second = core.photo('second.jpg');
      core.project.addAll([first, second]);
      live.announce(first);
      live.announce(second);
      await pumpCamera(tester);
      expect(find.text('应用相册中找不到这个项目的原片'), findsOneWidget);
      state.addPhotos([first, second]);
      await pumpCamera(tester);
      expect(current(tester).path, second.path);
      expect(
        find.byKey(ValueKey('workbench-shot-${first.path}')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ValueKey('workbench-shot-${first.path}')));
      await pumpCamera(tester);
      expect(current(tester).path, first.path);
      expect(find.text('恢复跟随'), findsOneWidget);

      final third = core.photo('third.jpg');
      core.project.add(third);
      state.addPhotos([third]);
      live.announce(third);
      await pumpCamera(tester);
      expect(current(tester).path, first.path);
      expect(
        find.byKey(ValueKey('workbench-shot-${third.path}')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('workbench-follow')));
      await pumpCamera(tester);
      expect(current(tester).path, third.path);
      final reads = core.reads;
      live.projectId = 'other';
      live.announce(third);
      await pumpCamera(tester);
      expect(core.reads, reads);

      state.switchAccount();
      await pumpCamera(tester);
      expect(find.byType(EditorPage), findsNothing);
      expect(find.text('账号已改变，请重新打开拍摄项目。'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final size in [const Size(320, 568), const Size(568, 320)]) {
    testWidgets('compact monitor keeps delivery actions accessible at $size', (
      tester,
    ) async {
      tester.view.padding = size.width > size.height
          ? const FakeViewPadding(left: 28, bottom: 16)
          : const FakeViewPadding(top: 24, bottom: 16);
      addTearDown(tester.view.resetPadding);
      final (_, state, _) = await open(
        tester,
        size: size,
        preset: true,
        textScale: 2,
      );
      final selected = current(tester);
      state.replaceStars([selected]);
      await pumpCamera(tester);
      for (final inspect in [false, true]) {
        if (inspect) {
          await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
          await pumpCamera(tester);
        }
        final viewer = tester.getRect(
          find.byKey(const Key('workbench-viewer')),
        );
        expect(viewer.height, greaterThanOrEqualTo(168));
        if (inspect) {
          expect(find.text('1/1', findRichText: true), findsOneWidget);
          expect(
            find.byKey(const Key('workbench-close-tools')).hitTestable(),
            findsOneWidget,
          );
        }
        for (final action in [
          'first-look',
          'compare',
          'zoom',
          'delivery',
          'star',
        ]) {
          final target = find.byKey(Key('workbench-$action'));
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(viewer.left));
          expect(rect.right, lessThanOrEqualTo(viewer.right));
          expect(rect.height, greaterThanOrEqualTo(48));
          expect(rect.width, greaterThanOrEqualTo(48));
          expect(target.hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'shares the third selected finished JPEG while more shots arrive',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(960, 600),
      );
      final shots = List.generate(10, (i) => core.photo('DSC_${1001 + i}.jpg'));
      final third = shots[2], store = CreativeStore(state);
      final output = core.photo('${'a' * 64}.jpg');
      final another = core.photo('${'b' * 64}.jpg');
      Json job(Photo original, Photo result, String version) => {
        'phase': 'complete',
        'projectId': 'shoot',
        'photo': original.toJson(),
        'token': 'token-$version',
        'output': result.path,
        'version': version,
        'plan': CapturePlan.defaults().first.data,
      };
      final selectedJob = job(third, output, 'third');
      core.rendered['third'] = {
        'id': 'third',
        'sha256': 'a' * 64,
        'path': core.photo('third-final.jpg').path,
      };
      core.project.addAll(shots);
      state.addPhotos(shots);
      live.announce(shots.last);
      await waitUntil(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      expect(current(tester).path, shots.last.path);
      filmstripPosition(tester).jumpTo(0);
      await pumpCamera(tester);
      await tester.tap(find.byKey(ValueKey('workbench-shot-${third.path}')));
      await pumpCamera(tester);
      expect(find.text('恢复跟随'), findsOneWidget);
      final next = core.photo('DSC_1011.jpg');
      core.project.add(next);
      state.addPhotos([next, output, another]);
      state.replaceStars([third]);
      live.announce(next);
      await tester.runAsync(
        () => store.update((data) {
          data['captureJobs'] = {
            'shoot|${third.path}': selectedJob,
            'other|${third.path}': job(third, another, 'other-project'),
            'shoot|${shots.last.path}': job(shots.last, another, 'tenth'),
          };
        }),
      );
      await waitUntil(tester, () => find.text('分享成片').evaluate().isNotEmpty);
      expect(tester.takeException(), isNull);
      expect(current(tester).path, third.path);
      final shared = <MethodCall>[];
      var denyShare = false;
      const share = MethodChannel('dev.fluttercommunity.plus/share');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(share, (call) async {
        shared.add(call);
        if (denyShare) throw PlatformException(code: 'permission_denied');
        return ''; // Android chooser dismissed.
      });
      addTearDown(() => messenger.setMockMethodCallHandler(share, null));
      core.holdVersion = Completer<void>();
      await tester.tap(find.byKey(const Key('workbench-delivery')));
      await pumpCamera(tester);
      expect(core.requests('version.open').last['id'], 'third');
      final incoming = core.photo('DSC_1012.jpg');
      core.project.add(incoming);
      state.addPhotos([incoming]);
      live.announce(incoming);
      core.holdVersion!.complete();
      await waitUntil(tester, () => shared.isNotEmpty);
      expect(shared.single.arguments['paths'], [
        core.rendered['third']!['path'],
      ]);
      expect(shared.single.arguments['mimeTypes'], ['image/jpeg']);
      expect(state.starredPhotos, {third.starKey});
      expect(live.active, isTrue);
      expect(current(tester).path, third.path);
      denyShare = true;
      await tester.tap(find.byKey(const Key('workbench-delivery')));
      await waitUntil(tester, () => shared.length == 2);
      expect(state.starredPhotos, {third.starKey});
      expect(live.active, isTrue);
      final persisted = await tester.runAsync(store.read);
      expect(
        persisted?['captureJobs']['shoot|${third.path}']['phase'],
        'complete',
      );
      denyShare = false;
      core.holdVersion = Completer<void>();
      await tester.tap(find.byKey(const Key('workbench-delivery')));
      await pumpCamera(tester);
      expect(core.requests('version.open'), hasLength(3));
      core.activationPermit = (_, _) => false;
      core.holdVersion!.complete();
      await waitUntil(
        tester,
        () => find.textContaining('激活状态已变化').evaluate().isNotEmpty,
      );
      expect(shared, hasLength(2));
      expect(state.starredPhotos, {third.starKey});
      expect(live.active, isTrue);
      expect(core.requests('camera.live.stop'), isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'keeps the scrolled filmstrip on manual selection and while receiving',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(960, 600),
      );
      final photos = List.generate(
        24,
        (index) => core.photo('shot-$index.jpg'),
      );
      core.project.addAll(photos);
      state.addPhotos(photos);
      live.announce(photos.last);
      await pumpCamera(tester);
      final firstPosition = filmstripPosition(tester);
      expect(firstPosition.pixels, firstPosition.maxScrollExtent);

      const scrollOffset = 600.0;
      firstPosition.jumpTo(scrollOffset);
      await tester.pump();
      Finder tile(Photo photo) =>
          find.byKey(ValueKey('workbench-shot-${photo.path}'));
      bool fullyVisible(Photo photo) {
        final item = tile(photo).hitTestable();
        if (item.evaluate().isEmpty) return false;
        final viewport = tester.getRect(
          find.byKey(const Key('workbench-filmstrip')),
        );
        final image = tester.getRect(item).inflate(8);
        return filmstripPosition(tester).axis == Axis.vertical
            ? viewport.top <= image.top && viewport.bottom >= image.bottom
            : viewport.left <= image.left && viewport.right >= image.right;
      }

      final selection = photos.firstWhere(fullyVisible);
      await tester.tap(tile(selection).hitTestable());
      await pumpCamera(tester);
      expect(current(tester).path, selection.path);
      expect(filmstripPosition(tester).pixels, closeTo(scrollOffset, .01));
      expect(find.text('恢复跟随'), findsOneWidget);
      expect(find.text('正在接收'), findsOneWidget);

      final incoming = core.photo('incoming.jpg');
      core.project.add(incoming);
      state.addPhotos([incoming]);
      live.announce(incoming);
      await pumpCamera(tester);
      expect(current(tester).path, selection.path);
      expect(filmstripPosition(tester).pixels, closeTo(scrollOffset, .01));

      tester.view.physicalSize = const Size(390, 780);
      await pumpCamera(tester);
      expect(current(tester).path, selection.path);
      expect(tile(selection).hitTestable(), findsOneWidget);
      final previous = photos.firstWhere(
        (photo) => photo != selection && fullyVisible(photo),
      );
      await tester.tap(tile(previous).hitTestable());
      await pumpCamera(tester);
      expect(current(tester).path, previous.path);
      expect(tile(previous).hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(const Key('workbench-follow')));
      await pumpCamera(tester);
      final followPosition = filmstripPosition(tester);
      expect(current(tester).path, incoming.path);
      expect(followPosition.pixels, followPosition.maxScrollExtent);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'portrait workbench pins preset strength above the footer while presets scroll',
    (tester) async {
      await open(
        tester,
        size: const Size(390, 680),
        brightness: Brightness.light,
        textScale: 1.3,
        preset: true,
      );
      await openPresetPanel(tester);

      final row = find.byKey(const ValueKey('workbench-preset-strength-row'));
      final slider = find.descendant(of: row, matching: find.byType(Slider));
      final footer = find.byType(WorkbenchDock);
      final autoPreset = find.byKey(const Key('workbench-auto-preset'));
      expect(row, findsOneWidget);
      final strengthRect = tester.getRect(row);
      expect(strengthRect.height, 36);
      expect(
        tester.getTopLeft(footer).dy - strengthRect.bottom,
        greaterThanOrEqualTo(8),
      );
      expect(slider.hitTestable(), findsOneWidget);
      expect(tester.widget<Slider>(slider).onChanged, isNotNull);

      final presetsScroll = Scrollable.of(tester.element(autoPreset)).position;
      final initialOffset = presetsScroll.pixels;
      await tester.ensureVisible(autoPreset);
      await pumpCamera(tester);
      expect(presetsScroll.pixels, greaterThan(initialOffset));
      expect(autoPreset.hitTestable(), findsOneWidget);
      expect(slider.hitTestable(), findsOneWidget);
      expect(tester.getRect(row), strengthRect);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'sets the exported recipe for incoming shots before opening their editor',
    (tester) async {
      final (core, state, live) = await open(
        tester,
        size: const Size(720, 360),
        textScale: 1.3,
        preset: true,
      );
      final control = find.byKey(const Key('workbench-auto-preset'));
      expect(control, findsNothing);
      await openPresetPanel(tester);
      expect(control, findsOneWidget);
      await tester.ensureVisible(control);
      await tester.tap(control);
      await pumpCamera(tester);
      expect(tester.widget<SwitchListTile>(control).value, true);
      final next = core.photo('new.jpg');
      core.project.add(next);
      state.addPhotos([next]);
      live.announce(next);
      await waitUntil(
        tester,
        () => core.events.any(
          (event) => event.$1 == 'draft.load' && event.$2['path'] == next.path,
        ),
      );
      final saved = core.events.indexWhere(
        (event) =>
            event.$1 == 'draft.save' &&
            event.$2['path'] == next.path &&
            event.$2['ifAbsent'] == true,
      );
      final opened = core.events.indexWhere(
        (event) => event.$1 == 'draft.load' && event.$2['path'] == next.path,
      );
      expect(saved, greaterThanOrEqualTo(0));
      expect(opened, greaterThan(saved));
      expect(core.savedDrafts[next.path]?['strength'], 60);
      expect(current(tester).path, next.path);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
