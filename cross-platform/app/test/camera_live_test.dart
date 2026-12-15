import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:huevia/camera_live.dart';
import 'package:huevia/camera_live_card.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const camera =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
String sha(int handle) => handle.toRadixString(16).padLeft(64, '0');
Json shot(int handle, {bool raw = false}) => {
  'handle': handle,
  'storage': 1,
  'objectKey': sha(handle),
  'name': 'DSC_$handle.${raw ? 'NEF' : 'JPG'}',
  'bytes': 4096,
  'width': 100,
  'height': 80,
  'raw': raw,
};

class LiveCore extends HueviaCore {
  LiveCore() {
    root = p.join(Directory.systemTemp.path, 'huevia-live-controller');
  }
  final events = StreamController<dynamic>.broadcast(sync: true);
  final calls = <String>[];
  final requests = <(String, Json)>[];
  final jobs = <(String, String?)>[];
  final cancelledJobs = <String>[];
  final pending = <String, Json>{}, completed = <String, Json>{};
  final tasks = <Json>[];
  final otherSeen = <String>{};
  List<Json> visible = [];
  bool connected = true, trusted = true, persistentActive = false;
  bool cancelFails = false, downloadFails = false;
  bool cancelClosesCamera = false;
  bool usePreset = true;
  bool supportsRaw = true;
  bool nikonSendQueue = false;
  bool thumbnailFails = false;
  String activeFormat = 'jpeg';
  String transport = 'wifi';
  String session = 'session-one', activeWatch = '', activeToken = '';
  String? livePollFailure, liveStopSession;
  VoidCallback? afterLiveStop;
  String? corruptReceipt;
  int exports = 0, downloads = 0;
  Completer<void>? downloadGate;
  Completer<void>? exportGate;
  Completer<void>? watchGate,
      projectGate,
      mediaGate,
      pollGate,
      cancellationGate;
  Json lastStart = {};
  Json cursor = {
    'baseline': [
      {'storage': 1, 'handle': 1},
    ],
    'initializedStorages': [1],
  };
  @override
  Stream<dynamic> get operationProgress => events.stream;
  Json status() => {
    'connected': connected,
    'cameraId': camera,
    'session': session,
    'trustedCamera': trusted,
    'supportsLive': true,
    'nikonSendQueue': nikonSendQueue,
    'transport': transport,
    'liveFormats': [
      'jpeg',
      if (supportsRaw) ...['raw', 'mixed'],
    ],
  };
  Json liveState() => {
    'exists': persistentActive || completed.isNotEmpty,
    'active': persistentActive,
    'format': activeFormat,
    'cameraId': camera,
    'trustedCamera': trusted,
    'session': session,
    'watchId': activeWatch,
    'token': activeToken,
    'cursor': cursor,
    'pending': pending.values.toList(),
    'completedCount': completed.length,
    'failedCount': 0,
    'queuedCount': tasks
        .where(
          (task) =>
              task['status'] == 'queued' || task['status'] == 'processing',
        )
        .length,
  };
  Json project() => {
    'id': 'project-one',
    'name': '拍摄',
    'presetId': 'preset',
    'presetName': '项目预设',
    'photos': [
      for (final row in completed.values)
        {'path': row['path'], 'name': row['name']},
    ],
    'tasks': tasks,
  };
  void releaseHeldOperations() {
    for (final gate in [
      downloadGate,
      exportGate,
      watchGate,
      projectGate,
      mediaGate,
      pollGate,
      cancellationGate,
    ]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
  }

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add(operation);
    requests.add((operation, Map<String, dynamic>.of(payload)));
    jobs.add((operation, jobId));
    switch (operation) {
      case 'camera.status':
      case 'camera.keepAlive':
        return status();
      case 'camera.live.start':
        otherSeen.clear();
        activeFormat = payload['format'] as String? ?? 'jpeg';
        activeWatch = 'watch-$session';
        lastStart = payload;
        await watchGate?.future;
        return {
          ...status(),
          'format': activeFormat,
          'watchId': activeWatch,
          'cursor': {...cursor, 'format': activeFormat},
        };
      case 'project.live.state':
        return liveState();
      case 'project.live.start':
        activeFormat = payload['format'] as String? ?? 'jpeg';
        persistentActive = true;
        activeToken = 'token-$session';
        await projectGate?.future;
        return liveState();
      case 'camera.live.poll':
        await pollGate?.future;
        if (livePollFailure case final failure?) throw AppFailure(failure);
        bool matches(Json item) =>
            activeFormat == 'mixed' ||
            (item['raw'] == true) == (activeFormat == 'raw');
        final otherFormats = visible
            .where(
              (item) =>
                  !matches(item) && otherSeen.add(item['objectKey'] as String),
            )
            .length;
        return {
          'session': session,
          'watchId': activeWatch,
          'format': activeFormat,
          'items': visible.where(matches).toList(),
          'otherFormatCount': otherFormats,
          'baselineUpdates': [],
          'baselineRemoved': [],
          'initializedStorages': [1],
          'unavailable': [],
        };
      case 'project.live.observe':
        final ack = <String>[];
        for (final raw in payload['items'] as List) {
          final row = object(raw), key = row['objectKey'] as String;
          if (completed.containsKey(key)) {
            ack.add(key);
            continue;
          }
          pending.putIfAbsent(
            key,
            () => {...row, 'status': 'waiting', 'applyPreset': usePreset},
          );
        }
        return {...liveState(), 'acknowledged': ack};
      case 'camera.download':
        downloads++;
        if (downloadFails) throw const AppFailure('JPEG validation failed');
        final row = pending[payload['objectKey']]!;
        events.add({'jobId': jobId, 'progress': 0.5});
        await downloadGate?.future;
        return {
          ...row,
          'path': p.join(
            root,
            'originals',
            '${row['objectKey']}.${row['raw'] == true ? 'nef' : 'jpg'}',
          ),
          'sha256': row['objectKey'],
          'raw': row['raw'] == true,
          'cameraId': camera,
          'session': session,
          'watchId': corruptReceipt ?? activeWatch,
        };
      case 'media.info':
        await mediaGate?.future;
        return {
          'width': 100,
          'height': 80,
          'raw': (payload['path'] as String).endsWith('.nef'),
        };
      case 'media.rawThumbnail':
        if (thumbnailFails) throw const AppFailure('RAW thumbnail unavailable');
        final hash = p.basenameWithoutExtension(payload['path'] as String);
        return {
          'path': p.join(root, 'raw-thumbnails', '$hash.jpg'),
          'sourceSha': hash,
        };
      case 'project.live.commit':
        final key = payload['objectKey'] as String;
        final applyPreset = pending[key]?['applyPreset'] == true;
        completed.putIfAbsent(key, () => Map<String, dynamic>.of(payload));
        pending.remove(key);
        if (applyPreset && !tasks.any((task) => task['key'] == key)) {
          tasks.add({
            'key': key,
            'status': 'queued',
            'name': payload['name'],
            'presetName': '项目预设',
            'path': payload['path'],
            'sha': payload['sha256'],
          });
        }
        return {
          ...liveState(),
          'acknowledged': [key],
        };
      case 'camera.live.ack':
        visible.removeWhere((row) => row['objectKey'] == payload['objectKey']);
        return {'acknowledged': true};
      case 'project.list':
        return {
          'items': [
            {'id': 'project-one', 'name': '拍摄'},
          ],
        };
      case 'project.open':
        return project();
      case 'project.begin':
        final task = tasks.firstWhere((task) => task['key'] == payload['key']);
        task['status'] = 'processing';
        return {
          'lease': 'render-lease',
          'path': task['path'],
          'sourceSha': task['sha'],
          'recipe': {'schema': 1, 'presetId': 'preset'},
        };
      case 'media.export':
        exports++;
        await exportGate?.future;
        return {'id': 'version-$exports'};
      case 'project.finish':
        tasks.firstWhere((task) => task['key'] == payload['key'])['status'] =
            'saved';
        return project();
      case 'project.fail':
        tasks.firstWhere((task) => task['key'] == payload['key'])['status'] =
            'error';
        return project();
      case 'project.live.stop':
        persistentActive = false;
        return liveState();
      case 'camera.live.stop':
        if (activeWatch == payload['watchId']) activeWatch = '';
        session = liveStopSession ?? session;
        final stopped = {...status(), 'stopped': true};
        afterLiveStop?.call();
        return stopped;
      default:
        throw StateError('Unexpected $operation');
    }
  }

  @override
  Future<void> cancel(String jobId) async {
    calls.add('cancel');
    cancelledJobs.add(jobId);
    if (cancelClosesCamera &&
        jobs.last.$2 == jobId &&
        jobs.last.$1.startsWith('camera.')) {
      connected = false;
      activeWatch = '';
      for (final gate in [downloadGate, pollGate, watchGate]) {
        if (gate != null && !gate.isCompleted) gate.complete();
      }
    }
    await cancellationGate?.future;
    if (cancelFails) throw const AppFailure('Cancellation response lost');
  }
}

class LiveState extends AppState {
  LiveState(LiveCore super.core) {
    session = {
      'user': {'id': 'owner'},
    };
    controller = CameraLive(this, automatic: false);
  }
  late final CameraLive controller;
  final registered = <String>[];
  @override
  CameraLive get cameraLive => controller;
  @override
  bool get cameraLiveActive => controller.active;
  @override
  Future<Photo> registerPhoto(String path, String name, Json info) async {
    if (!registered.contains(path)) registered.add(path);
    return Photo(path, name, info);
  }

  void changeOwner() {
    session = {
      'user': {'id': 'other'},
    };
    notifyListeners();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
}

Future<void> untilLive(bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(ready(), true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Foreground camera live', () {
    late LiveCore core;
    late LiveState state;
    setUp(() {
      core = LiveCore();
      state = LiveState(core);
    });
    tearDown(() async {
      core.releaseHeldOperations();
      await state.controller.stop();
      state.dispose();
      await core.events.close();
    });
    for (final format in CameraLiveFormat.values) {
      test(
        'Workbench fresh ${format.name} downloads only matching new files',
        () async {
          core.transport = 'usb';
          core.usePreset = false;
          final live = state.controller;
          expect(
            live.workbenchReceiveFormats(core.status()),
            CameraLiveFormat.values,
          );
          await live.startForWorkbench(
            'project-one',
            '拍摄',
            receiveFormat: format,
          );
          expect(live.receptionFormat, format);
          expect(live.selectedFormat, CameraLiveFormat.jpeg);
          expect(core.lastStart['format'], format.name);
          expect(core.lastStart.containsKey('cursor'), isFalse);
          core.visible = [
            shot(2),
            {...shot(3, raw: true), 'name': 'DSC_2.NEF'},
          ];
          await live.pollOnce();
          await live.pollOnce();
          expect(live.error, isNull);
          expect(state.registered.map(p.extension), [
            if (format != CameraLiveFormat.raw) '.jpg',
            if (format != CameraLiveFormat.jpeg) '.nef',
          ]);
          final downloads = core.requests.where(
            (request) => request.$1 == 'camera.download',
          );
          expect(
            downloads.map((request) => request.$2['format']),
            everyElement(format.name),
          );
        },
      );
    }
    test(
      'Workbench RAW preference persists independently of Nikon queue format',
      () async {
        final prior = SharedPreferencesAsyncPlatform.instance;
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        addTearDown(() => SharedPreferencesAsyncPlatform.instance = prior);
        final live = state.controller;
        expect(await live.loadWorkbenchReceiveFormat(), isNull);
        await live.saveWorkbenchReceiveFormat(CameraLiveFormat.raw);
        core.nikonSendQueue = true;
        expect(live.workbenchReceiveFormats(core.status()), isEmpty);
        await live.startForWorkbench(
          'project-one',
          '拍摄',
          receiveFormat: CameraLiveFormat.raw,
        );
        expect(live.receptionFormat, CameraLiveFormat.mixed);
        expect(core.lastStart['queueScope'], 'newPhotos');
        expect(core.lastStart['format'], 'mixed');
        final reopened = CameraLive(state, automatic: false);
        try {
          expect(
            await reopened.loadWorkbenchReceiveFormat(),
            CameraLiveFormat.raw,
          );
        } finally {
          reopened.dispose();
        }
      },
    );
    test(
      'Workbench rejects an unsupported receive mode without arming transport',
      () async {
        core.supportsRaw = false;
        final live = state.controller;
        expect(live.workbenchReceiveFormats(core.status()), [
          CameraLiveFormat.jpeg,
        ]);
        await live.startForWorkbench(
          'project-one',
          '拍摄',
          receiveFormat: CameraLiveFormat.mixed,
        );
        expect(live.active, isFalse);
        expect(live.phase, CameraLivePhase.failed);
        expect(core.calls, isNot(contains('camera.live.start')));
      },
    );
    test(
      'Workbench resumes a saved format and recovers it after reconnect',
      () async {
        final live = state.controller;
        core.persistentActive = true;
        core.activeFormat = 'raw';
        await live.startForWorkbench(
          'project-one',
          '拍摄',
          receiveFormat: CameraLiveFormat.mixed,
        );
        expect(live.active, isTrue);
        expect(live.receptionFormat, CameraLiveFormat.raw);
        expect(core.lastStart['cursor'], core.cursor);
        expect(core.lastStart['format'], 'raw');
        final oldSession = live.session;
        expect(live.connectionLost(expectedSession: oldSession), isTrue);
        core.session = 'workbench-reconnected';
        expect(
          await live.resumeAfterReconnect(
            core.status(),
            previousSession: oldSession,
          ),
          isTrue,
        );
        expect(core.lastStart['format'], 'raw');
        expect(live.receptionFormat, CameraLiveFormat.raw);
        expect(live.selectedFormat, CameraLiveFormat.jpeg);
      },
    );
    for (final raw in [false, true]) {
      test(
        'USB ${raw ? 'NEF' : 'JPEG'} receives once and soft stop retains the session',
        () async {
          core.transport = 'usb';
          final live = state.controller;
          live.selectFormat(raw ? CameraLiveFormat.raw : CameraLiveFormat.jpeg);
          await live.start('project-one', 'USB 拍摄');
          expect(core.lastStart['format'], raw ? 'raw' : 'jpeg');
          core.visible = [shot(2, raw: raw), shot(2, raw: raw)];
          await live.pollOnce();
          await live.pollOnce();
          expect(core.downloads, 1);
          expect(live.completed, 1);
          expect(state.registered, hasLength(1));
          final session = live.session;
          await live.stop();
          expect(core.connected, true);
          expect(core.session, session);
          expect(core.calls.where((op) => op == 'camera.disconnect'), isEmpty);
          expect(core.cancelledJobs, isEmpty);
        },
      );
    }
    test('USB unplug pauses and requires explicit trusted resume for the new session', () async {
      core.transport = 'usb';
      final live = state.controller;
      await live.start('project-one', 'USB 拍摄');
      core.visible = [shot(2)];
      await live.pollOnce();
      core.connected = false;
      await live.pollOnce();
      expect(live.phase, CameraLivePhase.blocked);
      core.connected = true;
      core.session = 'usb-reconnected';
      core.visible = [shot(2), shot(3)];
      await live.pollOnce();
      expect(core.downloads, 1);
      await live.start('project-one', 'USB 拍摄', resume: true);
      await live.pollOnce();
      expect(core.downloads, 2);
      expect(core.lastStart['cursor'], core.cursor);
      expect(live.session, 'usb-reconnected');
    });
    test('Arming ignores existing inventory; repeated new shots save and process once', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      await live.pollOnce();
      expect(core.downloads, 0);
      expect(core.exports, 0);
      core.visible = [shot(2), shot(2), shot(3)];
      await live.pollOnce();
      await live.pollOnce();
      expect(core.downloads, 2);
      expect(core.exports, 2);
      expect(state.registered, hasLength(2));
      expect(live.completed, 2);
      expect(live.queued, 0);
      expect(live.phase, CameraLivePhase.watching);
      expect(core.tasks.every((task) => task['status'] == 'saved'), true);
    });
    test(
      'Nikon phone hotspot resumes a JPEG task and saves both formats',
      () async {
        final live = state.controller;
        core.nikonSendQueue = true;
        core.persistentActive = true;
        core.usePreset = false;
        await live.start('project-one', '拍摄', resume: true);
        expect(core.lastStart['format'], 'mixed');
        expect(core.lastStart['queueScope'], 'newPhotos');
        core.visible = [
          shot(2),
          {...shot(3, raw: true), 'name': 'DSC_2.NEF'},
        ];
        await live.pollOnce();
        await live.pollOnce();
        expect(live.error, isNull);
        expect(live.completed, 2);
        expect(
          state.registered.map(p.extension),
          orderedEquals(['.jpg', '.nef']),
        );
        final downloads = core.requests.where(
          (request) => request.$1 == 'camera.download',
        );
        expect(
          downloads.map((request) => request.$2['raw']),
          orderedEquals([false, true]),
        );
        expect(
          downloads.every((request) => request.$2['format'] == 'mixed'),
          true,
        );
        expect(
          live.latestPreviewPath,
          p.join(core.root, 'raw-thumbnails', '${sha(3)}.jpg'),
        );
      },
    );
    test(
      'Nikon backlog consent follows only the session restored by stop',
      () async {
        core
          ..nikonSendQueue = true
          ..usePreset = false
          ..liveStopSession = 'restored-same-camera';
        final live = state.controller;
        await live.start('project-one', '拍摄');
        core.visible = [shot(2)];
        await live.pollOnce();
        core.livePollFailure = '相机还有开拍前标记的待发送照片。请停止接收。';
        await live.pollOnce();
        final issue = live.cameraQueueIssue!;
        expect(issue.reason, CameraLiveQueueBlock.oldPhoto);
        expect(core.lastStart['queueScope'], 'newPhotos');
        final previousAcks = core.calls
            .where((op) => op == 'camera.live.ack')
            .length;
        await live.acceptCameraQueue(issue, canRestart: () => true);
        expect(live.phase, CameraLivePhase.watching);
        expect(live.session, 'restored-same-camera');
        expect(core.lastStart['queueScope'], 'cameraQueue');
        expect(
          core.calls.where((op) => op == 'camera.live.ack'),
          hasLength(previousAcks),
        );
        expect(state.registered, hasLength(1));

        core
          ..livePollFailure = null
          ..visible = [shot(1), shot(3)];
        await live.pollOnce();
        expect(state.registered, hasLength(3));
      },
    );
    test(
      'Nikon backlog consent cannot start on a later replacement connection',
      () async {
        core
          ..nikonSendQueue = true
          ..liveStopSession = 'restored-same-camera'
          ..afterLiveStop = () => core.session = 'other-connection';
        final live = state.controller;
        await live.start('project-one', '拍摄');
        core.livePollFailure = '相机还有开拍前标记的待发送照片。';
        await live.pollOnce();
        await live.acceptCameraQueue(
          live.cameraQueueIssue!,
          canRestart: () => true,
        );
        expect(live.active, false);
        expect(live.error, contains('相机连接已改变'));
        expect(
          core.calls.where((op) => op == 'camera.live.start'),
          hasLength(1),
        );
        expect(core.downloads, 0);
      },
    );
    test(
      'Nikon unknown-storage queue can stop without accepting prior files',
      () async {
        core.nikonSendQueue = true;
        final live = state.controller;
        await live.start('project-one', '拍摄');
        core.livePollFailure = '这张待发送照片来自开始时无法核对的存储卡。';
        await live.pollOnce();
        final issue = live.cameraQueueIssue!;
        expect(issue.reason, CameraLiveQueueBlock.unknownStorage);
        expect(await live.stopForCameraQueue(issue), true);
        expect(live.active, false);
        expect(
          core.calls.where((op) => op == 'camera.live.start'),
          hasLength(1),
        );
        expect(core.calls, isNot(contains('camera.live.ack')));
        await live.acceptCameraQueue(issue, canRestart: () => true);
        expect(
          core.calls.where((op) => op == 'camera.live.start'),
          hasLength(1),
        );
      },
    );
    test('RAW selection freezes the run, ignores the JPEG companion and preserves a NEF preview source', () async {
      final live = state.controller;
      expect(live.selectedFormat, CameraLiveFormat.jpeg);
      expect(live.selectFormat(CameraLiveFormat.raw), true);
      await live.start('project-one', 'RAW 拍摄');
      expect(live.active, true);
      expect(live.selectFormat(CameraLiveFormat.jpeg), false);
      expect(core.lastStart['format'], 'raw');
      core.visible = [
        shot(2),
        {...shot(3, raw: true), 'name': 'DSC_2.NEF'},
      ];
      await live.pollOnce();
      await live.pollOnce();
      expect(core.downloads, 1);
      expect(core.exports, 1);
      expect(live.completed, 1);
      expect(state.registered.single, endsWith('${sha(3)}.nef'));
      expect(live.latestPhoto!.info['raw'], true);
      expect(
        live.latestPreviewPath,
        p.join(core.root, 'raw-thumbnails', '${sha(3)}.jpg'),
      );
      final download = core.requests
          .singleWhere((request) => request.$1 == 'camera.download')
          .$2;
      expect(download['raw'], true);
      expect(download['format'], 'raw');
      expect(
        core.calls.where((operation) => operation == 'camera.disconnect'),
        isEmpty,
      );
      await live.stop();
      expect(live.selectFormat(CameraLiveFormat.jpeg), true);
    });
    test(
      'JPEG remains the default and never receives a RAW companion',
      () async {
        final live = state.controller;
        await live.start('project-one', 'JPEG 拍摄');
        core.visible = [
          shot(2),
          {...shot(3, raw: true), 'name': 'DSC_2.NEF'},
        ];
        await live.pollOnce();
        expect(core.downloads, 1);
        expect(state.registered.single, endsWith('${sha(2)}.jpg'));
        expect(live.latestPreviewPath, live.latestPhoto!.path);
        expect(
          core.requests
              .singleWhere((request) => request.$1 == 'camera.download')
              .$2['raw'],
          false,
        );
        expect(
          core.calls.where((operation) => operation == 'media.rawThumbnail'),
          isEmpty,
        );
      },
    );
    test('Unavailable RAW capability and a different durable format are rejected before watching', () async {
      final live = state.controller;
      live.selectFormat(CameraLiveFormat.raw);
      core.supportsRaw = false;
      await expectLater(
        live.available('project-one'),
        throwsA(isA<AppFailure>()),
      );
      await live.start('project-one', 'RAW 拍摄');
      expect(live.active, false);
      expect(live.error, contains('NEF'));
      expect(
        core.calls.where((operation) => operation == 'camera.live.start'),
        isEmpty,
      );
      core.supportsRaw = true;
      core.persistentActive = true;
      core.activeFormat = 'jpeg';
      await live.start('project-one', 'RAW 拍摄', resume: true);
      expect(live.active, false);
      expect(live.error, contains('上次拍摄'));
      expect(core.persistentActive, true);
      expect(
        core.calls.where((operation) => operation == 'camera.live.start'),
        isEmpty,
      );
    });
    test('RAW waiting reports JPEG-only captures and an optional preview failure never loses the original', () async {
      final live = state.controller;
      live.selectFormat(CameraLiveFormat.raw);
      await live.start('project-one', 'RAW 拍摄');
      core.visible = [shot(2)];
      await live.pollOnce();
      expect(core.downloads, 0);
      expect(live.formatNotice, contains('尚未收到 RAW'));
      core.thumbnailFails = true;
      core.visible.add(shot(3, raw: true));
      await live.pollOnce();
      expect(live.completed, 1);
      expect(live.phase, CameraLivePhase.watching);
      expect(live.latestPhoto!.info['raw'], true);
      expect(live.latestPreviewPath, isNull);
      expect(state.registered.single, endsWith('.nef'));
      expect(live.formatNotice, isNull);
      core.visible = [shot(4)];
      await live.pollOnce();
      expect(live.formatNotice, contains('尚未收到 RAW'));
      expect(core.downloads, 1);
    });
    test(
      'Only the exact pending camera RPC is exposed for reconnect cleanup',
      () async {
        final live = state.controller;
        core.projectGate = Completer<void>();
        final starting = live.start('project-one', '拍摄');
        for (
          var i = 0;
          i < 20 && !core.calls.contains('project.live.start');
          i++
        ) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(core.jobs.last.$1, 'project.live.start');
        expect(core.jobs.last.$2, isNotNull);
        expect(live.pendingCameraJob, isNull);
        core.projectGate!.complete();
        await starting;
        expect(live.pendingCameraJob, isNull);

        core.visible = [shot(2)];
        core.downloadGate = Completer<void>();
        core.mediaGate = Completer<void>();
        final poll = live.pollOnce();
        for (var i = 0; i < 20 && core.downloads == 0; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(core.jobs.last.$1, 'camera.download');
        expect(core.jobs.last.$2, isNotNull);
        expect(live.pendingCameraJob, core.jobs.last.$2);
        core.downloadGate!.complete();
        for (var i = 0; i < 20 && !core.calls.contains('media.info'); i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(core.jobs.last.$1, 'media.info');
        expect(core.jobs.last.$2, isNotNull);
        expect(live.pendingCameraJob, isNull);
        final boundary = core.calls.length;
        expect(live.connectionLost(expectedSession: 'session-one'), true);
        expect(live.pendingCameraJob, isNull);
        core.mediaGate!.complete();
        await poll;
        expect(live.pendingCameraJob, isNull);
        expect(core.calls.skip(boundary), isEmpty);
        expect(state.registered, isEmpty);
      },
    );
    test('Transport loss retires only the old run and late work cannot stop a new session', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadGate = Completer<void>();
      final oldPoll = live.pollOnce();
      while (core.downloads == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      final oldCameraJob = core.jobs.last.$2;
      expect(core.jobs.last.$1, 'camera.download');
      expect(oldCameraJob, isNotNull);
      expect(live.pendingCameraJob, oldCameraJob);
      expect(live.connectionLost(expectedSession: 'different-session'), false);
      expect(live.active, true);
      expect(live.pendingCameraJob, oldCameraJob);
      final boundary = core.calls.length;
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      expect(live.pendingCameraJob, isNull);
      expect(live.active, false);
      expect(live.token, isEmpty);
      expect(live.phase, CameraLivePhase.blocked);
      expect(live.error, contains('重新连接'));
      expect(core.persistentActive, true);
      core.session = 'session-two';
      core.visible = [];
      await live.start('project-one', '拍摄', resume: true);
      final freshToken = live.token;
      core.downloadGate!.complete();
      await oldPoll;
      expect(live.active, true);
      expect(live.session, 'session-two');
      expect(live.token, freshToken);
      expect(live.phase, CameraLivePhase.watching);
      expect(state.registered, isEmpty);
      expect(
        core.calls
            .skip(boundary)
            .where(
              (operation) =>
                  operation == 'camera.live.stop' ||
                  operation == 'camera.disconnect' ||
                  operation == 'cancel' ||
                  operation.startsWith('cancel:'),
            ),
        isEmpty,
      );
    });
    test('Starting freezes format and a retired late watcher cannot clear a newer producer', () async {
      final live = state.controller;
      live.selectFormat(CameraLiveFormat.raw);
      final oldWatch = core.watchGate = Completer<void>();
      final starting = live.start('project-one', 'RAW 拍摄');
      for (
        var i = 0;
        i < 20 && !core.calls.contains('camera.live.start');
        i++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(core.calls, contains('camera.live.start'));
      expect(live.phase, CameraLivePhase.starting);
      expect(live.session, 'session-one');
      expect(live.selectFormat(CameraLiveFormat.jpeg), false);
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      expect(live.transportRetired, true);
      expect(live.selectFormat(CameraLiveFormat.jpeg), true);
      core.watchGate = null;
      core.session = 'session-two';
      await live.start('project-one', 'JPEG 拍摄');
      final token = live.token;
      oldWatch.complete();
      await starting;
      expect(live.active, true);
      expect(live.working, false);
      expect(live.transportRetired, false);
      expect(live.session, 'session-two');
      expect(live.token, token);
      expect(live.selectedFormat, CameraLiveFormat.jpeg);
      expect(
        core.calls.where(
          (operation) =>
              operation == 'camera.live.stop' || operation == 'cancel',
        ),
        isEmpty,
      );
    });
    test('A verified new connection unlocks explicit resume without attaching or changing the journal', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      await live.pollOnce();
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      expect(live.connectionRestored(session: ''), false);
      expect(live.connectionRestored(session: ' '), false);
      expect(live.connectionRestored(session: 'session-one'), false);
      final calls = core.calls.length;
      var changes = 0;
      void changed() => changes++;
      live.addListener(changed);
      expect(live.connectionRestored(session: 'session-two'), true);
      live.removeListener(changed);
      expect(changes, 1);
      expect(core.calls.length, calls);
      expect(live.active, false);
      expect(live.transportRetired, false);
      expect(live.phase, CameraLivePhase.stopped);
      expect(live.error, isNull);
      expect(
        live.session,
        'session-one',
        reason: 'The controller has not attached to the new connection',
      );
      expect(core.persistentActive, true);
      expect(core.completed, hasLength(1));
      expect(state.registered, hasLength(1));
      expect(live.connectionRestored(session: 'session-three'), false);
      live.phase = CameraLivePhase.failed;
      live.error = '普通启动失败';
      expect(live.connectionRestored(session: 'session-four'), false);
      expect(live.phase, CameraLivePhase.failed);
      expect(live.error, '普通启动失败');
    });
    test('Restoring once during held old processing lets explicit resume finish after that boundary', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      final gate = core.exportGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      core.visible = [shot(2)];
      final oldPoll = live.pollOnce();
      for (var i = 0; i < 30 && core.exports == 0; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(core.exports, 1);
      expect(core.tasks.single['status'], 'processing');
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      core.session = 'session-two';
      final watches = core.calls
          .where((operation) => operation == 'camera.live.start')
          .length;
      expect(live.connectionRestored(session: 'session-two'), true);
      expect(gate.isCompleted, false);
      expect(live.transportRetired, false);
      expect(live.phase, CameraLivePhase.stopped);
      expect(live.active, false);
      expect(
        core.calls
            .where((operation) => operation == 'camera.live.start')
            .length,
        watches,
      );
      final resume = live.start('project-one', '拍摄', resume: true);
      await Future<void>.delayed(Duration.zero);
      expect(live.working, true);
      expect(live.phase, CameraLivePhase.starting);
      expect(
        core.calls
            .where((operation) => operation == 'camera.live.start')
            .length,
        watches,
        reason: 'Explicit resume must wait for the held old project lease',
      );
      gate.complete();
      await oldPoll;
      await resume;
      expect(
        live.transportRetired,
        false,
        reason: 'No second connected snapshot is required',
      );
      expect(live.active, true);
      expect(live.working, false);
      expect(live.phase, CameraLivePhase.watching);
      expect(live.session, 'session-two');
      expect(
        core.calls
            .where((operation) => operation == 'camera.live.start')
            .length,
        watches + 1,
      );
      expect(
        core.calls.where(
          (operation) =>
              operation == 'camera.live.stop' || operation == 'cancel',
        ),
        isEmpty,
      );
      expect(core.completed, hasLength(1));
      expect(state.registered, hasLength(1));
      expect(core.persistentActive, true);
    });
    test('Changing owner after transport retirement clears only the old local presentation', () async {
      final live = state.controller;
      await live.start('project-one', '旧账号拍摄');
      core.visible = [shot(2)];
      await live.pollOnce();
      final receipt = core.completed[sha(2)];
      final original = state.registered.single;
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      expect(live.transportRetired, true);
      expect(live.latestPreviewPath, isNotNull);
      core.session = 'session-two';
      final boundary = core.calls.length;
      state.changeOwner();
      await Future<void>.delayed(Duration.zero);
      expect(live.active, false);
      expect(live.working, false);
      expect(live.transportRetired, false);
      expect(live.phase, CameraLivePhase.stopped);
      expect(live.error, isNull);
      expect(live.formatNotice, isNull);
      expect(live.latestPhoto, isNull);
      expect(live.latestPreviewPath, isNull);
      expect(live.snapshot, isEmpty);
      expect(live.name, isEmpty);
      expect(live.owner, isEmpty);
      expect(live.projectId, isEmpty);
      expect(live.projectName, isEmpty);
      expect(live.session, isEmpty);
      expect(live.watchId, isEmpty);
      expect(live.token, isEmpty);
      expect(live.completed, 0);
      expect(
        live.connectionRestored(session: 'session-two'),
        false,
        reason:
            'The new account has no retired producer to resume automatically',
      );
      expect(core.persistentActive, true);
      expect(core.completed[sha(2)], same(receipt));
      expect(receipt!['owner'], 'owner');
      expect(state.registered, contains(original));
      expect(
        core.calls
            .skip(boundary)
            .where(
              (operation) =>
                  operation.startsWith('camera.live.') ||
                  operation == 'camera.disconnect' ||
                  operation == 'cancel' ||
                  operation.startsWith('project.live.'),
            ),
        isEmpty,
      );
    });
    test('Transport retirement keeps the received original and closes only its own preset task boundary', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      final gate = core.exportGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      core.visible = [shot(2)];
      final processing = live.pollOnce();
      for (var i = 0; i < 30 && core.exports == 0; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(core.exports, 1);
      expect(core.tasks.single['status'], 'processing');
      final boundary = core.calls.length;
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      core.session = 'session-two';
      gate.complete();
      await processing;
      expect(state.registered, hasLength(1));
      expect(core.completed, hasLength(1));
      expect(core.tasks.single['status'], 'error');
      expect(core.calls.skip(boundary), contains('project.fail'));
      expect(
        core.calls
            .skip(boundary)
            .where(
              (operation) =>
                  operation == 'camera.live.stop' ||
                  operation == 'camera.disconnect' ||
                  operation == 'cancel',
            ),
        isEmpty,
      );
      expect(live.active, false);
      expect(live.phase, CameraLivePhase.blocked);
      expect(core.persistentActive, true);
    });
    test('Disconnect retires the local producer; explicit trusted resume restores its cursor', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      await live.pollOnce();
      core.connected = false;
      await live.pollOnce();
      expect(live.phase, CameraLivePhase.blocked);
      expect(live.active, false);
      expect(core.persistentActive, true);
      core.connected = true;
      core.session = 'session-two';
      core.visible = [shot(2), shot(3)];
      await live.pollOnce();
      expect(core.downloads, 1);
      await live.start('project-one', '拍摄', resume: true);
      await live.pollOnce();
      expect(core.lastStart['cursor'], core.cursor);
      expect(core.downloads, 2);
      expect(core.exports, 2);
      expect(live.session, 'session-two');
      expect(live.completed, 2);
    });
    test('Untrusted reconnect is blocked instead of merging another camera session', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.session = 'session-two';
      core.trusted = false;
      await live.pollOnce();
      expect(live.phase, CameraLivePhase.blocked);
      expect(core.downloads, 0);
      expect(
        core.calls.where((call) => call == 'project.live.start'),
        hasLength(1),
      );
    });
    test('Stop drains the current download without disconnecting or releasing its receive lease', () async {
      final live = state.controller;
      core.cancelClosesCamera = true;
      await live.start('project-one', '拍摄');
      final originalSession = live.session;
      core.visible = [shot(2)];
      final gate = core.downloadGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final running = live.pollOnce();
      await untilLive(() => core.downloads == 1);
      final cameraJob = live.pendingCameraJob;
      var stopCompleted = false;
      final stopping = live.stop().then((_) => stopCompleted = true);
      final repeatedStop = live.stop();
      await Future<void>.delayed(Duration.zero);
      expect(stopCompleted, false);
      expect(live.phase, CameraLivePhase.stopping);
      expect(live.active, true);
      expect(live.working, true);
      expect(live.pendingCameraJob, cameraJob);
      expect(state.cameraLiveActive, true);
      expect(state.claimCameraTransfer(), false);
      await expectLater(
        state.cameraDownloads.create(
          {'connected': true},
          [
            {'handle': 3},
          ],
          {'kind': 'app'},
        ),
        throwsA(isA<AppFailure>()),
      );
      expect(core.calls, isNot(contains('cancel')));
      expect(core.connected, true);
      gate.complete();
      await Future.wait([running, stopping, repeatedStop]);
      expect(state.registered, isEmpty);
      expect(core.completed, isEmpty);
      expect(core.calls, isNot(contains('camera.disconnect')));
      expect(core.calls, isNot(contains('cancel')));
      expect(core.persistentActive, false);
      expect(core.activeWatch, isEmpty);
      expect(live.active, false);
      expect(live.working, false);
      expect(live.pendingCameraJob, isNull);
      expect(live.phase, CameraLivePhase.stopped);
      final status = await core.call('camera.keepAlive', {
        'session': originalSession,
      });
      expect(status['connected'], true);
      expect(status['session'], originalSession);
      core.visible = [shot(3)];
      await live.start('project-one', '继续拍摄');
      await live.pollOnce();
      expect(live.active, true);
      expect(live.session, originalSession);
      expect(core.completed.keys, [shot(3)['objectKey']]);
      expect(state.registered, hasLength(1));
      expect(core.calls, isNot(contains('camera.connect')));
    });
    test('An explicit disconnect can still cancel the exact in-flight camera transaction', () async {
      final live = state.controller;
      core.cancelClosesCamera = true;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadGate = Completer<void>();
      final polling = live.pollOnce();
      await untilLive(() => core.downloads == 1);
      final cameraJob = live.pendingCameraJob;
      expect(cameraJob, isNotNull);
      await live.stop(preserveConnection: false);
      await polling;
      expect(core.cancelledJobs, [cameraJob]);
      expect(core.connected, false);
      expect(core.persistentActive, false);
      expect(state.registered, isEmpty);
      expect(live.active, false);
      expect(live.working, false);
      expect(live.phase, CameraLivePhase.stopped);
    });
    test('Explicit disconnect upgrades a draining soft stop and its late cancel reply cannot change a new session', () async {
      final live = state.controller;
      core.cancelClosesCamera = true;
      core.cancelFails = true;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadGate = Completer<void>();
      final polling = live.pollOnce();
      await untilLive(() => core.downloads == 1);
      final cameraJob = live.pendingCameraJob;
      final softStop = live.stop();
      final acknowledgement = core.cancellationGate = Completer<void>();
      final hardStop = live.stop(preserveConnection: false);
      await untilLive(() => core.cancelledJobs.isNotEmpty);
      await Future.wait([polling, softStop]);
      expect(core.cancelledJobs, [cameraJob]);
      expect(core.connected, false);
      expect(live.phase, CameraLivePhase.stopped);
      core.connected = true;
      core.session = 'session-two';
      core.visible = [];
      core.downloadGate = null;
      await live.start('project-one', '新连接拍摄');
      final watch = live.watchId, token = live.token;
      acknowledgement.complete();
      await hardStop;
      expect(live.active, true);
      expect(live.phase, CameraLivePhase.watching);
      expect(live.session, 'session-two');
      expect(live.watchId, watch);
      expect(live.token, token);
      expect(live.error, isNull);
      expect(core.connected, true);
      expect(core.activeWatch, watch);
      expect(core.cancelledJobs, [cameraJob]);
      expect(core.calls, isNot(contains('camera.live.stop')));
    });
    test('Stop drains a held discovery poll without accepting another photo or closing its session', () async {
      final live = state.controller;
      core.cancelClosesCamera = true;
      await live.start('project-one', '拍摄');
      final session = live.session;
      core.visible = [shot(2)];
      final gate = core.pollGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final polling = live.pollOnce();
      await untilLive(() => core.calls.contains('camera.live.poll'));
      final cameraJob = live.pendingCameraJob;
      var completed = false;
      final stopping = live.stop().then((_) => completed = true);
      await Future<void>.delayed(Duration.zero);
      expect(completed, false);
      expect(live.active, true);
      expect(live.working, true);
      expect(live.pendingCameraJob, cameraJob);
      expect(core.calls, isNot(contains('cancel')));
      gate.complete();
      await Future.wait([polling, stopping]);
      expect(live.phase, CameraLivePhase.stopped);
      expect(live.active, false);
      expect(core.downloads, 0);
      expect(state.registered, isEmpty);
      expect(core.connected, true);
      expect(
        (await core.call('camera.keepAlive', {'session': session}))['session'],
        session,
      );
      expect(core.calls, isNot(contains('cancel')));
      expect(core.calls, isNot(contains('project.live.observe')));
    });
    test('An explicit replacement can retire a draining stop without letting its old cleanup stop the new live session', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      final gate = core.downloadGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final polling = live.pollOnce();
      await untilLive(() => core.downloads == 1);
      final oldJob = live.pendingCameraJob;
      final stopping = live.stop();
      expect(live.pendingCameraJob, oldJob);
      expect(live.connectionLost(expectedSession: 'session-one'), true);
      core.session = 'session-two';
      core.visible = [];
      core.downloadGate = null;
      await live.start('project-one', '继续拍摄', resume: true);
      final newWatch = live.watchId, newToken = live.token;
      gate.complete();
      await Future.wait([polling, stopping]);
      expect(live.active, true);
      expect(live.working, false);
      expect(live.phase, CameraLivePhase.watching);
      expect(live.session, 'session-two');
      expect(live.watchId, newWatch);
      expect(live.token, newToken);
      expect(core.activeWatch, newWatch);
      expect(core.persistentActive, true);
      expect(state.registered, isEmpty);
      expect(core.calls, isNot(contains('camera.live.stop')));
      expect(core.calls, isNot(contains('project.live.stop')));
      expect(core.calls, isNot(contains('cancel')));
    });
    test('A draining stop skips its old watch when Native has already replaced the camera session', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      final gate = core.pollGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final polling = live.pollOnce();
      await untilLive(() => core.calls.contains('camera.live.poll'));
      final stopping = live.stop();
      core.session = 'session-two';
      core.activeWatch = 'watch-new-native-session';
      gate.complete();
      await Future.wait([polling, stopping]);
      expect(live.active, false);
      expect(live.phase, CameraLivePhase.stopped);
      expect(core.connected, true);
      expect(core.activeWatch, 'watch-new-native-session');
      expect(core.calls, isNot(contains('camera.live.stop')));
      expect(core.calls, isNot(contains('cancel')));
    });
    test('Owner changes invalidate in-flight work before registration or project commit', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadGate = Completer<void>();
      final running = live.pollOnce();
      while (core.downloads == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      state.changeOwner();
      core.downloadGate!.complete();
      await running;
      await live.stop();
      await Future<void>.delayed(Duration.zero);
      expect(live.active, false);
      expect(state.registered, isEmpty);
      expect(core.completed, isEmpty);
    });
    test('An inactive permission overlay preserves the active receive and never cancels its camera job', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadGate = Completer<void>();
      final running = live.pollOnce();
      while (core.downloads == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      live.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(core.calls, isNot(contains('cancel')));
      expect(live.active, isTrue);
      core.downloadGate!.complete();
      await running;
      expect(live.completed, 1);
      expect(state.registered, hasLength(1));
      expect(core.calls, isNot(contains('camera.live.stop')));
    });
    test(
      'Switching projects commits the in-flight photo to the old project',
      () async {
        final live = state.controller;
        await live.start('project-one', '棚拍人像');
        core.visible = [shot(2), shot(3)];
        final download = core.downloadGate = Completer<void>();
        final polling = live.pollOnce();
        await untilLive(() => core.downloads == 1);

        final switching = live.stopAfterCurrentFile(
          expectedOwner: live.currentOwner,
          expectedProjectId: 'project-one',
        );
        await Future<void>.delayed(Duration.zero);
        expect(live.active, isTrue);
        expect(core.calls, isNot(contains('project.live.stop')));

        download.complete();
        await polling;
        expect(await switching, isTrue);
        expect(core.downloads, 1);
        expect(core.completed.values.single['projectId'], 'project-one');
        expect(state.registered, hasLength(1));
        expect(
          core.calls.indexOf('project.live.commit'),
          lessThan(core.calls.indexOf('project.live.stop')),
        );
        expect(core.cancelledJobs, isEmpty);
        expect(core.connected, isTrue);
        expect(live.active, isFalse);
      },
    );
    for (final transport in ['usb', 'wifi']) {
      test(
        'Unprotected $transport background drains and commits a download before pausing discovery',
        () async {
          core.transport = transport;
          core.nikonSendQueue = transport == 'wifi';
          core.cancelClosesCamera = true;
          core.usePreset = false;
          final live = state.controller;
          await live.start('project-one', '拍摄');
          core.visible = [shot(2), shot(3)];
          core.downloadGate = Completer<void>();
          final polling = live.pollOnce();
          await untilLive(() => core.downloads == 1);
          live.didChangeAppLifecycleState(AppLifecycleState.paused);
          core.downloadGate!.complete();
          await polling;
          expect(core.cancelledJobs, isEmpty);
          expect(core.connected, true);
          expect(core.downloads, 1);
          expect(live.completed, 1);
          expect(live.phase, CameraLivePhase.paused);
          expect(core.calls, isNot(contains('camera.live.ack')));
          final watch = live.watchId;
          live.didChangeAppLifecycleState(AppLifecycleState.resumed);
          await live.pollOnce();
          expect(core.downloads, 2);
          expect(live.completed, 2);
          expect(state.registered, hasLength(2));
          expect(core.visible, isEmpty);
          expect(live.watchId, watch);
          expect(core.cancelledJobs, isEmpty);
        },
      );
    }
    test('An in-flight poll drains in background without downloading its new candidate', () async {
      final live = state.controller;
      core.cancelClosesCamera = true;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.pollGate = Completer<void>();
      final polling = live.pollOnce();
      await untilLive(() => core.calls.contains('camera.live.poll'));
      live.didChangeAppLifecycleState(AppLifecycleState.paused);
      core.pollGate!.complete();
      await polling;
      expect(core.downloads, 0);
      expect(core.pending, hasLength(1));
      expect(core.cancelledJobs, isEmpty);
      live.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await live.pollOnce();
      expect(live.completed, 1);
      expect(core.connected, true);
    });
    test('Going to background while arming retains the original watch and project lease', () async {
      final live = state.controller;
      core.watchGate = Completer<void>();
      final arming = live.start('project-one', '拍摄');
      await untilLive(() => core.calls.contains('camera.live.start'));
      live.didChangeAppLifecycleState(AppLifecycleState.paused);
      core.watchGate!.complete();
      await arming;
      expect(live.phase, CameraLivePhase.paused);
      expect(live.active, true);
      expect(core.cancelledJobs, isEmpty);
      live.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await live.pollOnce();
      expect(core.calls.where((op) => op == 'camera.live.start'), hasLength(1));
      expect(
        core.calls.where((op) => op == 'project.live.start'),
        hasLength(1),
      );
      expect(live.phase, CameraLivePhase.watching);
    });
    for (final retired in [false, true]) {
      test(
        'Foreground recovery verifies journal, continues Nikon queue and deduplicates receipts (retired=$retired)',
        () async {
          final live = state.controller;
          core.nikonSendQueue = true;
          await live.start('project-one', '拍摄');
          core.visible = [shot(2)];
          await live.pollOnce();
          live.didChangeAppLifecycleState(AppLifecycleState.paused);
          if (retired) {
            expect(live.connectionLost(expectedSession: live.session), true);
          }
          core.session = 'session-two';
          if (retired) {
            expect(live.connectionRestored(session: core.session), true);
          }
          live.didChangeAppLifecycleState(AppLifecycleState.resumed);
          final restored = await live.resumeAfterReconnect(
            core.status(),
            previousSession: 'session-one',
          );
          expect(restored, true);
          expect(core.lastStart['cursor'], core.cursor);
          expect(core.lastStart['queueScope'], 'newPhotos');
          expect(live.session, 'session-two');
          core.visible = [shot(2), shot(3, raw: true)];
          await live.pollOnce();
          expect(live.completed, 2);
          expect(core.downloads, 2);
          expect(state.registered, hasLength(2));
          expect(
            await live.resumeAfterReconnect(
              core.status(),
              previousSession: 'session-one',
            ),
            false,
          );
        },
      );
    }
    test('Other camera, untrusted identity and a manually stopped producer cannot auto-resume', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      expect(live.connectionLost(expectedSession: live.session), true);
      core.session = 'session-two';
      for (final change in [
        {'cameraId': 'another-camera'},
        {'trustedCamera': false},
        {'session': 'session-one'},
      ]) {
        expect(
          await live.resumeAfterReconnect({
            ...core.status(),
            ...change,
          }, previousSession: 'session-one'),
          false,
        );
      }
      await live.stop();
      expect(
        await live.resumeAfterReconnect(
          core.status(),
          previousSession: 'session-one',
        ),
        false,
      );
      expect(core.calls.where((op) => op == 'camera.live.start'), hasLength(1));
    });
    test('Automatic recovery rejects a journal that has since acquired a different watch', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      expect(live.connectionLost(expectedSession: live.session), true);
      core.session = 'session-two';
      core.activeWatch = 'another-run';
      expect(
        await live.resumeAfterReconnect(
          core.status(),
          previousSession: 'session-one',
        ),
        false,
      );
      expect(core.calls.where((op) => op == 'camera.live.start'), hasLength(1));
    });
    test('Background pauses discovery; foreground reconciliation receives missed notifications', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      live.didChangeAppLifecycleState(AppLifecycleState.paused);
      core.visible = [shot(2)];
      final count = core.calls.length;
      await live.pollOnce();
      expect(core.calls, hasLength(count));
      expect(live.phase, CameraLivePhase.paused);
      live.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await live.pollOnce();
      expect(live.completed, 1);
      expect(core.exports, 1);
    });
    test('Receipt from an old watch never enters the album and blocks automatic retry', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.corruptReceipt = 'old-watch';
      await live.pollOnce();
      expect(live.phase, CameraLivePhase.blocked);
      expect(state.registered, isEmpty);
      expect(core.completed, isEmpty);
      await live.pollOnce();
      expect(core.downloads, 1);
    });
    test('An existing durable producer requires explicit resume', () async {
      core.persistentActive = true;
      final live = state.controller;
      await live.start('project-one', '拍摄');
      expect(live.active, false);
      expect(core.calls, isNot(contains('camera.live.start')));
      await live.start('project-one', '拍摄', resume: true);
      expect(live.active, true);
      expect(core.lastStart['cursor'], core.cursor);
    });
    test(
      'Stopping during watch creation compensates its late native success',
      () async {
        core.watchGate = Completer<void>();
        final starting = state.controller.start('project-one', '拍摄');
        while (core.activeWatch.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        final stopping = state.controller.stop();
        expect(state.controller.phase, CameraLivePhase.stopping);
        expect(state.controller.active, true);
        core.watchGate!.complete();
        await Future.wait([starting, stopping]);
        expect(core.activeWatch, isEmpty);
        expect(core.persistentActive, false);
        expect(state.controller.active, false);
        expect(core.connected, true);
        expect(core.calls, isNot(contains('cancel')));
      },
    );
    test('Stopping during durable start compensates its late token and active journal', () async {
      core.projectGate = Completer<void>();
      final starting = state.controller.start('project-one', '拍摄');
      while (!core.persistentActive) {
        await Future<void>.delayed(Duration.zero);
      }
      final stopping = state.controller.stop();
      core.projectGate!.complete();
      await Future.wait([starting, stopping]);
      expect(core.persistentActive, false);
      expect(state.controller.active, false);
      expect(state.registered, isEmpty);
    });
    test('A lost cancel response still retires the durable producer', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.mediaGate = Completer<void>();
      core.cancelFails = true;
      final running = live.pollOnce();
      await untilLive(() => core.calls.contains('media.info'));
      final stopping = live.stop();
      expect(core.calls, contains('cancel'));
      core.mediaGate!.complete();
      await Future.wait([running, stopping]);
      expect(core.persistentActive, false);
      expect(state.registered, isEmpty);
      expect(core.calls, contains('project.live.stop'));
    });
    test('A connected camera verification error pauses instead of redownloading forever', () async {
      final live = state.controller;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadFails = true;
      await live.pollOnce();
      await live.pollOnce();
      expect(live.phase, CameraLivePhase.blocked);
      expect(core.downloads, 1);
      core.downloadFails = false;
      await live.retry();
      expect(live.completed, 1);
      expect(core.exports, 1);
    });
    test('No default preset receives originals; later defaults only affect new candidates', () async {
      final live = state.controller;
      core.usePreset = false;
      await live.start('project-one', '拍摄');
      core.visible = [shot(2)];
      core.downloadGate = Completer<void>();
      final receiving = live.pollOnce();
      while (core.downloads == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      core.usePreset = true;
      core.downloadGate!.complete();
      await receiving;
      expect(live.completed, 1);
      expect(core.exports, 0);
      expect(state.registered, hasLength(1));
      core.downloadGate = null;
      core.visible = [shot(3)];
      await live.pollOnce();
      expect(live.completed, 2);
      expect(core.exports, 1);
      expect(state.registered, hasLength(2));
    });
    testWidgets('Starting without a default preset remains available', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: Scaffold(
            body: CameraLiveCard(
              state: state,
              projectId: 'project-one',
              projectName: '拍摄',
              hasPreset: false,
            ),
          ),
        ),
      );
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '开始边拍边传'),
      );
      expect(button.onPressed, isNotNull);
      expect(find.text('未启用自动套用，接收的原图会保留。'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets(
      'Disconnected live capture offers reconnection without discarding its journal',
      (tester) async {
        final live = state.controller;
        await live.start('project-one', '拍摄');
        core.connected = false;
        await live.pollOnce();
        var opened = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            home: Scaffold(
              body: CameraLiveCard(
                state: state,
                projectId: 'project-one',
                projectName: '拍摄',
                hasPreset: true,
                onConnect: () async {
                  opened = true;
                  return false;
                },
              ),
            ),
          ),
        );
        await tester.tap(find.text('连接相机'));
        await tester.pump();
        expect(opened, true);
        expect(live.active, false);
        expect(core.persistentActive, true);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
    testWidgets(
      'Live reception card fits a narrow screen with large text and exposes stop',
      (tester) async {
        final live = state.controller;
        await live.start('project-one', '很长的拍摄项目名称');
        live.phase = CameraLivePhase.receiving;
        live.name = 'DSC_连续拍摄长文件名.JPG';
        live.total = 4096;
        live.received = 2048;
        await tester.binding.setSurfaceSize(const Size(320, 568));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: SingleChildScrollView(
                  child: CameraLiveCard(
                    state: state,
                    projectId: 'project-one',
                    projectName: '拍摄',
                    hasPreset: true,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('2.0 KB / 4.0 KB'), findsOneWidget);
        expect(find.text('停止边拍边传'), findsOneWidget);
        expect(tester.getSize(find.byType(Card)).width, 320);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
