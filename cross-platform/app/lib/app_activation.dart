import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';

enum ActivationStage { checking, onlineRequired, signIn, activate, open }

String formatActivationTime(int timestamp) {
  final time = DateTime.fromMillisecondsSinceEpoch(timestamp);
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${time.year}年${time.month}月${time.day}日 ${pad(time.hour)}:${pad(time.minute)}';
}

typedef ActivationClock = ({String boot, int monotonicMs, int wallMs});
typedef ActivationPreview = ({
  String account,
  String codeHint,
  int? days,
  int? redeemBy,
});
typedef ActivationHistory = ({
  String kind,
  String? codeHint,
  int startsAt,
  int? expiresAt,
  bool revoked,
});

typedef _Policy = ({
  String token,
  bool enabled,
  int revision,
  int issuedAt,
  int expiresAt,
});
typedef _Grant = ({
  String token,
  String kind,
  String account,
  String installation,
  int revision,
  int expiresAt,
});

const _maximumLease = Duration(hours: 24);
const _clockTolerance = Duration(minutes: 2);
const _policyRefreshInterval = Duration(minutes: 15);
final _opaqueId = RegExp(r'^[A-Za-z0-9_-]{22,128}$');

String _installationId() {
  final random = Random.secure();
  return base64UrlEncode(List.generate(32, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

abstract class ActivationStorage {
  Future<String> installation();
  Future<String?> read();
  Future<void> write(String value);
}

/// A private installation marker prevents restoring a stale Keychain lease after reinstall.
class SecureActivationStorage implements ActivationStorage {
  SecureActivationStorage(this.core);

  final HueviaCore core;
  static const _store = FlutterSecureStorage();
  static const _identity = 'huevia.activation.installation.v1';
  static const _snapshot = 'huevia.activation.snapshot.v1';

  @override
  Future<String> installation() async {
    if (core.root.isEmpty) throw const AppFailure('应用资料目录尚未就绪。');
    final marker = File(p.join(core.root, 'activation-installation'));
    final existing = await _store.read(key: _identity);
    if (existing != null &&
        _opaqueId.hasMatch(existing) &&
        await marker.exists() &&
        await marker.length() <= 128 &&
        await marker.readAsString() == existing) {
      return existing;
    }
    final id = _installationId();
    await _store.delete(key: _snapshot);
    await _store.write(key: _identity, value: id);
    await marker.writeAsString(id, flush: true);
    return id;
  }

  @override
  Future<String?> read() => _store.read(key: _snapshot);

  @override
  Future<void> write(String value) =>
      _store.write(key: _snapshot, value: value);
}

class AppActivation extends ChangeNotifier {
  AppActivation({
    required this.state,
    required this.storage,
    required this.clock,
    required String trustedPublicKey,
    DateTime Function()? wallTime,
  }) : _publicKey = _parseKey(trustedPublicKey),
       _wallTime = wallTime ?? DateTime.now;

  factory AppActivation.production(AppState state) => AppActivation(
    state: state,
    storage: SecureActivationStorage(state.core),
    clock: () async {
      final sample = await HueviaCore.channel.invokeMapMethod<String, dynamic>(
        'activationClock',
      );
      if (sample == null ||
          sample['boot'] is! String ||
          sample['monotonicMs'] is! int ||
          sample['wallMs'] is! int ||
          (sample['monotonicMs'] as int) < 0) {
        throw const AppFailure('无法确认授权时间，请联网后重试。');
      }
      return (
        boot: sample['boot'] as String,
        monotonicMs: sample['monotonicMs'] as int,
        wallMs: sample['wallMs'] as int,
      );
    },
    trustedPublicKey: const String.fromEnvironment(
      'HUEVIA_ACTIVATION_PUBLIC_KEY',
      defaultValue: 'quS3E928rUe3A6SAVs5z1HNfGLjLZjvEeGkRqgsiYy0',
    ),
  );

  final AppState state;
  final ActivationStorage storage;
  final Future<ActivationClock> Function() clock;
  final SimplePublicKey? _publicKey;
  final DateTime Function() _wallTime;
  final _signatures = Ed25519();
  final _elapsed = Stopwatch();
  final _processId = _installationId();
  Future<void> _pendingWrite = Future<void>.value();
  _Policy? _policy;
  _Grant? _grant;
  ActivationClock? _anchor, _current;
  String _installation = '', _owner = '', _statusOwner = '';
  bool _started = false, _restored = false, _disposed = false;
  bool _foreground = true, _syncing = false, _resync = false;
  int _epoch = 0;
  Timer? _timer;
  DateTime? _lastAttempt;
  int? _lastPolicyRefreshAt;
  ActivationStage? _lastStage;
  bool busy = false, trialAllowed = false, trialUsed = false;
  bool trialNeedsVerification = false;
  int? trialDays;
  int? entitlementExpiresAt;
  bool entitlementKnown = false;
  List<ActivationHistory> history = const [];
  String? notice;

  bool get enforced => _policy?.enabled == true;
  bool get allowsBusiness => stage == ActivationStage.open;
  bool get pending => _syncing || busy;
  String? get grantKind => _grant?.kind;
  int? get grantExpiresAt => _grant?.expiresAt;

  String? get entitlementEndLabel {
    if (!entitlementKnown) return null;
    final expires = entitlementExpiresAt;
    return expires == null ? '永久有效' : '到期时间 ${formatActivationTime(expires)}';
  }

  ActivationStage get stage {
    if (!_restored) return ActivationStage.checking;
    final policy = _policy;
    final now = _trustedNow();
    if (policy == null || now == null) return ActivationStage.onlineRequired;
    if (!policy.enabled) {
      return now < policy.expiresAt
          ? ActivationStage.open
          : ActivationStage.onlineRequired;
    }
    final expiry = DateTime.tryParse('${state.session['expiresAt'] ?? ''}');
    final owner = state.signedInOwner;
    if (owner.isEmpty ||
        expiry == null ||
        expiry.millisecondsSinceEpoch <= now) {
      return ActivationStage.signIn;
    }
    final grant = _grant;
    return grant != null &&
            grant.account == owner &&
            grant.installation == _installation &&
            grant.revision == policy.revision &&
            now < grant.expiresAt &&
            now < policy.expiresAt
        ? ActivationStage.open
        : ActivationStage.activate;
  }

  /// Check before dispatch, including jobs originating outside the main route tree.
  bool permits(String method, Json arguments) {
    if (!_restored && !state.ready || allowsBusiness) return true;
    if (method == 'initialize' ||
        method == 'cancel' ||
        method == 'activationClock') {
      return true;
    }
    if (method != 'request') return false;
    return const {
      'activation.policy',
      'activation.status',
      'activation.trial',
      'activation.preview',
      'activation.redeem',
      'account.current',
      'account.challenge',
      'account.login',
      'account.register',
      'account.qq', 'account.refresh', 'account.logout', 'library.list',
      // Only finalization and cancellation of already-started work may finish.
      'draft.save',
      'camera.live.stop',
      'camera.status',
      'camera.disconnect',
      'camera.remote.close',
      'downloads.item',
      'downloads.finish',
      'downloads.pause',
      'project.live.stop',
      'project.live.commit',
    }.contains(arguments['operation']);
  }

  void attach() {
    state.addListener(_stateChanged);
    _stateChanged();
  }

  void _stateChanged() {
    if (_disposed || !state.ready) return;
    if (!_started) {
      _started = true;
      _changed();
      unawaited(_restore());
      return;
    }
    if (!_restored) return;
    if (state.signedInOwner == _owner) {
      final previous = _lastStage;
      if (previous != stage) {
        _changed();
        if (previous == ActivationStage.signIn &&
            stage == ActivationStage.activate) {
          unawaited(refresh(force: true));
        }
      }
      return;
    }
    _owner = state.signedInOwner;
    _epoch++;
    _grant = null;
    _statusOwner = '';
    entitlementKnown = false;
    entitlementExpiresAt = null;
    history = const [];
    trialNeedsVerification = false;
    trialAllowed = trialUsed = false;
    trialDays = null;
    notice = null;
    _persist();
    _changed();
    if (enforced) unawaited(refresh(force: true));
  }

  Future<void> _restore() async {
    try {
      await _updateClock();
      _installation = await storage.installation();
      _owner = state.signedInOwner;
      if (await storage.read() case final snapshot?
          when snapshot.length <= 24000) {
        final raw = object(jsonDecode(snapshot));
        _policy = await _decodePolicy(raw['policy']);
        final refreshAt = raw['lastPolicyRefreshAt'];
        if (refreshAt is int && refreshAt >= 0) {
          _lastPolicyRefreshAt = refreshAt;
        }
        final boot = raw['boot'],
            monotonic = raw['monotonic'],
            wall = raw['wall'];
        if (boot is String &&
            monotonic is int &&
            wall is int &&
            monotonic >= 0 &&
            wall >= 0) {
          _anchor = (boot: boot, monotonicMs: monotonic, wallMs: wall);
        }
        final policy = _policy;
        if (policy != null && raw['grant'] != null) {
          try {
            _grant = await _decodeGrant(raw['grant'], policy, _owner);
            final expiry = raw['entitlementExpiresAt'];
            entitlementKnown =
                raw['entitlementKnown'] == true &&
                raw.containsKey('entitlementExpiresAt') &&
                (expiry == null || expiry is int && expiry > 0);
            entitlementExpiresAt = entitlementKnown && expiry is int
                ? expiry
                : null;
          } on FormatException {
            _grant = null;
          }
        }
        if (_owner.isNotEmpty && _owner == raw['historyOwner']) {
          history = _readHistory(raw['history']);
        }
      }
    } catch (_) {
      notice = '授权状态需要重新联网核验。';
    }
    if (_disposed) return;
    _restored = true;
    _changed();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_foreground) return;
      if (_lastStage != stage) _changed();
      if (_shouldRefresh) unawaited(refresh());
    });
    if (_shouldRefresh) unawaited(refresh());
  }

  Future<void> _updateClock() async {
    final sample = await clock();
    if (_disposed) return;
    _current = sample.boot.isEmpty
        ? (
            boot: _processId,
            monotonicMs: sample.monotonicMs,
            wallMs: sample.wallMs,
          )
        : sample;
    _elapsed
      ..reset()
      ..start();
  }

  ActivationClock? _sample() {
    final previous = _current;
    return previous == null
        ? null
        : (
            boot: previous.boot,
            monotonicMs: previous.monotonicMs + _elapsed.elapsedMilliseconds,
            wallMs: _wallTime().millisecondsSinceEpoch,
          );
  }

  int? _trustedNow() {
    final policy = _policy, anchor = _anchor, clock = _sample();
    if (policy == null ||
        anchor == null ||
        clock == null ||
        anchor.boot != clock.boot) {
      return null;
    }
    final since = clock.monotonicMs - anchor.monotonicMs;
    if (since < 0 ||
        ((clock.wallMs - anchor.wallMs) - since).abs() >
            _clockTolerance.inMilliseconds) {
      return null;
    }
    return policy.issuedAt + since;
  }

  bool get _due {
    final policy = _policy, now = _trustedNow();
    if (policy == null || now == null || now >= policy.expiresAt) {
      return true;
    }
    final grant = _grant;
    return policy.enabled &&
        _owner.isNotEmpty &&
        (grant == null ? _statusOwner != _owner : now >= grant.expiresAt);
  }

  bool get _renewSoon {
    final policy = _policy, grant = _grant, now = _trustedNow();
    if (policy == null || now == null) return false;
    const renewWindow = 5 * 60000;
    return policy.expiresAt - now <= renewWindow ||
        grant != null &&
            grant.expiresAt != entitlementExpiresAt &&
            grant.expiresAt - now <= renewWindow;
  }

  bool get _policyRefreshDue {
    final policy = _policy, now = _trustedNow();
    if (policy == null || now == null) return false;
    final lastAttempt = _lastPolicyRefreshAt;
    final lastRefresh = lastAttempt != null && lastAttempt <= now
        ? max(policy.issuedAt, lastAttempt)
        : policy.issuedAt;
    return now - lastRefresh >= _policyRefreshInterval.inMilliseconds;
  }

  bool get _shouldRefresh => _due || _renewSoon || _policyRefreshDue;

  void suspend() => _foreground = false;

  Future<void> resume() async {
    _foreground = true;
    if (!_restored || _disposed) return;
    try {
      await _updateClock();
    } catch (_) {
      _current = null;
    }
    if (_disposed) return;
    _changed();
    if (_shouldRefresh) await refresh();
  }

  Future<void> refresh({bool force = false}) async {
    if (_disposed || !_restored) return;
    if (_syncing || busy) {
      if (force) _resync = true;
      return;
    }
    final attempted = _lastAttempt;
    final wall = _wallTime();
    if (!force &&
        attempted != null &&
        wall.difference(attempted) < const Duration(minutes: 2) &&
        !wall.isBefore(attempted)) {
      return;
    }
    _lastAttempt = wall;
    if (_trustedNow() case final now?) {
      _lastPolicyRefreshAt = now;
      _persist();
    }
    final epoch = _epoch, owner = _owner;
    _syncing = true;
    _changed();
    try {
      if (_installation.isEmpty) _installation = await storage.installation();
      if (!_currentOwner(epoch, owner)) return;
      if (owner.isEmpty || !enforced) {
        final data = await state.core.call('activation.policy');
        await _accept(data, epoch, owner, authenticated: false);
        if (enforced) _changed();
      }
      if (enforced && owner.isNotEmpty && _currentOwner(epoch, owner)) {
        final data = await state.core.call(
          'activation.status',
          _arguments(owner),
        );
        await _accept(data, epoch, owner);
      }
    } catch (error) {
      if (_currentOwner(epoch, owner)) {
        notice = _friendlyFailure(error);
        await _recoverLogin(error);
      }
    } finally {
      _syncing = false;
      _changed();
      _continueRefresh();
    }
  }

  Json _arguments(String owner) => {
    'installationId': _installation,
    'owner': owner,
  };

  bool _currentOwner(int epoch, String owner) =>
      !_disposed && epoch == _epoch && owner == state.signedInOwner;

  Future<ActivationPreview> preview(String code) async {
    final result = await _perform('activation.preview', code: code);
    final account = result['accountId'],
        hint = result['codeHint'],
        days = result['durationDays'],
        redeemBy = result['redeemBy'];
    if (account is! String ||
        account != state.signedInOwner ||
        hint is! String ||
        (days != null && days is! int) ||
        (redeemBy != null && redeemBy is! int)) {
      throw const AppFailure('兑换账号已变化，请重新核对。');
    }
    return (
      account: account,
      codeHint: hint,
      days: days as int?,
      redeemBy: redeemBy as int?,
    );
  }

  Future<void> claimTrial() async {
    await _perform('activation.trial');
  }

  Future<void> redeem(String code, String expectedOwner) async {
    if (expectedOwner.isEmpty || expectedOwner != state.signedInOwner) {
      throw const AppFailure('兑换账号已变化，请重新核对。');
    }
    await _perform('activation.redeem', code: code);
  }

  Future<Json> _perform(String operation, {String? code}) async {
    final epoch = _epoch, owner = state.signedInOwner;
    if (busy || _syncing) throw const AppFailure('正在核验，请稍后重试。');
    if (owner.isEmpty || !enforced) throw const AppFailure('请先登录并核验激活状态。');
    if (code != null && (code.trim().isEmpty || code.trim().length > 128)) {
      throw const AppFailure('请输入有效卡密。');
    }
    notice = null;
    busy = true;
    _changed();
    try {
      final data = await state.core.call(operation, {
        ..._arguments(owner),
        if (code != null) 'code': code.trim(),
      });
      if (!_currentOwner(epoch, owner)) {
        throw const AppFailure('登录账号已变化，请重新操作。');
      }
      if (operation != 'activation.preview') await _accept(data, epoch, owner);
      return data;
    } catch (error) {
      await _recoverLogin(error);
      throw AppFailure(_friendlyFailure(error));
    } finally {
      busy = false;
      _changed();
      _continueRefresh();
    }
  }

  Future<void> _recoverLogin(Object error) async {
    if (error is AppFailure &&
        error.details is Map &&
        (error.details as Map)['status'] == 401) {
      try {
        await state.refreshSession();
      } catch (_) {
        /* Native account state will reload on resume. */
      }
    }
  }

  void _continueRefresh() {
    if (_resync && !_disposed) {
      _resync = false;
      unawaited(refresh(force: true));
    }
  }

  Future<void> _accept(
    Json data,
    int epoch,
    String owner, {
    bool authenticated = true,
  }) async {
    final next = await _decodePolicy(data['policy']);
    if (!_currentOwner(epoch, owner)) return;
    final previous = _policy;
    if (previous != null &&
        (next.revision < previous.revision ||
            next.issuedAt < previous.issuedAt ||
            (next.revision == previous.revision &&
                next.enabled != previous.enabled))) {
      throw const FormatException('Older policy');
    }
    if (authenticated && data['accountId'] != owner) {
      throw const FormatException('Different account');
    }
    final grant = next.enabled && owner.isNotEmpty && data['grant'] != null
        ? await _decodeGrant(data['grant'], next, owner)
        : null;
    await _updateClock();
    if (!_currentOwner(epoch, owner)) return;
    if (previous?.token != next.token || _anchor == null) _anchor = _sample();
    _policy = next;
    _grant = grant;
    _statusOwner = authenticated ? owner : '';
    final entitlement = data['entitlement'];
    final expiry = entitlement is Map ? entitlement['expiresAt'] : null;
    entitlementKnown =
        grant != null &&
        entitlement is Map &&
        entitlement.containsKey('expiresAt') &&
        (expiry == null || expiry is int && expiry > 0);
    entitlementExpiresAt = entitlementKnown && expiry is int ? expiry : null;
    trialAllowed = data['trialAllowed'] == true;
    trialUsed = data['trialUsed'] == true;
    trialNeedsVerification =
        data['trialEnabled'] == true &&
        data['trialIdentityVerified'] != true &&
        !trialUsed;
    final days = data['trialDays'];
    trialDays = days is int && days > 0 ? days : null;
    if (authenticated) {
      history = _readHistory(data['history']);
    } else if (!next.enabled) {
      history = const [];
    }
    notice = null;
    _persist();
  }

  void _persist() {
    final policy = _policy, anchor = _anchor;
    if (policy == null || anchor == null || _installation.isEmpty) return;
    final value = jsonEncode({
      'policy': policy.token,
      'grant': _grant?.token,
      'entitlementKnown': entitlementKnown,
      'entitlementExpiresAt': entitlementExpiresAt,
      'historyOwner': _owner,
      'history': [
        for (final row in history)
          {
            'kind': row.kind,
            'codeHint': row.codeHint,
            'startsAt': row.startsAt,
            'expiresAt': row.expiresAt,
            'revokedAt': row.revoked ? row.startsAt : null,
          },
      ],
      'boot': anchor.boot,
      'monotonic': anchor.monotonicMs,
      'wall': anchor.wallMs,
      'lastPolicyRefreshAt': _lastPolicyRefreshAt,
    });
    _pendingWrite = _pendingWrite.then((_) => storage.write(value)).catchError((
      Object _,
    ) {
      // In-memory authorizations are still bounded. A failed write requires a fresh lease after relaunch.
    });
  }

  static List<ActivationHistory> _readHistory(Object? source) {
    if (source is! List) return const [];
    return [
      for (final row in source.take(20))
        if (row is Map &&
            (row['kind'] == 'trial' || row['kind'] == 'card') &&
            row['startsAt'] is int &&
            (row['expiresAt'] == null || row['expiresAt'] is int))
          (
            kind: row['kind'] as String,
            codeHint:
                row['codeHint'] is String &&
                    (row['codeHint'] as String).length <= 40
                ? row['codeHint'] as String
                : null,
            startsAt: row['startsAt'] as int,
            expiresAt: row['expiresAt'] as int?,
            revoked: row['revokedAt'] is int,
          ),
    ];
  }

  Future<_Policy> _decodePolicy(Object? token) async {
    final result = await _claims(token, 'huevia.activation.policy');
    final enabled = result['enabled'], revision = result['revision'];
    if (enabled is! bool || revision is! int || revision < 0) {
      throw const FormatException('Invalid policy');
    }
    return (
      token: token as String,
      enabled: enabled,
      revision: revision,
      issuedAt: result['issuedAt'] as int,
      expiresAt: result['expiresAt'] as int,
    );
  }

  Future<_Grant> _decodeGrant(
    Object? token,
    _Policy policy,
    String owner,
  ) async {
    final result = await _claims(token, 'huevia.activation.grant');
    final kind = result['kind'], expires = result['expiresAt'] as int;
    if (owner.isEmpty ||
        result['accountId'] != owner ||
        result['installationId'] != _installation ||
        result['revision'] != policy.revision ||
        result['issuedAt'] != policy.issuedAt ||
        expires > policy.expiresAt ||
        (kind != 'trial' && kind != 'card')) {
      throw const FormatException('Invalid grant');
    }
    return (
      token: token as String,
      kind: kind as String,
      account: owner,
      installation: _installation,
      revision: policy.revision,
      expiresAt: expires,
    );
  }

  Future<Json> _claims(Object? token, String expected) async {
    final key = _publicKey;
    if (key == null || token is! String || token.length > 8192) {
      throw const FormatException('Invalid token');
    }
    final pieces = token.split('.');
    if (pieces.length != 2 ||
        pieces.any((piece) => !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(piece))) {
      throw const FormatException('Invalid token encoding');
    }
    final signature = base64Url.decode(base64Url.normalize(pieces[1]));
    if (signature.length != 64 ||
        !await _signatures.verify(
          ascii.encode(pieces[0]),
          signature: Signature(signature, publicKey: key),
        )) {
      throw const FormatException('Invalid signature');
    }
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(pieces[0]))),
    );
    if (claims is! Map) throw const FormatException('Invalid claims');
    final issued = claims['issuedAt'], expires = claims['expiresAt'];
    if (claims['type'] != expected ||
        issued is! int ||
        expires is! int ||
        issued <= 0 ||
        expires <= issued ||
        expires - issued > _maximumLease.inMilliseconds) {
      throw const FormatException('Invalid validity');
    }
    return object(claims);
  }

  static SimplePublicKey? _parseKey(String text) {
    try {
      final raw = base64Url.decode(base64Url.normalize(text));
      if (raw.length == 32) {
        return SimplePublicKey(raw, type: KeyPairType.ed25519);
      }
    } on FormatException {
      /* A malformed trust key never grants access. */
    }
    return null;
  }

  static String _friendlyFailure(Object error) =>
      error is AppFailure ? error.message : '授权信息暂未核验，请联网重试。';

  void _changed() {
    if (_disposed) return;
    _lastStage = stage;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    state.removeListener(_stateChanged);
    super.dispose();
  }
}
