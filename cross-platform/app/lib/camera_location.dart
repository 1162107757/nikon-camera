import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connection_protection.dart';
import 'nikon_location_protocol.dart';
import 'theme.dart';

typedef _Camera = ({String id, String name});
typedef _PairedCamera = ({_Camera camera, String serial, Uint8List identity});

class CameraLocationSession extends ChangeNotifier with WidgetsBindingObserver {
  CameraLocationSession([this._protection]) {
    WidgetsBinding.instance.addObserver(this);
    _stopRevision = _protection?.stopRevision ?? 0;
    _protection?.addListener(_protectionChanged);
  }

  static const _native = MethodChannel('cc.huevia/camera-location');
  static const _events = EventChannel('cc.huevia/camera-location/events');
  static const _pairingKey = 'nikonLocationPairing.v1';
  static const _identityKey = 'nikonLocationPhone.v1';
  late final _preferences = SharedPreferencesAsync();
  StreamSubscription<dynamic>? _subscription;
  List<_Camera> _cameras = [];
  String? _device, _problem;
  String _status = '等待连接';
  bool _busy = false, _connected = false;
  bool _foreground = true, _disposed = false;
  int _generation = 0;
  int? _pendingStage;
  Completer<Uint8List?>? _pendingPair;
  Completer<void>? _readySignal;
  Timer? _nextFix;
  DateTime? _lastSent;

  Future<void>? _stopping;
  final CameraConnectionProtection? _protection;
  late int _stopRevision;
  _PairedCamera? _target;
  Timer? _reconnect;
  int _retrySeconds = 2;
  int? _syncing;
  bool _syncOnResume = false;

  bool get connected => _connected;
  bool get positionSent => _lastSent != null && _status == '位置已发送给相机';

  Future<void> stopForCameraConnection() async {
    if (_target != null || _connected || _busy) await _stop('已停止定位同步');
  }

  void _protectionChanged() {
    final revision = _protection!.stopRevision;
    if (revision == _stopRevision) return;
    _stopRevision = revision;
    if (_target != null || _busy) unawaited(_stop('已停止定位同步'));
  }

  void _change(VoidCallback update) {
    if (_disposed) return;
    update();
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    _nextFix?.cancel();
    _reconnect?.cancel();
    if (_target == null || _disposed) return;
    if (foreground) {
      unawaited(_resume());
    } else if (_connected) {
      _change(() => _status = '已暂停获取位置，返回后继续');
      unawaited(
        _native.invokeMethod<void>('pauseLocation').catchError((Object _) {}),
      );
    }
  }

  Future<void> _resume() async {
    final generation = _generation;
    final target = _target;
    if (target == null || !_foreground) return;
    if (!_connected) {
      await _restore();
      return;
    }
    try {
      final ready = await _native.invokeMethod<bool>('linkReady', {
        'id': target.camera.id,
      });
      _check(generation);
      if (!_foreground) return;
      if (ready != true) {
        await _lost();
      } else if (_syncing == generation) {
        _syncOnResume = true;
      } else {
        await _sync(generation);
      }
    } catch (error) {
      if (!_disposed && _generation == generation) await _lost();
    }
  }

  Future<void> _lost() async {
    if (_disposed || _stopping != null || _target == null) return;
    await _stop('蓝牙连接中断，等待恢复', keepTarget: true);
    _scheduleRestore();
  }

  void _scheduleRestore() {
    _reconnect?.cancel();
    if (!_foreground || _disposed || _target == null) return;
    _reconnect = Timer(
      Duration(seconds: _retrySeconds),
      () => unawaited(_restore()),
    );
    if (_retrySeconds < 30) _retrySeconds = (_retrySeconds * 2).clamp(2, 30);
  }

  Future<void> _restore() async {
    final target = _target;
    if (target == null || !_foreground || _disposed || _busy || _connected) {
      return;
    }
    _reconnect?.cancel();
    final generation = ++_generation;
    _change(() {
      _busy = true;
      _status = '正在恢复与${target.camera.name}的蓝牙连接…';
    });
    try {
      // A recreated Android activity needs a new event sink. Broadcast
      // cancellation removes the old handler synchronously before listen.
      unawaited(_subscription?.cancel());
      _listen();
      await _handshake(
        target.camera.id,
        target.identity,
        generation,
        expectedSerial: target.serial,
        restoring: true,
      );
      _check(generation);
      _retrySeconds = 2;
      unawaited(_protection?.setActive('cameraLocation', true));
      _change(() {
        _connected = true;
        _busy = false;
        _status = '蓝牙已恢复连接';
      });
      await _sync(generation);
    } catch (error) {
      if (_disposed || generation != _generation) return;
      if (error is _DifferentCamera ||
          error is PlatformException && error.code == 'PERMISSION') {
        await _fail(generation, error);
      } else {
        await _lost();
      }
    }
  }

  void _listen() {
    _subscription = _events.receiveBroadcastStream().listen(
      _event,
      onError: (Object error) =>
          unawaited(_target == null ? _fail(_generation, error) : _lost()),
    );
  }

  void _check(int generation) {
    if (_disposed || generation != _generation) throw const _OperationEnded();
  }

  void _event(dynamic event) {
    if (_disposed || event is! Map) return;
    final bytes = event['bytes'];
    if (event['type'] == 'disconnected' &&
        _stopping == null &&
        (_connected || _busy)) {
      unawaited(_target == null ? _stop('相机蓝牙已断开') : _lost());
    } else if (bytes is Uint8List) {
      if (event['type'] == 'ready' &&
          bytes.length == 2 &&
          bytes[0] == 1 &&
          bytes[1] == 0) {
        final signal = _readySignal;
        if (signal != null && !signal.isCompleted) signal.complete();
      } else if (event['type'] == 'pair' &&
          bytes.isNotEmpty &&
          bytes.first == _pendingStage) {
        final waiting = _pendingPair;
        if (waiting != null && !waiting.isCompleted) waiting.complete(bytes);
      }
    }
  }

  Future<void> _write(String type, Uint8List bytes) =>
      _native.invokeMethod<void>('write', {'type': type, 'bytes': bytes});

  Future<Uint8List> _pairStep(int stage, Uint8List request) async {
    final pending = Completer<Uint8List?>();
    _pendingPair = pending;
    _pendingStage = stage;
    try {
      await _write('pair', request);
      final response = await pending.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => throw const FormatException('相机配对等待超时。'),
      );
      if (response == null) throw const _OperationEnded();
      return response;
    } finally {
      if (identical(_pendingPair, pending)) {
        _pendingPair = null;
        _pendingStage = null;
      }
    }
  }

  Future<List<_Camera>> _discover() async {
    final results = await _native.invokeListMethod<Map<dynamic, dynamic>>(
      'scan',
    );
    return [
      for (final item in results ?? const [])
        if (item['id'] is String && item['name'] is String)
          (id: item['id'] as String, name: item['name'] as String),
    ];
  }

  Future<void> _scan() async {
    if (_busy || _connected) return;
    final generation = ++_generation;
    _change(() {
      _busy = true;
      _problem = null;
      _status = '正在搜索附近的尼康相机…';
      _cameras = [];
    });
    try {
      final found = await _discover();
      _check(generation);
      _change(() {
        _cameras = found;
        _status = found.isEmpty ? '没有找到相机' : '请选择你的相机';
        _busy = false;
      });
    } catch (error) {
      await _fail(generation, error);
    }
  }

  Future<String> _handshake(
    String id,
    Uint8List identity,
    int generation, {
    String? expectedSerial,
    bool restoring = false,
  }) async {
    final ready = Completer<void>();
    _readySignal = ready;
    await _native.invokeMethod<void>('connect', {
      'id': id,
      if (restoring) 'restore': true,
    });
    _check(generation);
    final nonce = NikonLocationProtocol.randomBytes();
    final challenge = await _pairStep(
      2,
      NikonLocationProtocol.hello(identity, nonce),
    );
    final response = await NikonLocationProtocol.respond(nonce, challenge, (
      block,
    ) async {
      _check(generation);
      final encrypted = await _native.invokeMethod<Uint8List>('encrypt', {
        'bytes': block,
      });
      if (encrypted == null) throw const FormatException('无法校验相机配对。');
      return encrypted;
    });
    _check(generation);
    final reply = await _pairStep(4, response);
    final serial = NikonLocationProtocol.confirm(reply);
    _check(generation);
    if (expectedSerial != null && expectedSerial != serial) {
      throw const _DifferentCamera();
    }
    await ready.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    _check(generation);
    await _write('name', NikonLocationProtocol.clientName());
    _check(generation);
    return serial;
  }

  Future<void> _connect(_Camera camera) async {
    if (_busy || _connected) return;
    final generation = ++_generation;
    _change(() {
      _busy = true;
      _problem = null;
      _device = camera.name;
      _status = '正在连接相机…';
      _lastSent = null;
    });
    try {
      if (_subscription == null) _listen();
      final savedIdentity = await _preferences.getString(_identityKey);
      final savedPairing = await _preferences.getString(_pairingKey);
      final identity = savedIdentity == null
          ? NikonLocationProtocol.createIdentity()
          : base64Decode(savedIdentity);
      if (savedIdentity == null) {
        await _preferences.setString(_identityKey, base64Encode(identity));
      }
      final saved = savedPairing == null ? null : jsonDecode(savedPairing);
      final serial =
          savedIdentity != null &&
              saved is Map &&
              saved['name'] == camera.name &&
              saved['serial'] is String
          ? saved['serial'] as String
          : null;
      _check(generation);
      final confirmed = await _handshake(
        camera.id,
        identity,
        generation,
        expectedSerial: serial,
      );
      var verifiedCamera = camera;
      if (serial == null) {
        _change(() => _status = '请在手机和相机上确认配对');
        await _native.invokeMethod<void>('pairClassic', {'name': camera.name});
        _check(generation);
        _change(() => _status = '正在重新连接已配对的相机…');
        final found = await _discover();
        _check(generation);
        final sameId = found.where((item) => item.id == camera.id).firstOrNull;
        final sameName = found
            .where((item) => item.name == camera.name)
            .toList();
        final paired =
            sameId ?? (sameName.length == 1 ? sameName.single : null);
        if (paired == null) {
          throw const FormatException('没有重新找到已配对的相机，请保持相机开机后重试。');
        }
        await _handshake(
          paired.id,
          identity,
          generation,
          expectedSerial: confirmed,
        );
        verifiedCamera = paired;
        await _preferences.setString(
          _pairingKey,
          jsonEncode({'name': camera.name, 'serial': confirmed}),
        );
      }
      _check(generation);
      _target = (camera: verifiedCamera, serial: confirmed, identity: identity);
      _retrySeconds = 2;
      unawaited(_protection?.setActive('cameraLocation', true));
      _change(() {
        _busy = false;
        _connected = true;
        _status = '相机已连接，正在获取手机定位…';
      });
      await _sync(generation);
    } catch (error) {
      await _fail(generation, error);
    }
  }

  Future<void> _sync(int generation) async {
    if (_syncing == generation || !_foreground || !_connected) return;
    _nextFix?.cancel();
    _syncing = generation;
    var locating = true;
    try {
      _check(generation);
      final fix = await _native.invokeMapMethod<String, dynamic>('locate');
      _check(generation);
      if (!_foreground) return;
      final accuracy = (fix?['accuracy'] as num?)?.toDouble();
      final timestamp = fix?['time'] as int?;
      final time = timestamp == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true);
      if (accuracy == null ||
          !accuracy.isFinite ||
          accuracy < 0 ||
          accuracy > 100 ||
          time == null ||
          DateTime.now().toUtc().difference(time).abs() >
              const Duration(seconds: 30)) {
        _change(() => _status = '等待有效的手机定位…');
      } else {
        locating = false;
        await _write(
          'location',
          NikonLocationProtocol.location(
            latitude: (fix!['latitude'] as num).toDouble(),
            longitude: (fix['longitude'] as num).toDouble(),
            altitude: (fix['altitude'] as num?)?.toDouble(),
            time: time,
          ),
        );
        _check(generation);
        _change(() {
          _lastSent = DateTime.now();
          _status = '位置已发送给相机';
        });
      }
      _scheduleFix(generation);
    } on PlatformException catch (error) {
      if (_disposed || generation != _generation) return;
      if (error.code == 'DISCONNECTED') {
        await _lost();
      } else if (locating || error.code == 'LOCATION_REJECTED') {
        if (_foreground && error.code != 'LOCATION_PAUSED') {
          _change(() => _status = error.message ?? '等待手机定位…');
        }
        if (error.code != 'LOCATION_PERMISSION' && error.code != 'PERMISSION') {
          _scheduleFix(generation);
        }
      } else {
        await _lost();
      }
    } catch (error) {
      await _fail(generation, error);
    } finally {
      if (_syncing == generation) {
        _syncing = null;
        if (_syncOnResume && generation == _generation && _foreground) {
          _syncOnResume = false;
          unawaited(_sync(generation));
        }
      }
    }
  }

  void _scheduleFix(int generation) {
    if (_disposed || generation != _generation || !_foreground) return;
    _nextFix?.cancel();
    _nextFix = Timer(
      const Duration(seconds: 10),
      () => unawaited(_sync(generation)),
    );
  }

  Future<void> _fail(int generation, Object error) async {
    if (_disposed || generation != _generation || error is _OperationEnded) {
      return;
    }
    final message = switch (error) {
      PlatformException() => error.message ?? '连接未完成，请重试。',
      FormatException() => error.message,
      MissingPluginException() => '当前设备无法使用蓝牙定位同步。',
      _ => '定位同步未完成，请重试。',
    };
    await _stop('连接未完成', problem: message);
  }

  Future<void> _stop(
    String status, {
    String? problem,
    bool keepTarget = false,
  }) {
    _reconnect?.cancel();
    _syncOnResume = false;
    if (_connected) {
      unawaited(_protection?.setActive('cameraLocation', false));
    }
    if (!keepTarget) {
      _target = null;
    }
    return _stopping ??= _finishStop(status, problem: problem).whenComplete(() {
      _stopping = null;
    });
  }

  Future<void> _finishStop(String status, {String? problem}) async {
    final generation = ++_generation;
    _nextFix?.cancel();
    final pending = _pendingPair;
    if (pending != null && !pending.isCompleted) pending.complete(null);
    final signal = _readySignal;
    if (signal != null && !signal.isCompleted) signal.complete();
    if (!_disposed) {
      _change(() {
        _busy = true;
        _connected = false;
        _status = status;
        _problem = problem;
      });
    }
    try {
      final stopped = _native.invokeMethod<void>('stop');
      await (_disposed ? stopped : stopped.timeout(const Duration(seconds: 3)));
    } catch (_) {
      // Native teardown also invalidates outstanding operations.
    }
    if (!_disposed && generation == _generation) {
      _change(() => _busy = false);
    }
  }

  Future<void> _forgetPairing() async {
    final generation = ++_generation;
    _change(() => _busy = true);
    try {
      await _preferences.remove(_pairingKey);
      _check(generation);
      _change(() {
        _problem = null;
        _device = null;
        _cameras = [];
        _status = '请在相机上重新开始配对，再搜索相机';
        _busy = false;
      });
    } catch (error) {
      await _fail(generation, error);
    }
  }

  @override
  void dispose() {
    final active = _target != null || _connected || _busy;
    _disposed = true;
    _protection?.removeListener(_protectionChanged);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_subscription?.cancel());
    if (active) unawaited(_stop('已断开'));
    super.dispose();
  }
}

class CameraLocationPage extends StatelessWidget {
  const CameraLocationPage({super.key, required this.session});

  final CameraLocationSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final sent = session._lastSent;
    final idle =
        session._target == null && !session._connected && !session._busy;
    return Scaffold(
      appBar: const HueHeader(title: '蓝牙定位同步', back: true),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.bluetooth_rounded),
              title: Text(session._device ?? '尼康相机'),
              subtitle: Semantics(
                liveRegion: true,
                child: Text(session._problem ?? session._status),
              ),
              trailing: session._busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
            if (session._connected && sent != null)
              Text('上次发送 ${TimeOfDay.fromDateTime(sent).format(context)}'),
            if (idle) ...[
              const SizedBox(height: 12),
              const Text(
                '首次连接时，在相机上打开「连接至智能设备 → 蓝牙配对 → 开始配对」。配对后，Huevia 在前台时会持续把定位发给相机。',
              ),
            ],
            const SizedBox(height: 20),
            if (idle)
              FilledButton(
                onPressed: session._scan,
                child: const Text('搜索蓝牙相机'),
              ),
            if (idle && session._problem != null)
              TextButton(
                onPressed: session._forgetPairing,
                child: const Text('重新配对'),
              ),
            if (!idle)
              OutlinedButton(
                onPressed: () => unawaited(session._stop('已断开')),
                child: const Text('停止同步'),
              ),
            if (idle)
              for (final camera in session._cameras)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(camera.name),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => unawaited(session._connect(camera)),
                ),
          ],
        ),
      ),
    );
  }
}

class _OperationEnded implements Exception {
  const _OperationEnded();
}

class _DifferentCamera extends FormatException {
  const _DifferentCamera() : super('这不是之前确认的相机，请重新选择。');
}
