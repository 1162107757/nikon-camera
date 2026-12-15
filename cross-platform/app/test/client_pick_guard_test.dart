import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/client_pick_guard.dart';
import 'package:huevia/domain.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ClientPickGuard guard;
  late GuardedUsbAttachments inbox;
  late AppState state;
  late List<(String, bool)> shown;
  late bool resumed;
  late int takes;

  setUp(() {
    state = AppState(HueviaCore());
    guard = ClientPickGuard.of(state);
    inbox = GuardedUsbAttachments(guard);
    shown = [];
    resumed = true;
    takes = 0;
  });
  tearDown(() => state.dispose());

  Future<void> open({
    Future<Map<String, dynamic>?>? receipt,
    Completer<void>? page,
  }) => inbox.openNext(
    ready: () => resumed,
    take: () {
      takes++;
      return receipt ?? Future.value({'id': 'usb-$takes', 'connect': false});
    },
    show: (id, connect) async {
      shown.add((id, connect));
      if (page != null) await page.future;
    },
  );

  test('only the last handback unlocks this app instance', () {
    final other = AppState(HueviaCore());
    addTearDown(other.dispose);
    final changes = <bool>[];
    guard.addListener(() => changes.add(guard.active));
    guard.enter();
    ClientPickGuard.of(state).enter();
    expect(ClientPickGuard.of(other).active, isFalse);
    guard.leave();
    expect(guard.active, isTrue);
    guard.leave();
    guard.leave();
    expect(changes, [true, false]);
  });

  test(
    'a cold launch and later USB events wait for handback and resume',
    () async {
      guard.enter();
      await open();
      expect(takes, 0);
      resumed = false;
      guard.leave();
      await open();
      expect(takes, 0);
      resumed = true;
      await open();
      await open();
      expect(shown, [('usb-1', false)]);
      guard.enter();
      inbox.available();
      await open();
      expect(takes, 1);
      guard.leave();
      await open();
      expect(shown.last, ('usb-2', false));
      expect(inbox.pending, isFalse);
    },
  );

  test(
    'a lock during take keeps the receipt and a second notification',
    () async {
      final ticket = Completer<Map<String, dynamic>?>();
      final taking = open(receipt: ticket.future);
      expect(takes, 1);
      guard.enter();
      inbox.available();
      ticket.complete({'id': 'camera-a', 'connect': true});
      await taking;
      expect(shown, isEmpty);
      expect(inbox.pending, isTrue);
      guard.leave();
      await open();
      expect(shown, [('camera-a', true)]);
      expect(takes, 1);
      expect(inbox.pending, isTrue);
      await open();
      expect(shown, [('camera-a', true), ('usb-2', false)]);
      expect(inbox.pending, isFalse);
    },
  );

  test('backgrounding while taking a receipt postpones its page', () async {
    final ticket = Completer<Map<String, dynamic>?>();
    final taking = open(receipt: ticket.future);
    resumed = false;
    ticket.complete({'id': 'camera-b'});
    await taking;
    resumed = true;
    guard.enter();
    await open();
    expect(shown, isEmpty);
    guard.leave();
    await open();
    expect(shown, [('camera-b', false)]);
    expect(takes, 1);
  });

  test('a notification while showing a camera cannot stack pages', () async {
    final page = Completer<void>();
    final opened = open(page: page);
    await Future<void>.delayed(Duration.zero);
    expect(shown.length, 1);
    inbox.available();
    await open();
    expect(takes, 1);
    page.complete();
    await opened;
    await open();
    expect(shown, [('usb-1', false), ('usb-2', false)]);
  });

  test('an unavailable or invalid receipt never opens a camera page', () async {
    await open(receipt: Future.value(null));
    inbox.available();
    await open(receipt: Future.value({'id': ''}));
    expect(shown, isEmpty);
    inbox.available();
    await open();
    expect(shown, [('usb-3', false)]);
  });
}
