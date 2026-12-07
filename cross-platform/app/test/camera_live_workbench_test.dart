import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_live.dart';
import 'package:huevia/camera_live_workbench.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/theme.dart';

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
  bool connected = true, supportsLive = true, sendQueue = true;
  String sessionId = 'session';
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
          'liveFormats': ['jpeg', 'raw'],
        };
      case 'project.live.state':
        return previous;
      case 'camera.live.start':
        return {
          ...payload,
          'watchId': 'watch',
          'cursor': payload['cursor'] ?? {},
        };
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
          'sourceSha': 'source',
          'recipe': savedDrafts[payload['path']] ?? Recipe().data,
        };
      case 'draft.save':
        savedDrafts[payload['path'] as String] = object(payload['recipe']);
        return {'sourceSha': 'source', 'recipe': payload['recipe']};
      case 'editor.catalog':
        return {'status': 'ok', 'items': []};
      case 'local.describe':
        return {'regions': [], 'localData': '', 'sha256': 'empty'};
      case 'media.rawThumbnail':
        final folder = Directory('${directory.path}/raw-thumbnails')
          ..createSync(recursive: true);
        return {'path': source.copySync('${folder.path}/preview.jpg').path};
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

  Future<void> waitUntil(WidgetTester tester, bool Function() ready) async {
    for (var attempt = 0; attempt < 20 && !ready(); attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await pumpCamera(tester);
    }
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
    void Function(_Core core)? configure,
    Future<bool> Function(_Core core)? connect,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
    'a resumed project preserves its cursor and previously selected transfer scope',
    (tester) async {
      final cursor = {'queueScope': 'cameraQueue', 'lastObject': 27};
      final (core, _, _) = await open(
        tester,
        size: const Size(390, 800),
        active: false,
        configure: (core) => core.previous = {
          'active': true,
          'format': 'mixed',
          'cursor': cursor,
        },
      );
      final watch = core.requests('camera.live.start').single;
      expect(watch['queueScope'], 'cameraQueue');
      expect(watch['cursor'], cursor);
      expect(core.requests('project.live.start').single['mode'], 'resume');
      await tester.pumpWidget(const SizedBox());
    },
  );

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
      await tester.tap(find.byKey(const ValueKey('workbench-mode-0')));
      await pumpCamera(tester);
      expect(control, findsOneWidget);
      await tester.ensureVisible(control);
      await tester.tap(control);
      await pumpCamera(tester);
      expect(tester.widget<SwitchListTile>(control).value, true);
      final next = core.photo('new.jpg');
      core.project.add(next);
      state.addPhotos([next]);
      live.announce(next);
      await pumpCamera(tester);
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
