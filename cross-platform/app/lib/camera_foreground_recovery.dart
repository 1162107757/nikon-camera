import 'dart:async';

import 'domain.dart';

/// Keeps only the last confirmed Wi-Fi session in memory. Native code owns
/// the endpoint and checks the camera identity before handing back a new lease.
typedef CameraResumeResult = ({String previousSession, Json status});

class CameraForegroundRecovery {
  CameraForegroundRecovery(this.state);

  final AppState state;
  String _session = '', _account = '';
  int _revision = 0;
  bool _background = false;
  bool _woke = false;
  int _wakeCycle = 0, _attemptCycle = 0;
  final _ancestors = <String>{};
  Future<CameraResumeResult?>? _attempt;
  CameraResumeResult? _last;

  String get _owner => state.session['user']?['id'] as String? ?? '';
  bool continues(Object? old, Object? next) =>
      _account == _owner && _session == next && _ancestors.contains(old);

  void observe(Json status) {
    if (status['connected'] != true) return;
    final session = status['session'];
    if (status['transport'] != 'wifi' ||
        status['mode'] == 'slots' ||
        session is! String ||
        session.isEmpty) {
      forget();
      return;
    }
    if (session == _session && _account == _owner) return;
    // A status listener can see the new native lease before the recovery
    // reply reaches Dart. Only that reply establishes its relationship.
    if (_attempt != null && _account == _owner) return;
    forget();
    _session = session;
    _account = _owner;
  }

  void forget() {
    _revision++;
    _woke = false;
    _ancestors.clear();
    _attempt = null;
    _last = null;
    _session = '';
    _account = '';
  }

  void backgrounded() {
    if (!_background) _wakeCycle++;
    _background = true;
    _last = null;
  }

  Future<CameraResumeResult?> transportLost(String session) {
    if (!_woke || _background || session.isEmpty || _session != session) {
      return Future.value(null);
    }
    return _checkOnce();
  }

  Future<CameraResumeResult?> resume() {
    if (_background) {
      _background = false;
      _woke = true;
      return _checkOnce();
    }
    if (_attempt != null) return _checkOnce();
    return Future.value(_account == _owner ? _last : null);
  }

  Future<CameraResumeResult?> _checkOnce() {
    final revision = _revision, cycle = _wakeCycle;
    final pending = _attempt;
    if (pending != null) {
      if (_attemptCycle == cycle) return pending;
      // Let an in-flight native connect finish and record its new lease. A
      // genuine new foreground then gets its own check, without overlapping it.
      return pending.then((_) {
        if (_background || revision != _revision || cycle != _wakeCycle) {
          return null;
        }
        return _checkOnce();
      });
    }
    if (_session.isEmpty ||
        _owner != _account ||
        state.session['logoutPending'] == true) {
      return Future.value(null);
    }
    late final Future<CameraResumeResult?> future;
    future = _check(_session, revision, cycle)
        .then((result) {
          if (!_background && revision == _revision && cycle == _wakeCycle) {
            _last = result;
            // All status/heartbeat observers of this lease share the same budget.
            // A later real foreground or a manual connection can try again.
            if (result == null) _woke = false;
          }
          return result;
        })
        .whenComplete(() {
          if (identical(_attempt, future)) _attempt = null;
        });
    _attemptCycle = cycle;
    return _attempt = future;
  }

  Future<CameraResumeResult?> _check(
    String previous,
    int revision,
    int cycle,
  ) async {
    bool current() =>
        revision == _revision &&
        _account == _owner &&
        state.session['logoutPending'] != true;
    bool active() => current() && !_background && cycle == _wakeCycle;
    for (final delay in const [
      Duration.zero,
      Duration(milliseconds: 900),
      Duration(seconds: 2),
    ]) {
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      if (!active()) return null;
      try {
        var status = await state.core.call('camera.status');
        if (!active()) return null;
        if (status['connected'] == true) {
          if (status['session'] != previous) {
            forget();
            observe(status);
            return null;
          }
          // An open socket alone cannot tell whether the camera woke with us.
          // Native code skips the probe during capture, pairing and queue work.
          try {
            status = await state.core.call('camera.keepAlive', {
              'session': previous,
            });
          } catch (_) {
            if (!active()) return null;
            status = await state.core.call('camera.status');
            if (status['connected'] == true) rethrow;
          }
          if (status['connected'] == true && status['session'] != previous) {
            return null;
          }
        }
        if (status['connected'] != true) {
          if (!active()) return null;
          status = await state.core.call('camera.recover', {
            'session': previous,
          });
          if (!current() || status['connected'] != true) return null;
          final next = status['session'];
          if (next is! String || next.isEmpty) return null;
          if (next != previous) _ancestors.add(previous);
          _session = next;
        }
        if (!active()) return null;
        final liveSession = state.cameraReceptionSession;
        if (_ancestors.contains(liveSession)) {
          await state.resumeCameraReception(status, liveSession!);
        }
        return active() ? (previousSession: previous, status: status) : null;
      } catch (_) {
        if (!active()) return null;
        // Wi-Fi may still be waking. Native recovery is scoped to the old
        // session and cannot replace a manually connected camera.
      }
    }
    return null;
  }
}
