import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'camera_live.dart';
import 'capture_plans.dart' show capturePlanNotice, promoteCaptureStars;
import 'camera_downloads.dart';
import 'camera_foreground_recovery.dart';
import 'camera_location.dart';
import 'connection_protection.dart';
import 'raw_appearance.dart';

part 'ai_photo_links.dart';

typedef Json = Map<String, dynamic>;
Json object(Object? value) => Map<String, dynamic>.from(value! as Map);

class AppFailure implements Exception {
  const AppFailure(this.message, {this.details});
  final String message;
  final Object? details;
  @override
  String toString() => message;
}

class HueviaCore {
  static const channel = MethodChannel('cc.huevia/core');
  static const events = EventChannel('cc.huevia/events');
  static final progress = events.receiveBroadcastStream();
  Stream<dynamic> get operationProgress => progress;
  Stream<dynamic> get galleryChanges => progress.where(
    (event) => event is Map && event['kind'] == 'galleryChanged',
  );
  String root = '';
  String platform = '';
  Json schema = {};
  final previewRevision = ValueNotifier<int>(0);
  final editRevision = ValueNotifier<int>(0);
  int publicImageGeneration = 0;
  bool customTemplate = false;
  final List<Json> recentOperations = [];
  bool Function(String method, Json arguments)? activationPermit;
  bool get businessEnabled =>
      activationPermit?.call('business', const {}) ?? true;
  final _closingDrafts = <(String, String), Future<void>>{};

  Future<void> queueClosingDraft(
    String path,
    String owner,
    Future<void> Function() write,
  ) {
    final key = (path, owner);
    final previous = _closingDrafts[key] ?? Future<void>.value();
    final result = previous.then((_) => write());
    late final Future<void> settled;
    settled = result
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_closingDrafts[key], settled)) {
            _closingDrafts.remove(key);
          }
        });
    _closingDrafts[key] = settled;
    return result;
  }

  Future<void> waitForClosingDraft(String path, String owner) async {
    final key = (path, owner);
    var pending = _closingDrafts[key];
    while (pending != null) {
      await pending;
      pending = _closingDrafts[key];
    }
  }

  Future<void> requestUsbPermission(String id) async {
    await _invoke('cameraUsbPermission', {'id': id});
  }

  Future<void> requestCameraWifiPermission() async {
    await _invoke('cameraWifiPermission', {});
  }

  static const _cameraDiscovery = MethodChannel('cc.huevia/camera-discovery');

  Future<List<Json>> discoverHotspotCameras(String request) async {
    if (!businessEnabled) throw const AppFailure('请先完成激活后继续使用。');
    try {
      final result = await _cameraDiscovery.invokeListMethod<dynamic>(
        'search',
        {'request': request},
      );
      return (result ?? []).whereType<Map>().map(object).toList();
    } on PlatformException catch (failure) {
      throw AppFailure(failure.message ?? '搜索相机失败，请重试。');
    } on MissingPluginException {
      throw const AppFailure('当前安装包尚未提供相机自动搜索，请安装完整版本。');
    }
  }

  Future<void> cancelHotspotSearch(String request) =>
      _cameraDiscovery.invokeMethod<void>('cancel', {'request': request});

  Future<void> openPublishedPhoto(String uri) async {
    await _invoke('openPublishedPhoto', {'uri': uri});
  }

  Future<void> openCameraSettings() =>
      channel.invokeMethod<void>('cameraSettings');
  Future<void> initialize() async {
    final response = await _invoke('initialize', {});
    root = response['root'] as String;
    platform = response['platform'] as String? ?? '';
    schema = object(response['schema']);
    try {
      await call('media.templateInfo');
    } catch (_) {
      /* Template preferences must not block opening the library. */
    }
  }

  Future<Json> _invoke(String method, Json arguments) async {
    if (activationPermit?.call(method, arguments) == false) {
      throw const AppFailure('请先完成激活后继续使用。');
    }
    try {
      final value = await channel.invokeMethod<String>(method, arguments);
      final decoded = jsonDecode(value ?? 'null');
      return decoded == null ? {} : object(decoded);
    } on PlatformException catch (error) {
      throw AppFailure(error.message ?? '操作未完成，请重试。', details: error.details);
    }
  }

  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'draft.load' && payload['path'] is String) {
      final owner = payload['owner'];
      await waitForClosingDraft(
        payload['path'] as String,
        owner is String ? owner : '',
      );
    }
    if (const {
      'account.login',
      'account.register',
      'account.qq',
      'account.logout',
    }.contains(operation)) {
      publicImageGeneration++;
    }
    final started = Stopwatch()..start();
    var status = 'failed';
    try {
      final result = await _invoke('request', {
        'operation': operation,
        'payload': jsonEncode(payload),
        'jobId': ?jobId,
      });
      if ([
        'media.templateSet',
        'media.templateReset',
        'media.templateInfo',
      ].contains(operation)) {
        customTemplate = result['custom'] == true;
        previewRevision.value++;
      }
      if (const {
        'draft.save',
        'photo.copy',
        'photo.copyUndo',
        'portrait.batchApply',
        'portrait.batchUndo',
      }.contains(operation)) {
        editRevision.value++;
      }
      status = 'complete';
      return result;
    } finally {
      recentOperations.add({
        'operation': RegExp(r'^[a-zA-Z][a-zA-Z0-9.]{0,63}$').hasMatch(operation)
            ? operation
            : 'invalid',
        'at': DateTime.now().toUtc().toIso8601String(),
        'elapsedMs': started.elapsedMilliseconds,
        'status': status,
      });
      if (recentOperations.length > 128) recentOperations.removeAt(0);
    }
  }

  Future<void> cancel(String jobId) =>
      channel.invokeMethod<void>('cancel', {'jobId': jobId});

  Future<Json?> pickFile({required bool preset}) async {
    final result = await _invoke('pickFile', {'preset': preset});
    if (result['cancelled'] == true) return null;
    final path = result['path'], name = result['name'], sha = result['sha256'];
    if (path is! String ||
        name is! String ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ||
        !p.isWithin(p.join(root, preset ? 'incoming' : 'originals'), path)) {
      throw const AppFailure('文件导入结果无效。');
    }
    return result;
  }

  /// A system URI has already been streamed into owned storage by the host.
  /// Validate the receipt before giving its path to any editing operation.
  Json receivedFile(Json value) {
    final preset = value['kind'] == 'preset';
    final path = value['path'], name = value['name'], sha = value['sha256'];
    if (!{'preset', 'photo'}.contains(value['kind']) ||
        root.isEmpty ||
        path is! String ||
        name is! String ||
        name.isEmpty ||
        name.length > 240 ||
        RegExp(r'[\x00-\x1f\x7f/\\]').hasMatch(name) ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ||
        !p.isWithin(p.join(root, preset ? 'incoming' : 'originals'), path) ||
        p.basenameWithoutExtension(path) != sha) {
      throw const AppFailure('外部文件导入结果无效，请重新选择文件。');
    }
    return value;
  }

  Future<Json?> pickSubmission({
    required String kind,
    required String owner,
  }) async {
    if (!{'ncp', 'preview'}.contains(kind) || owner.isEmpty) {
      throw const AppFailure('投稿文件类型或账号无效。');
    }
    final result = await _invoke('pickFile', {
      'preset': kind == 'ncp',
      'submissionKind': kind,
      'owner': owner,
    });
    if (result['cancelled'] == true) return null;
    final path = result['path'], name = result['name'], sha = result['sha256'];
    if (path is! String ||
        name is! String ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ||
        !p.isWithin(p.join(root, 'submission-incoming', owner), path)) {
      throw const AppFailure('投稿文件导入结果无效。');
    }
    return result;
  }

  Future<Json?> pickAvatar({
    required String owner,
    required String updatedAt,
  }) async {
    final result = await _invoke('pickAvatar', {
      'owner': owner,
      'updatedAt': updatedAt,
    });
    if (result['cancelled'] == true) return null;
    final path = result['path'],
        receipt = result['receipt'],
        sha = result['sha256'];
    if (path is! String ||
        receipt is! String ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ||
        !RegExp(r'^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$')
            .hasMatch(receipt) ||
        result['owner'] != owner ||
        result['updatedAt'] != updatedAt ||
        !p.isWithin(p.join(root, 'profile-pending', owner), path)) {
      throw const AppFailure('头像预览结果无效，请重新选择。');
    }
    return result;
  }

  Future<Json> galleryPermission() => _invoke('galleryPermission', {});
  Future<Json> gallerySavePermission() => _invoke('gallerySavePermission', {});

  /// Originals stream to private storage; RAW pixels never enter the UI heap.
  Future<String> importFile(XFile selected, {required bool preset}) async {
    if (root.isEmpty) throw const AppFailure('应用尚未准备好。');
    final length = await selected.length();
    final limit = preset ? 1024 * 1024 : 1024 * 1024 * 1024;
    if (length < 1 || length > limit) throw const AppFailure('文件大小超出允许范围。');
    final filename = preset ? selected.name.trim() : selected.name;
    final extension = p.extension(filename).toLowerCase();
    final allowed = preset
        ? {'.ncp', '.np2', '.np3'}
        : {
            '.jpg',
            '.jpeg',
            '.png',
            '.heic',
            '.heif',
            '.hif',
            '.webp',
            '.nef',
            '.nrw',
            '.dng',
            '.arw',
            '.cr2',
            '.cr3',
            '.raf',
            '.rw2',
            '.orf',
            '.pef',
            '.srw',
          };
    final extensionlessPreset = preset && !filename.contains('.');
    if (!allowed.contains(extension) && !extensionlessPreset) {
      throw const AppFailure('请选择受支持的文件格式。');
    }
    final directory = Directory(p.join(root, preset ? 'inbox' : 'originals'));
    await directory.create(recursive: true);
    final temporary = File(
      p.join(
        directory.path,
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}.part',
      ),
    );
    final sink = temporary.openWrite();
    var received = 0;
    try {
      await for (final bytes in selected.openRead()) {
        received += bytes.length;
        if (received > limit || received > length) {
          throw const AppFailure('文件在读取时发生变化。');
        }
        sink.add(bytes);
      }
      await sink.flush();
      await sink.close();
      if (received != length) throw const AppFailure('文件读取不完整。');
      final hash = (await sha256.bind(temporary.openRead()).first).toString();
      final target = File(p.join(directory.path, '$hash$extension'));
      if (await target.exists()) {
        if ((await sha256.bind(target.openRead()).first).toString() != hash) {
          throw const AppFailure('已有文件校验失败。');
        }
        await temporary.delete();
      } else {
        await temporary.rename(target.path);
      }
      return target.path;
    } catch (_) {
      await sink.close();
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
  }
}

class Preset {
  const Preset(this.data, {this.online = false});
  final Json data;
  final bool online;
  bool get pinned => !online && data['pinned'] == true;
  String get id => data['id'] as String;
  String get name => (data[online ? 'name' : 'displayName'] ?? '') as String;
  String get cameraName => data['cameraName'] as String? ?? '';
  String get category => (data['category'] ?? '') as String;
  String get format => (data['fileFormat'] ?? 'NCP') as String;
  String get description => (data['description'] ?? '') as String;
  String get author => (data['authorName'] ?? '') as String;
  String get preview =>
      (data[online ? 'previewUrl' : 'previewUri'] ?? '') as String;
}

typedef PopularPresets = ({List<Preset> items, bool featured});

class Photo {
  const Photo(this.path, this.name, this.info);
  final String path, name;
  final Json info;
  String get id => p.basename(path);
  String get editorLocation => '/photo/${Uri.encodeComponent(id)}';
  String get starKey => 'f:${sha256.convert(utf8.encode(id))}';
  Json toJson() => {'path': path, 'name': name, 'info': info};
  factory Photo.fromJson(Json json) => Photo(
    json['path'] as String,
    json['name'] as String,
    object(json['info']),
  );
}

class Recipe {
  static const defaultAdjustmentValue = 0;

  Recipe({Json? data})
    : data = data == null
          ? {
              'schema': 1,
              'presetId': '',
              'strength': 100,
              'values': List.filled(17, defaultAdjustmentValue),
            }
          : object(jsonDecode(jsonEncode(data)));
  final Json data;
  List<int> get values => List<int>.from(data['values'] as List);
  Recipe clone() => Recipe(data: data);
  void setValue(int index, int value) {
    final next = values;
    next[index] = value;
    data['values'] = next;
  }
}

class AppState extends ChangeNotifier {
  PopularPresets? _popularPresets;
  DateTime? _popularFetchedAt;
  Future<PopularPresets>? _popularRequest;
  void Function(String sha256, String kind)? presetActivityReporter;

  Future<PopularPresets> loadPopularPresets({bool refresh = false}) {
    final pending = _popularRequest;
    if (pending != null) return pending;
    final previous = _popularPresets;
    final fetchedAt = _popularFetchedAt;
    final now = DateTime.now();
    if (!refresh &&
        previous != null &&
        fetchedAt != null &&
        !now.isBefore(fetchedAt) &&
        now.difference(fetchedAt) < const Duration(minutes: 5)) {
      return Future.value(previous);
    }
    return _popularRequest = _fetchPopularPresets();
  }

  Future<PopularPresets> _fetchPopularPresets() async {
    try {
      final data = await core.call('community.get', {
        'path': '/community/popular',
      });
      final raw = data['items'];
      if (raw is! List || raw.length > 40 || data['featured'] is! bool) {
        throw const AppFailure('热门预设资料无效，请重试。');
      }
      final rows = <Preset>[];
      for (final value in raw) {
        final row = object(value);
        if (row['id'] is! String || row['name'] is! String) {
          throw const AppFailure('热门预设资料无效，请重试。');
        }
        final author = row['author'];
        rows.add(
          Preset({
            ...row,
            if (author is Map && author['nickname'] is String)
              'authorName': author['nickname'],
          }, online: true),
        );
      }
      final result = (
        items: List<Preset>.unmodifiable(rows),
        featured: data['featured'] == true,
      );
      _popularPresets = result;
      _popularFetchedAt = DateTime.now();
      return result;
    } finally {
      _popularRequest = null;
    }
  }

  void reportPresetActivity(Object? sha256, String kind) {
    if (sha256 is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256)) {
      presetActivityReporter?.call(sha256, kind);
    }
  }

  void reportPresetUse(Json recipe) {
    final strength = recipe['strength'];
    if (strength is num && strength > 0) {
      reportPresetActivity(recipe['presetId'], 'use');
    }
  }

  String get signedInOwner => session['logoutPending'] == true
      ? ''
      : session['user']?['id'] as String? ?? '';

  Future<void> downloadOnlinePreset(Preset preset, String owner) async {
    if (owner.isEmpty) {
      throw const AppFailure('请登录后保存到我的预设。');
    }
    if (signedInOwner != owner) {
      throw const AppFailure('登录状态已变化，请重新保存。');
    }
    final result = await core.call('online.download', {
      'preset': preset.data,
      'owner': owner,
    });
    if (signedInOwner == owner && result['added'] == true) {
      reportPresetActivity(preset.data['sha256'], 'download');
    }
  }

  final cameraVisible = ValueNotifier<bool>(false);
  late final cameraRecovery = CameraForegroundRecovery(this);
  CameraLive? _cameraLive;
  CameraLive get cameraLive => _cameraLive ??= CameraLive(this);
  String? get cameraReceptionSession => _cameraLive?.session;
  Future<void> resumeCameraReception(
    Json status,
    String previousSession,
  ) async {
    await _cameraLive?.resumeAfterReconnect(
      status,
      previousSession: previousSession,
    );
  }

  bool get cameraLiveActive => _cameraLive?.active ?? false;
  CameraDownloads? _cameraDownloads;
  CameraDownloads get cameraDownloads =>
      _cameraDownloads ??= CameraDownloads(this);
  bool get cameraDownloadsActive => _cameraDownloads?.busy ?? false;
  CameraLocationSession? _cameraLocation;
  CameraLocationSession get cameraLocation =>
      _cameraLocation ??= CameraLocationSession(connectionProtection);
  Future<void> stopCameraLocation() async {
    await _cameraLocation?.stopForCameraConnection();
  }

  bool _cameraManualTransfer = false;
  Object? _cameraManualLease;
  String _cameraManualSession = '';
  Future<void> Function({required bool preserveConnection})? _cameraManualStop;
  bool get cameraManualTransferActive => _cameraManualTransfer;
  bool claimCameraTransfer({
    String session = '',
    Future<void> Function({required bool preserveConnection})? onStop,
  }) {
    if (_cameraManualTransfer || cameraLiveActive || cameraDownloadsActive) {
      return false;
    }
    _cameraManualTransfer = true;
    _cameraManualLease = Object();
    _cameraManualSession = session;
    _cameraManualStop = onStop;
    notifyListeners();
    return true;
  }

  void releaseCameraTransfer() {
    if (_cameraManualTransfer) {
      _cameraManualTransfer = false;
      _cameraManualLease = null;
      _cameraManualSession = '';
      _cameraManualStop = null;
      notifyListeners();
    }
  }

  Future<void> stopCameraManualTransfer({
    String? expectedSession,
    bool preserveConnection = false,
  }) async {
    final lease = _cameraManualLease, stop = _cameraManualStop;
    if (lease == null ||
        stop == null ||
        expectedSession != null && expectedSession != _cameraManualSession) {
      return;
    }
    final released = Completer<void>();
    void changed() {
      if (!identical(_cameraManualLease, lease) && !released.isCompleted) {
        released.complete();
      }
    }

    addListener(changed);
    try {
      final stopping = stop(preserveConnection: preserveConnection);
      if (preserveConnection) {
        // The active USB PTP request already has native I/O deadlines.
        await stopping;
        changed();
        await released.future;
        return;
      }
      await stopping.timeout(const Duration(seconds: 2));
      changed();
      await released.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      throw const AppFailure('上一张照片仍在保存或结束，请稍后重试连接。');
    } finally {
      removeListener(changed);
    }
  }

  CameraConnectionProtection? _connectionProtection;
  CameraConnectionProtection get connectionProtection =>
      _connectionProtection ??= CameraConnectionProtection(core);
  @override
  void dispose() {
    cameraRecovery.forget();
    _cameraLive?.dispose();
    _cameraDownloads?.dispose();
    _cameraLocation?.dispose();
    _connectionProtection?.dispose();
    cameraVisible.dispose();
    super.dispose();
  }

  AppState(this.core);
  final HueviaCore core;
  bool ready = false;
  bool cameraRaw = false;
  String? failure;
  List<Preset> presets = [];
  // Keep working images in the same atomic index as their originals, but
  // only expose album entries to pickers, galleries and list navigation.
  List<Photo> _photoIndex = [];
  List<Photo>? _albumPhotos;
  final _activeAi = <(String, String), Photo>{};
  List<Photo> get photos => _albumPhotos ?? _photoIndex;
  set photos(List<Photo> value) {
    _photoIndex = value;
    _activeAi.clear();
    var hidden = false;
    for (final photo in value) {
      final link = photo.info[_aiSourceKey];
      if (link is! Map) continue;
      if (AiPhotoSource.hidden(photo)) hidden = true;
      final id = link['id'], account = link['owner'];
      if (link['active'] == true && id is String && account is String) {
        _activeAi[(id, account)] = photo;
      }
    }
    _albumPhotos = hidden
        ? value.where((p) => !AiPhotoSource.hidden(p)).toList()
        : null;
  }

  Photo? activeAiResult(Photo original, String owner, {String? sourceSha}) {
    if (_activeAi.isEmpty ||
        session['logoutPending'] == true ||
        (session['user']?['id'] ?? '') != owner) {
      return null;
    }
    final result = _activeAi[(original.id, _aiOwner(owner))];
    if (result == null ||
        result.path == original.path ||
        sourceSha != null && result.info[_aiSourceKey]['sha'] != sourceSha) {
      return null;
    }
    return File(result.path).existsSync() ? result : null;
  }

  Set<String> starredPhotos = {};
  Json session = {};
  int _sessionRevision = 0, _sessionRefresh = 0, _libraryRefresh = 0;
  Json uiPreferences = {};
  String? uiPreferencesWarning;
  bool get showPresetCameraNames =>
      uiPreferences['showPresetCameraNames'] == true;
  final _presetCameraNames = <(String, String, String), Future<String>>{};
  Future<void> _onlineCameraNames = Future.value();

  Future<String> loadPresetCameraName({
    Preset? preset,
    String presetId = '',
    String sourcePath = '',
    String projectId = '',
  }) {
    final online = preset?.online == true;
    final id = preset?.id ?? presetId;
    if (id.isEmpty && sourcePath.isEmpty) return SynchronousFuture('');
    final owner = session['user']?['id'] as String? ?? '';
    final operation = online
        ? 'online.cameraName'
        : projectId.isNotEmpty
        ? 'project.presetCameraName'
        : 'library.cameraName';
    final identity = online
        ? (preset!.data['sha256'] as String? ?? id)
        : sourcePath.isNotEmpty
        ? sourcePath
        : projectId.isNotEmpty
        ? '$projectId/$id'
        : id;
    final key = (online ? '' : owner, operation, identity);
    final existing = _presetCameraNames.remove(key);
    if (existing != null) {
      _presetCameraNames[key] = existing;
      return existing;
    }
    Future<String> read() async {
      if (!showPresetCameraNames) throw const AppFailure('机内名称显示已关闭。');
      final result = await core.call(
        operation,
        online
            ? {'preset': preset!.data}
            : {
                'owner': owner,
                'id': id,
                if (projectId.isNotEmpty) 'projectId': projectId,
                if (sourcePath.isNotEmpty) 'path': sourcePath,
              },
      );
      return result['cameraName'] as String? ?? '';
    }

    final task = online ? _onlineCameraNames.then((_) => read()) : read();
    late final Future<String> handled;
    handled = task.onError((Object _, StackTrace _) {
      if (identical(_presetCameraNames[key], handled)) {
        _presetCameraNames.remove(key);
      }
      return '';
    });
    if (online) _onlineCameraNames = handled.then<void>((_) {});
    _presetCameraNames[key] = handled;
    if (_presetCameraNames.length > 512) {
      _presetCameraNames.remove(_presetCameraNames.keys.first);
    }
    return handled;
  }

  Future<void> _uiCommit = Future.value();
  Future<void> saveUiPreferences(Json patch) {
    // View state is optional for a standalone/test view with no private root.
    if (core.root.isEmpty) return Future.value();
    final next = _uiCommit.then((_) async {
      try {
        uiPreferences = await core.call('ui.preferences.set', patch);
        uiPreferencesWarning = null;
        notifyListeners();
      } catch (failure) {
        uiPreferencesWarning = '界面设置暂未保存，重启后可能恢复为上次设置。';
        notifyListeners();
        rethrow;
      }
    });
    _uiCommit = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> _photoCommit = Future.value();
  Future<T> _serialPhotos<T>(Future<T> Function() operation) {
    final next = _photoCommit.then((_) => operation());
    _photoCommit = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return next;
  }

  Future<T> withPhotoTransaction<T>(Future<T> Function() operation) =>
      _serialPhotos(operation);

  Future<void> removePhotos(
    Set<String> paths, {
    Future<void> Function()? deleteOriginals,
  }) => _serialPhotos(() async {
    if (deleteOriginals != null) await deleteOriginals();
    final removed = paths.map(p.basename).toSet();
    final next = [
      for (final photo in _photoIndex)
        if (!paths.contains(photo.path))
          if (AiPhotoSource.linked(photo) &&
              removed.contains(photo.info[_aiSourceKey]['id']))
            _deselectAiPhoto(photo)
          else
            photo,
    ];
    await _persistPhotos(next);
    photos = next;
    notifyListeners();
  });

  Future<void> initialize() async {
    failure = null;
    notifyListeners();
    try {
      await core.initialize();
      try {
        uiPreferences = await core.call('ui.preferences.get');
        uiPreferencesWarning = null;
      } catch (error) {
        uiPreferencesWarning = '$error';
      }
      await refreshLibrary();
      final request = ++_sessionRefresh, revision = _sessionRevision;
      final restored = await core.call('account.current');
      if (request == _sessionRefresh && revision == _sessionRevision) {
        _sessionRevision++;
        _setSession(restored);
      }
      if (core.platform == 'android' || core.platform == 'ios') {
        await connectionProtection.initialize();
        try {
          await cameraDownloads.restore();
        } catch (_) {
          /* Original files remain accessible while a queue is unavailable. */
        }
      }
      final index = File(p.join(core.root, 'photos-index.json'));
      if (await index.exists()) {
        final value = jsonDecode(await index.readAsString()) as List;
        photos = value
            .map((row) => restorePhoto(object(row)))
            .where(
              (photo) =>
                  p.isWithin(p.join(core.root, 'originals'), photo.path) &&
                  File(photo.path).existsSync(),
            )
            .toList();
      }
      ready = true;
    } catch (error) {
      failure = '$error';
    }
    notifyListeners();
  }

  Future<void> refreshLibrary() async {
    final request = ++_libraryRefresh, revision = _sessionRevision;
    final value = await core.call('library.list');
    if (request != _libraryRefresh || revision != _sessionRevision) return;
    presets = (value['items'] as List)
        .map((row) => Preset(object(row)))
        .toList();
    notifyListeners();
  }

  Future<void> pinPreset(Preset preset, bool pinned) async {
    final owner = session['user']?['id'] as String? ?? '';
    await core.call('library.pin', {
      'id': preset.id,
      'owner': owner,
      'pinned': pinned,
    });
    await refreshLibrary();
  }

  void acceptAuthenticatedSession(Json value) {
    final user = value['user'];
    if (user is! Map ||
        user['id'] is! String ||
        (user['id'] as String).isEmpty ||
        value['verified'] != true ||
        value['logoutPending'] == true) {
      throw const AppFailure('未取得有效登录状态，请重试登录。');
    }
    if (session['user']?['id'] != user['id']) presets = [];
    _sessionRevision++;
    _setSession(object(value));
    notifyListeners();
  }

  Future<void> refreshStars() async {
    final owner = signedInOwner;
    final value = await core.call('photo.stars');
    acceptPhotoStars(owner, List<String>.from(value['keys'] as List));
  }

  Future<void> starPhoto(Photo photo, bool starred) async {
    final owner = signedInOwner;
    final value = await core.call('photo.star', {
      'path': photo.path,
      'starred': starred,
    });
    acceptPhotoStars(owner, List<String>.from(value['keys'] as List));
  }

  void acceptPhotoStars(String owner, Iterable<String> keys) {
    if (session['logoutPending'] == true ||
        (session['user']?['id'] as String? ?? '') != owner) {
      return;
    }
    final next = keys.toSet();
    final added = next.difference(starredPhotos);
    starredPhotos = next;
    notifyListeners();
    if (added.isNotEmpty && core.root.isNotEmpty) {
      unawaited(
        promoteCaptureStars(this, added).catchError((Object error) {
          if (signedInOwner == owner) {
            capturePlanNotice(this).value = '星标已保存，出片等待恢复：$error';
          }
        }),
      );
    }
  }

  Photo restorePhoto(Json saved) {
    final row = object(saved), info = object(row['info']);
    String path(String value) {
      final restored = p.normalize(
        p.join(core.root, value.replaceAll('\\', '/')),
      );
      if (!p.isWithin(p.join(core.root, 'originals'), restored)) {
        throw const AppFailure('照片索引包含不属于原图库的路径。');
      }
      return restored;
    }

    if (row['relative'] == true) row['path'] = path(row['path'] as String);
    if (info['rawSourceRelative'] == true) {
      info['rawSource'] = path(info['rawSource'] as String);
      info.remove('rawSourceRelative');
    }
    row['info'] = info;
    return Photo.fromJson(row);
  }

  Future<void> importPreset(XFile selected) async {
    final owner = session['user']?['id'] as String? ?? '';
    final file = await core.importFile(selected, preset: true);
    await core.call('library.import', {
      'path': file,
      'name': selected.name.trim().isEmpty ? '导入预设' : selected.name,
      'owner': owner,
    });
    await refreshLibrary();
  }

  Future<Preset?> pickPreset() async {
    final owner = session['user']?['id'] as String? ?? '';
    final revision = _sessionRevision;
    bool sameOwner() =>
        revision == _sessionRevision &&
        session['logoutPending'] != true &&
        owner == (session['user']?['id'] as String? ?? '');
    final selected = await core.pickFile(preset: true);
    if (selected == null) return null;
    final result = await core.call('library.import', {
      'path': selected['path'],
      'name': selected['name'],
      'owner': owner,
    });
    if (!sameOwner()) return null;
    final raw = result['record'];
    if (raw is! Map || raw['id'] is! String || (raw['id'] as String).isEmpty) {
      throw const AppFailure('无法确认已导入的预设。');
    }
    final imported = Preset(object(raw));
    await refreshLibrary();
    if (!sameOwner()) return null;
    return presets.where((preset) => preset.id == imported.id).firstOrNull ??
        imported;
  }

  Future<Preset> receivePreset(Json receipt) async {
    final selected = core.receivedFile(receipt);
    if (selected['kind'] != 'preset') throw const AppFailure('请选择预设文件。');
    final owner = session['user']?['id'] as String? ?? '';
    final revision = _sessionRevision;
    final result = await core.call('library.import', {
      'path': selected['path'],
      'name': selected['name'],
      'owner': owner,
    });
    if (revision != _sessionRevision || session['logoutPending'] == true) {
      throw const AppFailure('账号已改变，请重新打开预设。');
    }
    final record = result['record'];
    if (record is! Map || record['id'] is! String) {
      throw const AppFailure('无法确认已导入的预设。');
    }
    final preset = Preset(object(record));
    await refreshLibrary();
    if (revision != _sessionRevision || session['logoutPending'] == true) {
      throw const AppFailure('账号已改变，请重新打开预设。');
    }
    return preset;
  }

  Future<Photo> receivePhoto(Json receipt) async {
    final selected = core.receivedFile(receipt);
    if (selected['kind'] != 'photo') throw const AppFailure('请选择照片文件。');
    final path = selected['path'] as String;
    final existing = photos.where((photo) => photo.path == path).firstOrNull;
    if (existing != null) return existing;
    final info = await core.call('media.info', {'path': path});
    return registerPhoto(path, selected['name'] as String, info);
  }

  Future<Photo?> pickPhoto() async {
    final selected = await core.pickFile(preset: false);
    if (selected == null) return null;
    final path = selected['path'] as String;
    final info = await core.call('media.info', {'path': path});
    return registerPhoto(path, selected['name'] as String, info);
  }

  void _setSession(Json value) {
    if (session['user']?['id'] != value['user']?['id'] ||
        value['logoutPending'] == true) {
      cameraRecovery.forget();
      unawaited(stopCameraLocation());
    }
    session = value;
  }

  Future<void> refreshSession() async {
    final request = ++_sessionRefresh, revision = _sessionRevision;
    final value = await core.call('account.current');
    if (request != _sessionRefresh || revision != _sessionRevision) return;
    _sessionRevision++;
    if (session['user']?['id'] != value['user']?['id']) presets = [];
    _setSession(value);
    notifyListeners();
    await refreshLibrary();
  }

  Future<Photo> importPhoto(
    XFile selected, {
    String? displayName,
    bool Function()? isCurrent,
    bool preserveExistingName = false,
    AiPhotoSource? aiSource,
  }) => _serialPhotos(() async {
    void checkImport() {
      if (isCurrent != null && !isCurrent()) throw const AppFailure('照片导入已取消。');
    }

    Future<void> persistImport(List<Photo> next) async {
      checkImport();
      await _persistPhotos(next);
      if (isCurrent != null && !isCurrent()) {
        await _persistPhotos(List<Photo>.from(_photoIndex));
        throw const AppFailure('照片导入已取消。');
      }
    }

    checkImport();
    final name = displayName ?? p.basename(selected.name);
    if (name.trim().isEmpty ||
        name.length > 240 ||
        RegExp(r'[\x00-\x1f\x7f/\\]').hasMatch(name)) {
      throw const AppFailure('照片名称无效。');
    }
    final path = await core.importFile(selected, preset: false);
    checkImport();
    final existing = _photoIndex.where((photo) => photo.path == path);
    if (aiSource != null) {
      final previous = existing.firstOrNull;
      if (path == aiSource.original.path) {
        throw const AppFailure('生成结果与原片相同。');
      }
      if (previous != null && !aiSource.matches(previous)) {
        throw const AppFailure('这张图片已在相册中，已保留原有照片和编辑。');
      }
      final info =
          previous?.info ?? await core.call('media.info', {'path': path});
      final result = Photo(path, previous?.name ?? name, {
        ...info,
        if (previous == null) 'addedAt': DateTime.now().millisecondsSinceEpoch,
        _aiSourceKey: aiSource.link,
      });
      // Commit the result and the selected version in one index write.
      final next = [
        result,
        for (final item in _photoIndex)
          if (item.path != path)
            aiSource.active(item) ? _deselectAiPhoto(item) : item,
      ];
      await persistImport(next);
      photos = next;
      notifyListeners();
      return result;
    }
    if (existing.isNotEmpty) {
      final current = existing.first;
      if (!AiPhotoSource.hidden(current) &&
          (preserveExistingName ||
              displayName == null ||
              current.name == name)) {
        return current;
      }
      final renamed = Photo(
        path,
        name,
        AiPhotoSource.hidden(current)
            ? {
                ...current.info,
                'aiAlbumCopy': true,
                'addedAt': DateTime.now().millisecondsSinceEpoch,
              }
            : current.info,
      );
      final next = AiPhotoSource.hidden(current)
          ? [renamed, ..._photoIndex.where((p) => p.path != path)]
          : _photoIndex
                .map((photo) => photo.path == path ? renamed : photo)
                .toList();
      await persistImport(next);
      photos = next;
      notifyListeners();
      return renamed;
    }
    final info = await core.call('media.info', {'path': path});
    checkImport();
    final photo = Photo(path, name, {
      ...info,
      'addedAt': DateTime.now().millisecondsSinceEpoch,
    });
    final next = [photo, ..._photoIndex];
    await persistImport(next);
    photos = next;
    notifyListeners();
    return photo;
  });

  Future<void> undoAiReplacement(
    Photo result,
    AiPhotoSource source, {
    required bool Function() isCurrent,
  }) => _setAiSelection(result, source, false, isCurrent: isCurrent);

  Future<void> restoreAiReplacement(
    Photo result,
    AiPhotoSource source, {
    required bool Function() isCurrent,
  }) => _setAiSelection(result, source, true, isCurrent: isCurrent);

  Future<void> _setAiSelection(
    Photo result,
    AiPhotoSource source,
    bool active, {
    required bool Function() isCurrent,
  }) => _serialPhotos(() async {
    final index = _photoIndex.indexWhere((item) => item.path == result.path);
    if (active) {
      if (index < 0 ||
          !source.matches(_photoIndex[index]) ||
          _photoIndex.any(source.active) ||
          !await File(result.path).exists()) {
        throw const AppFailure('AI 版本已变化，无法撤销还原。');
      }
    } else if (index < 0 || !source.active(_photoIndex[index])) {
      return;
    }
    if (!isCurrent()) throw const AppFailure('当前照片已变化，请重新打开。');
    final next = List<Photo>.of(_photoIndex);
    final saved = next[index];
    next[index] = active
        ? Photo(saved.path, saved.name, {
            ...saved.info,
            _aiSourceKey: source.link,
          })
        : _deselectAiPhoto(saved);
    await _persistPhotos(next);
    if (!isCurrent()) {
      await _persistPhotos(_photoIndex);
      throw const AppFailure('当前照片已变化，请重新打开。');
    }
    photos = next;
    notifyListeners();
  });

  Future<Photo> registerPhoto(
    String path,
    String name,
    Json info,
  ) => _serialPhotos(() async {
    if (!p.isWithin(p.join(core.root, 'originals'), path) ||
        !await File(path).exists()) {
      throw const AppFailure('照片文件不在应用原图库中。');
    }
    final existing = _photoIndex.where((photo) => photo.path == path);
    final previous = existing.firstOrNull;
    if (previous != null && !AiPhotoSource.hidden(previous)) return previous;
    final photo = Photo(path, name, {
      ...info,
      if (previous != null) ...{...previous.info, 'aiAlbumCopy': true},
      'addedAt': DateTime.now().millisecondsSinceEpoch,
    });
    final next = <Photo>[photo, ..._photoIndex.where((p) => p.path != path)];
    await _persistPhotos(next);
    photos = next;
    notifyListeners();
    return photo;
  });

  Future<Photo> updatePhoto(Photo photo, Json metadata) => _serialPhotos(
    () async {
      final index = _photoIndex.indexWhere((item) => item.path == photo.path);
      if (index < 0) throw const AppFailure('照片已不在资料库中。');
      final current = _photoIndex[index], next = List<Photo>.from(_photoIndex);
      final updated = Photo(current.path, current.name, {
        ...current.info,
        ...metadata,
      });
      next[index] = updated;
      await _persistPhotos(next);
      photos = next;
      notifyListeners();
      return updated;
    },
  );

  bool phonePhotoMatches(Photo photo, Json row) =>
      (photo.info['gallerySources'] as List? ?? const []).whereType<Map>().any(
        (source) =>
            source['id'] == row['id'] &&
            source['name'] == row['name'] &&
            source['bytes'] == row['bytes'] &&
            source['modified'] == row['modified'],
      );

  Future<Photo> linkPhonePhoto(Photo photo, Json row) async {
    if (phonePhotoMatches(photo, row)) return photo;
    final id = row['id'];
    if (id is! String || id.isEmpty || id.length > 2048) return photo;
    final sources = [
      ...((photo.info['gallerySources'] as List? ?? const [])
          .whereType<Map>()
          .where((source) => source['id'] != id)
          .take(15)
          .map(object)),
      {
        'id': id,
        'name': row['name'],
        'bytes': row['bytes'],
        'modified': row['modified'],
      },
    ];
    return updatePhoto(photo, {'gallerySources': sources});
  }

  Photo? workingPhotoFor(Photo raw) {
    final expected = rawAppearanceSettings(raw.info['lastDevelopment']);
    final candidates =
        photos
            .where(
              (photo) =>
                  photo.info['rawSource'] == raw.path &&
                  (expected['appearance'] != rawCameraReferenceAppearance ||
                      photo.info['rawColorStatus'] ==
                              rawCameraReferenceAppearance &&
                          photo.info['editingBase'] == 'RAW_LINEAR_16') &&
                  photo.info['development'] is Map &&
                  mapEquals(expected, object(photo.info['development'])),
            )
            .toList()
          ..sort(
            (a, b) => ((b.info['addedAt'] as num?) ?? 0).compareTo(
              (a.info['addedAt'] as num?) ?? 0,
            ),
          );
    return candidates.firstOrNull;
  }

  Future<void> savePhotos() =>
      _serialPhotos(() => _persistPhotos(List<Photo>.from(_photoIndex)));
  Future<void> _persistPhotos(List<Photo> snapshot) async {
    final temporary = File(
      p.join(
        core.root,
        'photos-index-${DateTime.now().microsecondsSinceEpoch}.part',
      ),
    );
    try {
      final records = snapshot.map((photo) {
        if (!p.isWithin(p.join(core.root, 'originals'), photo.path)) {
          throw const AppFailure('照片文件不在应用原图库中。');
        }
        final info = {...photo.info};
        final rawSource = info['rawSource'];
        if (rawSource is String &&
            p.isWithin(p.join(core.root, 'originals'), rawSource)) {
          info['rawSource'] = p
              .relative(rawSource, from: core.root)
              .replaceAll('\\', '/');
          info['rawSourceRelative'] = true;
        }
        return {
          ...photo.toJson(),
          'path': p.relative(photo.path, from: core.root).replaceAll('\\', '/'),
          'relative': true,
          'info': info,
        };
      }).toList();
      await temporary.writeAsString(jsonEncode(records), flush: true);
      await temporary.rename(p.join(core.root, 'photos-index.json'));
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}
