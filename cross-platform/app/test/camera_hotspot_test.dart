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
      expect(find.byKey(const Key('hotspot-advanced')), findsOneWidget);
      expect(core.connected, isTrue);
      expect(
        core.calls.where(
          (call) =>
              call.$1 == 'camera.connect' || call.$1 == 'camera.disconnect',
        ),
        isEmpty,
      );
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
