import 'package:flutter/foundation.dart';

import 'domain.dart' show AppState;

/// External entry points must not cover a customer session with photographer
/// controls. Keep this transient lock local to the running app instance.
class ClientPickGuard extends ChangeNotifier {
  ClientPickGuard._();

  static final _guards = Expando<ClientPickGuard>();
  static ClientPickGuard of(AppState state) =>
      _guards[state] ??= ClientPickGuard._();

  int _holders = 0;
  bool get active => _holders != 0;

  void enter() {
    if (++_holders == 1) notifyListeners();
  }

  void leave() {
    if (_holders == 0) return;
    if (--_holders == 0) notifyListeners();
  }
}

/// Android's 'take' consumes a one-shot receipt. A handoff or background
/// transition may happen while that call is in flight. Keep its result apart
/// from any newer notification, and present only one connection page at a time.
class GuardedUsbAttachments {
  GuardedUsbAttachments(this.guard);

  final ClientPickGuard guard;
  bool _requested = true; // Check for a cold-start USB intent too.
  bool _busy = false;
  ({String id, bool connect})? _held;

  bool get pending => _requested || _held != null;
  void available() => _requested = true;

  Future<void> openNext({
    required bool Function() ready,
    required Future<Map<String, dynamic>?> Function() take,
    required Future<void> Function(String id, bool connect) show,
  }) async {
    if (_busy || !pending || guard.active || !ready()) return;
    _busy = true;
    try {
      if (_held == null) {
        _requested = false;
        final result = await take();
        final id = result?['id'];
        if (id is! String || id.isEmpty) return;
        _held = (id: id, connect: result?['connect'] == true);
      }
      if (guard.active || !ready()) return;
      final receipt = _held!;
      _held = null;
      await show(receipt.id, receipt.connect);
    } finally {
      _busy = false;
    }
  }
}
