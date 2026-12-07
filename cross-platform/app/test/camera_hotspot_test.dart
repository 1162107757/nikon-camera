import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera.dart';
import 'package:huevia/camera_hotspot_discovery.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';

import 'camera_intent_test.dart' as fixture;

class HotspotCore extends fixture.IntentCameraCore {
  final searches = <String, Completer<List<Json>>>{};
  final stoppedSearches = <String>[];
  @override
  Future<List<Json>> discoverHotspotCameras(String request) {
    final result = Completer<List<Json>>();
    searches[request] = result;
    return result.future;
  }

  @override
  Future<void> cancelHotspotSearch(String request) async =>
      stoppedSearches.add(request);
}

class PairingHotspotCore extends HotspotCore {
  int attempts = 0;

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) {
    if (op == 'camera.connect') {
      final needsPairing = attempts++ == 0;
      connectionResult = {
        ...fixture.IntentCameraCore.success,
        'wifiMode': 'phoneHotspot',
        'mode': needsPairing ? 'controls' : 'photos',
        'photoConnected': !needsPairing,
        'hotspotPairingAvailable': needsPairing,
      };
    }
    if (op == 'camera.pairing.begin' || op == 'camera.pairing.confirm') {
      calls.add((op, Map.of(payload), jobId));
      return Future.value(
        op == 'camera.pairing.begin'
            ? {'pairingId': 'fixture-pair', 'codeLength': 4}
            : {'matched': payload['code'] == '0712'},
      );
    }
    return super.call(op, payload, jobId);
  }
}

class PreviewRecoveryCore extends HotspotCore {
  PreviewRecoveryCore({this.previewFailureGate, this.nextPageGate}) {
    connected = true;
    photoSession = 'paired-session';
    connectionResult = {
      ...fixture.IntentCameraCore.success,
      ...hotspotStatus,
      'session': 'recovered-session',
    };
  }
  final Completer<void>? previewFailureGate;
  final Completer<Json>? nextPageGate;
  String recoverySession = '';
  static const hotspotStatus = {
    'wifiMode': 'phoneHotspot',
    'host': '172.20.10.3',
    'port': 15740,
  };

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'camera.status') {
      final value = await super.call(op, payload, jobId);
      return {
        ...value,
        ...hotspotStatus,
        if (!connected) 'host': '',
        'previewRecoverySession': recoverySession,
      };
    }
    if (op == 'camera.page') {
      await super.call(op, payload, jobId);
      if (photoSession == 'paired-session' && nextPageGate != null) {
        if (payload['offset'] != 0) return nextPageGate!.future;
        return {
          'catalogOnly': true,
          'items': [
            for (var handle = 1; handle <= 16; handle++)
              {
                'handle': handle,
                'name': 'IMG_$handle.JPG',
                'catalogOnly': true,
              },
          ],
          'nextOffset': 16,
          'hasMore': true,
        };
      }
      return {
        'catalogOnly': true,
        'items': [
          {'handle': 7, 'name': '2A000007.JPG', 'catalogOnly': true},
        ],
        'nextOffset': 1,
        'hasMore': false,
      };
    }
    if (op == 'camera.thumbnail') {
      calls.add((op, Map.of(payload), jobId));
      final dropped = photoSession == 'paired-session';
      if (dropped) {
        if (previewFailureGate case final gate?) await gate.future;
        connected = false;
        recoverySession = photoSession;
      }
      return {
        'session': payload['session'],
        'handle': payload['handle'],
        'catalogPreviewUnavailable': true,
        'catalogPreviewTransportLost': dropped,
      };
    }
    if (op == 'camera.connect') recoverySession = '';
    return super.call(op, payload, jobId);
  }
}

const camera = {'name': 'Z6_2', 'host': '172.20.10.3', 'port': 15740};
final reviewBoundary = GlobalKey();

Future<void> open(
  WidgetTester tester,
  HotspotCore core, {
  double scale = 1,
  Brightness brightness = Brightness.light,
}) async {
  var theme = hueviaTheme(brightness);
  if (Platform.environment.containsKey('HUEVIA_HOTSPOT_REVIEW_DIR')) {
    // The test fallback font lacks Chinese. Keep all real sizes and colors.
    ButtonStyle? review(ButtonStyle? style) => style?.copyWith(
      textStyle: WidgetStateProperty.resolveWith(
        (states) => (style.textStyle?.resolve(states) ?? const TextStyle())
            .copyWith(fontFamily: 'Roboto'),
      ),
    );
    theme = theme.copyWith(
      filledButtonTheme: FilledButtonThemeData(
        style: review(theme.filledButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: review(theme.outlinedButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: review(theme.textButtonTheme.style),
      ),
    );
  }
  final state = AppState(core);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    state.dispose();
  });
  await tester.pumpWidget(
    RepaintBoundary(
      key: reviewBoundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => connectCamera(context, state),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  final reviewFolder = Platform.environment['HUEVIA_HOTSPOT_REVIEW_DIR'];
  if (reviewFolder != null) {
    testWidgets(
      'Capture implemented camera page with explicit discovery fixtures',
      (tester) async {
        tester.view.physicalSize = const Size(750, 1624);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          final text = FontLoader('Roboto')
            ..addFont(
              Future.value(
                ByteData.sublistView(
                  await File('C:/Windows/Fonts/msyh.ttc').readAsBytes(),
                ),
              ),
            );
          await text.load();
          final fallback = FontLoader('Ahem')
            ..addFont(
              Future.value(
                ByteData.sublistView(
                  await File('C:/Windows/Fonts/msyh.ttc').readAsBytes(),
                ),
              ),
            );
          await fallback.load();
          final icons = FontLoader('MaterialIcons')
            ..addFont(
              Future.value(
                ByteData.sublistView(
                  await File(
                    'D:/dev/ai-project/nikon-camera/.tooling/cross-platform187/flutter-sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
                  ).readAsBytes(),
                ),
              ),
            );
          await icons.load();
        });
        Future<void> capture(String name) async {
          final boundary =
              reviewBoundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 2);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final folder = Directory(reviewFolder);
            await folder.create(recursive: true);
            await File('${folder.path}/$name.png')
                .writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        final core = HotspotCore();
        await open(tester, core);
        await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
        await tester.pump(const Duration(milliseconds: 200));
        await capture('searching');
        core.searches.values.single.complete([camera]);
        await tester.pumpAndSettle();
        await capture('found');
        await tester.ensureVisible(find.byKey(const Key('hotspot-advanced')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('hotspot-advanced')));
        await tester.pumpAndSettle();
        await capture('advanced');
        expect(tester.takeException(), isNull);
      },
    );
  }
  test('Discovery rejects unsafe addresses, deduplicates and ignores retired results', () async {
    final core = HotspotCore(),
        discovery = CameraHotspotDiscovery(HotspotCore());
    discovery.dispose();
    final current = CameraHotspotDiscovery(core);
    final first = current.search();
    final old = core.searches.keys.single;
    final second = current.search();
    final latest = core.searches.keys.last;
    core.searches[old]!.complete([camera]);
    await first;
    expect(current.searching, isTrue);
    expect(current.cameras, isEmpty);
    core.searches[latest]!.complete([
      camera,
      camera,
      {'name': 'bad', 'host': '8.8.8.8', 'port': 15740},
      {'name': 'bad-port', 'host': '192.168.43.4', 'port': 0},
    ]);
    await second;
    expect(current.cameras, hasLength(1));
    expect(current.selected?['name'], 'Z6_2');
    expect(core.stoppedSearches, contains(old));
    expect(core.calls, isEmpty);
    current.dispose();
  });

  testWidgets(
    'Late initial status preserves the hotspot method the user just selected',
    (tester) async {
      final core = HotspotCore()
        ..connected = true
        ..statusReady = Completer<void>();
      await open(tester, core);
      await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
      await tester.pump();
      core.statusReady!.complete();
      core.searches.values.single.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('暂未找到相机'), findsOneWidget);
      expect(find.textContaining('Z6 II'), findsNothing);
      expect(find.byKey(const Key('hotspot-advanced')), findsOneWidget);
      expect(core.connected, isTrue);
      expect(
        core.calls.where(
          (call) =>
              call.$1 == 'camera.connect' || call.$1 == 'camera.disconnect',
        ),
        isEmpty,
      );
      final guide = find.text('相机设置 ›');
      await tester.ensureVisible(guide);
      await tester.tap(guide);
      await tester.pumpAndSettle();
      expect(find.text('通过「连接到计算机」加入热点'), findsOneWidget);
      expect(find.text('通过 STA 模式加入热点'), findsOneWidget);
    },
  );

  testWidgets(
    'Multiple discoveries wait for selection and closing the page retires the scan',
    (tester) async {
      final core = HotspotCore();
      await open(tester, core);
      await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
      await tester.pump();
      core.searches.values.single.complete([
        camera,
        {'name': 'Z8', 'host': '172.20.10.4', 'port': 15740},
      ]);
      await tester.pumpAndSettle();
      final connect = find.byKey(const Key('camera-hotspot-connect'));
      expect(tester.widget<FilledButton>(connect).onPressed, isNull);
      expect(core.calls.where((c) => c.$1 == 'camera.connect'), isEmpty);
      await tester.ensureVisible(find.text('Z8'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Z8'));
      await tester.pump();
      expect(tester.widget<FilledButton>(connect).onPressed, isNotNull);
      Navigator.of(tester.element(find.text('Z8'))).pop();
      await tester.pumpAndSettle();
      expect(core.cancelled, isEmpty);
    },
  );

  testWidgets(
    'Phone hotspot searches without opening a session; switching USB retires only scan',
    (tester) async {
      final core = HotspotCore()..connected = true;
      await open(tester, core);
      expect(core.searches, isEmpty);
      await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
      await tester.pump();
      expect(find.text('正在搜索相机…'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(core.connected, isTrue);
      expect(
        core.calls.where(
          (c) => c.$1 == 'camera.connect' || c.$1 == 'camera.disconnect',
        ),
        isEmpty,
      );
      final old = core.searches.keys.single;
      await tester.tap(find.text('USB 有线'));
      await tester.pumpAndSettle();
      expect(core.stoppedSearches, contains(old));
      core.searches[old]!.complete([camera]);
      await tester.pumpAndSettle();
      expect(find.text('Z6_2'), findsNothing);
      expect(core.cancelled, isEmpty);
      expect(core.connected, isTrue);
    },
  );

  testWidgets(
    'Found camera requires a click and passes actual address; success returns without listing photos',
    (tester) async {
      final core = HotspotCore()
        ..connectionResult = {
          ...fixture.IntentCameraCore.success,
          'wifiMode': 'phoneHotspot',
        };
      await open(tester, core);
      await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
      await tester.pump();
      core.searches.values.single.complete([camera]);
      await tester.pumpAndSettle();
      expect(find.text('Z6_2'), findsOneWidget);
      expect(find.text('相机服务 · 未连接'), findsOneWidget);
      expect(core.calls.where((c) => c.$1 == 'camera.connect'), isEmpty);
      await tester.tap(find.byKey(const Key('camera-hotspot-connect')));
      await tester.pumpAndSettle();
      final payload = core.calls
          .singleWhere((c) => c.$1 == 'camera.connect')
          .$2;
      expect(payload['host'], '172.20.10.3');
      expect(payload['port'], 15740);
      expect(payload['wifiMode'], 'phoneHotspot');
      expect(core.photoCalls, isEmpty);
      expect(find.text('open'), findsOneWidget);
    },
  );

  testWidgets(
    'Hotspot pairing uses the camera code and reconnects the selected camera',
    (tester) async {
      final core = PairingHotspotCore();
      await open(tester, core);
      await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
      await tester.pump();
      core.searches.values.single.complete([camera]);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('camera-hotspot-connect')));
      await tester.pumpAndSettle();
      final pin = find.byKey(const Key('nikon-hotspot-pair-code'));
      expect(pin, findsOneWidget);
      await tester.enterText(pin, '9999');
      await tester.pump();
      await tester.tap(find.text('确认配对'));
      await tester.pumpAndSettle();
      expect(find.textContaining('验证码与机身显示的不一致'), findsOneWidget);
      expect(core.attempts, 1);
      await tester.enterText(pin, '0712');
      await tester.pump();
      await tester.tap(find.text('确认配对'));
      await tester.pumpAndSettle();
      expect(find.text('在相机上确认配对'), findsOneWidget);
      await tester.tap(find.text('已在相机上确认，继续连接'));
      await tester.pumpAndSettle();
      final connections = core.calls.where((c) => c.$1 == 'camera.connect');
      expect(connections.map((c) => c.$2['host']), [
        '172.20.10.3',
        '172.20.10.3',
      ]);
      expect(connections.map((c) => c.$2['wifiMode']), [
        'phoneHotspot',
        'phoneHotspot',
      ]);
      expect(find.text('open'), findsOneWidget);
      expect(core.photoCalls, isEmpty);
    },
  );

  testWidgets(
    'First preview transport failure reconnects the paired phone hotspot once',
    (tester) async {
      final core = PreviewRecoveryCore();
      final state = AppState(core)..cameraVisible.value = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: CameraPage(state: state),
        ),
      );
      await tester.pump();
      await tester.pump();
      final calls = core.calls.where((call) => call.$1 == 'camera.connect');
      expect(calls, hasLength(1));
      expect(calls.single.$2['host'], '172.20.10.3');
      expect(calls.single.$2['wifiMode'], 'phoneHotspot');
      expect(calls.single.$2['previewRecoverySession'], 'paired-session');
      expect(core.photoSession, 'recovered-session');
      expect(
        core.calls
            .where((call) => call.$1 == 'camera.thumbnail')
            .map((call) => call.$2['session']),
        ['paired-session', 'recovered-session'],
      );
      expect(
        core.calls.where((call) => call.$1.startsWith('camera.pairing.')),
        isEmpty,
      );
      expect(find.textContaining('Z6II'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  for (final pageFails in [false, true]) {
    testWidgets(
      'Preview loss waits for a ${pageFails ? 'failed' : 'completed'} page before hotspot recovery',
      (tester) async {
        final preview = Completer<void>(), nextPage = Completer<Json>();
        final core = PreviewRecoveryCore(
          previewFailureGate: preview,
          nextPageGate: nextPage,
        );
        final state = AppState(core)..cameraVisible.value = true;
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.light),
            home: CameraPage(state: state),
          ),
        );
        await tester.pump();
        final grid = find.byKey(const PageStorageKey('sync-camera-photos'));
        expect(grid, findsOneWidget);
        await tester.drag(grid, const Offset(0, -1500));
        await tester.pump();
        expect(
          core.calls.where(
            (call) => call.$1 == 'camera.page' && call.$2['offset'] == 16,
          ),
          hasLength(1),
        );
        expect(
          core.calls.where((call) => call.$1 == 'camera.thumbnail'),
          hasLength(1),
        );

        preview.complete();
        await tester.pump();
        expect(
          core.calls.where((call) => call.$1 == 'camera.connect'),
          isEmpty,
        );
        expect(grid, findsOneWidget);

        if (pageFails) {
          nextPage.completeError(const AppFailure('相机会话已断开。'));
        } else {
          nextPage.complete({'items': [], 'nextOffset': 16, 'hasMore': false});
        }
        await tester.pump();
        await tester.pump();
        final reconnect = core.calls.singleWhere(
          (call) => call.$1 == 'camera.connect',
        );
        expect(reconnect.$2['previewRecoverySession'], 'paired-session');
        expect(reconnect.$2['host'], '172.20.10.3');
        expect(core.photoSession, 'recovered-session');
        expect(grid, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        state.dispose();
      },
    );
  }

  testWidgets(
    'IP field appears only in advanced sheet, validates and manually connects',
    (tester) async {
      final core = HotspotCore()
        ..connectionResult = {
          ...fixture.IntentCameraCore.success,
          'wifiMode': 'phoneHotspot',
        };
      await open(tester, core);
      await tester.tap(find.byKey(const Key('camera-phone-hotspot')));
      await tester.pump();
      core.searches.values.single.complete([]);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      final advanced = find.byKey(const Key('hotspot-advanced'));
      await tester.ensureVisible(advanced);
      await tester.pumpAndSettle();
      await tester.tap(advanced);
      await tester.pumpAndSettle();
      final submit = find.byKey(const Key('hotspot-manual-connect'));
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);
      await tester.enterText(
        find.byKey(const Key('hotspot-manual-ip')),
        '8.8.8.8',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);
      await tester.enterText(
        find.byKey(const Key('hotspot-manual-ip')),
        '192.168.43.37',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      final payload = core.calls
          .singleWhere((c) => c.$1 == 'camera.connect')
          .$2;
      expect(payload['host'], '192.168.43.37');
      expect(payload['wifiMode'], 'phoneHotspot');
      expect(core.photoCalls, isEmpty);
    },
  );

  testWidgets(
    'Search results and recovery remain usable with large text in dark mode',
    (tester) async {
      final core = HotspotCore();
      await open(tester, core, scale: 1.6, brightness: Brightness.dark);
      final choice = find.byKey(const Key('camera-phone-hotspot'));
      await tester.ensureVisible(choice);
      await tester.tap(choice);
      await tester.pump();
      core.searches.values.single.complete([]);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('hotspot-advanced')));
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsNothing);
    },
  );
}
