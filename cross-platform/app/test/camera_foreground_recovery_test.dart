import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';

class RecoveryCore extends HueviaCore {
  Json status = {'connected': false};
  final calls = <String>[];
  final opening = Completer<Json>();
  Future<Json> Function(String)? recover;
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add(operation);
    if (operation == 'camera.status' || operation == 'camera.keepAlive') {
      return status;
    }
    if (operation == 'camera.recover') {
      if (recover != null) return recover!(payload['session'] as String);
      expect(payload, {'session': 'original'});
      return opening.future;
    }
    throw StateError(operation);
  }
}

void main() {
  test(
    'recovery completing while locked can be adopted on the next foreground',
    () async {
      final core = RecoveryCore();
      final state = AppState(core);
      final recovery = state.cameraRecovery;
      recovery.observe({
        'connected': true,
        'transport': 'wifi',
        'session': 'original',
      });
      recovery.backgrounded();
      final pending = recovery.resume();
      await Future<void>.delayed(Duration.zero);
      recovery.backgrounded();
      core.status = {
        'connected': true,
        'transport': 'wifi',
        'session': 'replacement',
      };
      recovery.observe(core.status);
      core.opening.complete(core.status);
      expect(await pending, isNull);
      expect((await recovery.resume())?.status['session'], 'replacement');
      expect(recovery.continues('original', 'replacement'), true);
      expect(core.calls.where((op) => op == 'camera.recover').length, 1);
      state.dispose();
    },
  );
  final original = {
    'connected': true,
    'transport': 'wifi',
    'session': 'original',
  };
  test(
    'foreground observers share a single reconnect to the remembered session',
    () async {
      final core = RecoveryCore();
      final state = AppState(core);
      final recovery = state.cameraRecovery
        ..observe(original)
        ..backgrounded();
      final first = recovery.resume(), second = recovery.resume();
      core.opening.complete({...original, 'session': 'replacement'});
      expect((await first)?.status['session'], 'replacement');
      expect((await second)?.previousSession, 'original');
      expect((await recovery.resume())?.status['session'], 'replacement');
      expect(core.calls, ['camera.status', 'camera.recover']);
      state.dispose();
    },
  );
  test('foreground keeps a healthy lease, ignores another camera and respects manual stop', () async {
    final core = RecoveryCore()..status = original;
    final state = AppState(core);
    final recovery = state.cameraRecovery
      ..observe(original)
      ..backgrounded();
    expect((await recovery.resume())?.status['session'], 'original');
    core.status = {...original, 'session': 'unrelated'};
    recovery.backgrounded();
    expect(await recovery.resume(), isNull);
    recovery
      ..forget()
      ..backgrounded();
    expect(await recovery.resume(), isNull);
    expect(core.calls, ['camera.status', 'camera.keepAlive', 'camera.status']);
    state.dispose();
  });
  testWidgets(
    'repeated loss reports share one failed retry budget until the next foreground',
    (tester) async {
      final core = RecoveryCore()..status = original;
      final state = AppState(core);
      addTearDown(state.dispose);
      final recovery = state.cameraRecovery
        ..observe(original)
        ..backgrounded();
      expect((await recovery.resume())?.status['session'], 'original');
      final attempts = <String>[];
      core.status = {'connected': false};
      core.recover = (session) async {
        attempts.add(session);
        throw StateError('Connection refused');
      };
      final batch = [
        recovery.transportLost('original'),
        recovery.transportLost('original'),
      ];
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump(const Duration(seconds: 2));
      expect(await Future.wait(batch), [null, null]);
      final callsAfterFailure = List<String>.of(core.calls);
      for (var i = 0; i < 5; i++) {
        expect(await recovery.transportLost('original'), isNull);
        expect(await recovery.resume(), isNull);
      }
      expect(attempts, List.filled(3, 'original'));
      expect(core.calls, callsAfterFailure);
      recovery.backgrounded();
      expect(await recovery.transportLost('original'), isNull);
      core.recover = (session) async {
        attempts.add(session);
        return {...original, 'session': 'restored'};
      };
      expect((await recovery.resume())?.status['session'], 'restored');
      expect(
        (await recovery.transportLost('restored'))?.status['session'],
        'restored',
      );
      expect(attempts, [
        'original',
        'original',
        'original',
        'original',
        'restored',
      ]);
    },
  );
  test('native refusal retires the old lease for polling and preserves manual reconnection', () async {
    final core = RecoveryCore()..recover = (_) async => {'connected': false};
    final state = AppState(core);
    addTearDown(state.dispose);
    final recovery = state.cameraRecovery
      ..observe(original)
      ..backgrounded();
    expect(await recovery.resume(), isNull);
    expect(await recovery.transportLost('original'), isNull);
    expect(core.calls, ['camera.status', 'camera.recover']);
    final manual = {...original, 'session': 'manual'};
    recovery
      ..forget()
      ..observe(manual)
      ..backgrounded();
    core.status = manual;
    expect((await recovery.resume())?.status['session'], 'manual');
    expect(await recovery.transportLost('original'), isNull);
    expect(core.calls, [
      'camera.status',
      'camera.recover',
      'camera.status',
      'camera.keepAlive',
    ]);
  });
  test('returning to the foreground before the old native reply gives the new foreground its own check', () async {
    final core = RecoveryCore();
    final state = AppState(core);
    addTearDown(state.dispose);
    final recovery = state.cameraRecovery
      ..observe(original)
      ..backgrounded();
    final first = recovery.resume();
    await Future<void>.delayed(Duration.zero);
    recovery.backgrounded();
    final next = recovery.resume();
    final fromPoll = recovery.transportLost('original');
    core.recover = (_) async => {...original, 'session': 'replacement'};
    core.opening.completeError(StateError('Previous connection failed'));
    expect(await first, isNull);
    expect((await next)?.status['session'], 'replacement');
    expect((await fromPoll)?.status['session'], 'replacement');
    expect(core.calls, [
      'camera.status',
      'camera.recover',
      'camera.status',
      'camera.recover',
    ]);
  });
}
