import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_location.dart';
import 'package:huevia/connection_protection.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';
// The platform package supplies the in-memory implementation for this test.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  for (final swappedCamera in [false, true]) {
    testWidgets(
      swappedCamera
          ? 'location recovery refuses a changed camera serial before sending GPS'
          : 'background retains the BLE link and resumes only the previously paired camera',
      (tester) async {
        const method = MethodChannel('cc.huevia/camera-location');
        const event = MethodChannel('cc.huevia/camera-location/events');
        const codec = StandardMethodCodec();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final prior = SharedPreferencesAsyncPlatform.instance;
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        addTearDown(() => SharedPreferencesAsyncPlatform.instance = prior);
        messenger.setMockMethodCallHandler(event, (_) async => null);
        final ack = Completer<void>();
        final calls = <String>[];
        var scans = 0;
        var ready = true, restoring = false, rejectLocation = false;
        Future<void> emit(String type, Uint8List bytes) =>
            messenger.handlePlatformMessage(
              event.name,
              codec.encodeSuccessEnvelope({'type': type, 'bytes': bytes}),
              (_) {},
            );
        messenger.setMockMethodCallHandler(method, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'scan':
              scans++;
              return [
                {'id': scans == 1 ? 'first' : 'second', 'name': 'Z6 II'},
              ];
            case 'encrypt':
              // The separate wire test verifies real Blowfish known answers.
              return Uint8List(8);
            case 'connect':
              expectSync(call.arguments['id'], scans == 1 ? 'first' : 'second');
              restoring = call.arguments['restore'] == true;
            case 'linkReady':
              expectSync(call.arguments['id'], 'second');
              return ready;
            case 'write':
              final type = call.arguments['type'];
              final value = call.arguments['bytes'] as Uint8List;
              if (type == 'pair' && value.first == 1) {
                await emit('pair', Uint8List(17)..[0] = 2);
              } else if (type == 'pair' && value.first == 3) {
                await emit(
                  'pair',
                  Uint8List(17)
                    ..[0] = 4
                    ..setAll(
                      9,
                      (swappedCamera && restoring ? '77777777' : '12345678')
                          .codeUnits,
                    ),
                );
                await emit('ready', Uint8List.fromList([1, 0]));
              } else if (type == 'location') {
                expectSync(scans, 2);
                expectSync(value, hasLength(41));
                calls.add('location-write');
                if (rejectLocation) {
                  rejectLocation = false;
                  throw PlatformException(code: 'LOCATION_REJECTED');
                }
                await ack.future;
              }
            case 'locate':
              expectSync(calls, contains('pairClassic'));
              return {
                'latitude': 23.0,
                'longitude': 114.0,
                'altitude': 75.0,
                'accuracy': 20.0,
                'time': DateTime.now().millisecondsSinceEpoch,
              };
          }
          return null;
        });
        final protectedLinks = <bool>[];
        messenger.setMockMethodCallHandler(CameraConnectionProtection.channel, (
          call,
        ) async {
          if (call.method == 'set' &&
              call.arguments['locationConnected'] is bool) {
            protectedLinks.add(call.arguments['locationConnected'] as bool);
          }
          return '{}';
        });
        final protection = CameraConnectionProtection(
          HueviaCore()..platform = 'android',
        );
        final session = CameraLocationSession(protection);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            navigatorKey: navigator,
            home: const Scaffold(),
          ),
        );
        void openLocation() => unawaited(
          navigator.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => CameraLocationPage(session: session),
            ),
          ),
        );
        openLocation();
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        await tester.tap(find.text('搜索蓝牙相机'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Z6 II'));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call == 'pairClassic'), hasLength(1));
        expect(calls, contains('location-write'));
        expect(find.text('位置已发送给相机'), findsNothing);
        ack.complete();
        await tester.pumpAndSettle();
        expect(find.text('位置已发送给相机'), findsOneWidget);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(session.connected, true);
        expect(calls, isNot(contains('stop')));
        expect(protectedLinks, [true]);
        await tester.pump(const Duration(seconds: 11));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call == 'location-write'), hasLength(2));
        openLocation();
        await tester.pumpAndSettle();
        expect(find.text('位置已发送给相机'), findsOneWidget);
        expect(calls.where((call) => call == 'pairClassic'), hasLength(1));
        session.didChangeAppLifecycleState(AppLifecycleState.hidden);
        session.didChangeAppLifecycleState(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 12));
        expect(session.connected, true);
        expect(calls.where((call) => call == 'location-write'), hasLength(2));
        expect(calls, contains('pauseLocation'));
        expect(calls, isNot(contains('stop')));
        rejectLocation = true;
        session.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(session.connected, true);
        expect(calls.where((call) => call == 'connect'), hasLength(2));
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call == 'location-write'), hasLength(4));
        session.didChangeAppLifecycleState(AppLifecycleState.paused);
        await tester.pump();
        ready = false; // The OS dropped the link without delivering a callback.
        session.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call == 'connect'), hasLength(3));
        expect(calls.where((call) => call == 'pairClassic'), hasLength(1));
        expect(protectedLinks, [true, false, if (!swappedCamera) true]);
        if (swappedCamera) {
          expect(session.connected, false);
          expect(find.text('这不是之前确认的相机，请重新选择。'), findsOneWidget);
        } else {
          expect(session.connected, true);
          session.didChangeAppLifecycleState(AppLifecycleState.paused);
          await emit('disconnected', Uint8List(0));
          await tester.pump();
          expect(session.connected, false);
          await tester.pump(const Duration(seconds: 15));
          expect(calls.where((call) => call == 'connect'), hasLength(3));
          await tester.tap(find.text('停止同步'));
        }
        session.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump(const Duration(seconds: 20));
        expect(calls.last, 'stop');
        expect(calls.where((call) => call == 'connect'), hasLength(3));
        expect(
          calls.where((call) => call == 'location-write'),
          hasLength(swappedCamera ? 4 : 5),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        session.dispose();
        protection.dispose();
        await tester.pump();
      },
    );
  }
}
