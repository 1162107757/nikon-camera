import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/app_launch_services.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/support.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class ReopenLaunchService extends AppLaunchServices {
  ReopenLaunchService({
    required super.state,
    required super.navigatorKey,
    required super.canPrompt,
  });

  int checks = 0;

  @override
  Future<void> checkUpdate() async {
    ++checks;
    available = {'versionName': '0.31.26', 'versionCode': 271};
  }
}

class _SupportLaunch extends AppLaunchServices {
  _SupportLaunch({
    required super.state,
    required super.navigatorKey,
    required super.canPrompt,
    this.draw = .69,
    this.update,
  });

  final double draw;
  final Json? update;
  int draws = 0;

  @override
  Future<void> checkUpdate() async {
    available = update;
  }

  @override
  double drawSupportProbability() {
    draws++;
    return draw;
  }

  @override
  Future<SupportSettings> loadSupportSettings() async =>
      SupportSettings.fromJson({
        'enabled': true,
        'promptProbability': .7,
        'description': '如果喜欢 Huevia，可以支持开发。',
        'channels': [
          {
            'id': 'wechat',
            'payee': '测试',
            'imageUrl': '/preset-library/app/support/qr/wechat/${'a' * 64}',
          },
        ],
      });
}

void _mockSupportPreferences([Map<String, Object> initial = const {}]) {
  final previous = SharedPreferencesAsyncPlatform.instance;
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.withData(initial);
  addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);
}

Future<void> _promptTick(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('support waits for the home screen and shows a hit only once', (
    tester,
  ) async {
    _mockSupportPreferences();
    final state = AppState(HueviaCore());
    final navigator = GlobalKey<NavigatorState>();
    var canPrompt = false;
    final service = _SupportLaunch(
      state: state,
      navigatorKey: navigator,
      canPrompt: () => canPrompt,
    );
    addTearDown(() {
      service.dispose();
      state.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    await service.checkStartupPrompts();
    await tester.pump(const Duration(seconds: 45));
    expect(find.text('支持 Huevia'), findsNothing);
    expect(
      await SharedPreferencesAsync().getInt('support.lastLaunchPrompt'),
      isNull,
    );
    canPrompt = true;
    await _promptTick(tester);
    expect(find.text('支持 Huevia'), findsOneWidget);
    expect(find.text('如果喜欢 Huevia，可以支持开发。'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    service.schedulePrompt();
    await _promptTick(tester);
    expect(find.text('支持 Huevia'), findsNothing);
    expect(service.draws, 1);
  });

  testWidgets(
    'an available update takes priority over an eligible support offer',
    (tester) async {
      _mockSupportPreferences();
      final state = AppState(HueviaCore());
      final navigator = GlobalKey<NavigatorState>();
      final service = _SupportLaunch(
        state: state,
        navigatorKey: navigator,
        canPrompt: () => true,
        update: {'versionName': '0.31.31', 'versionCode': 276},
      );
      addTearDown(() {
        service.dispose();
        state.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );
      await service.checkStartupPrompts();
      await _promptTick(tester);
      expect(find.text('发现新版本 0.31.31 · 构建 276'), findsOneWidget);
      expect(find.text('支持 Huevia'), findsNothing);
      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();
      await _promptTick(tester);
      expect(find.text('支持 Huevia'), findsNothing);
    },
  );
  test('an available update always prompts on an open; mandatory updates remain actionable', () {
    final gate = LaunchUpdateGate();
    expect(gate.eligible(mandatory: false), isTrue);
    gate.shown = true;
    expect(gate.eligible(mandatory: false), isFalse);
    expect(gate.eligible(mandatory: true), isTrue);
    expect(LaunchUpdateGate().eligible(mandatory: false), isTrue);
  });
  test('support reminder uses its configured probability independently', () {
    bool due(double probability, double draw) =>
        supportReminderDue(probability: probability, draw: draw);
    expect(due(0, 0), isFalse);
    expect(due(.7, .7), isFalse);
    expect(due(.7, .699), isTrue);
    expect(due(1, .999), isTrue);
  });
  testWidgets(
    'each cold launch draws again at 70% despite the old same-day timestamp',
    (tester) async {
      _mockSupportPreferences({
        'support.lastLaunchPrompt': DateTime.now().millisecondsSinceEpoch,
      });
      final state = AppState(HueviaCore());
      addTearDown(state.dispose);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );
      for (final draw in [.7, .699, .1]) {
        final service = _SupportLaunch(
          state: state,
          navigatorKey: navigator,
          canPrompt: () => true,
          draw: draw,
        )..started = true;
        try {
          await Future.wait([
            service.checkStartupPrompts(),
            service.checkStartupPrompts(),
          ]);
          await _promptTick(tester);
          if (draw < .7) {
            expect(find.text('支持 Huevia'), findsOneWidget);
            await tester.tap(find.text('稍后'));
            await tester.pumpAndSettle();
          } else {
            expect(find.text('支持 Huevia'), findsNothing);
          }
          service.didChangeAppLifecycleState(AppLifecycleState.paused);
          service.didChangeAppLifecycleState(AppLifecycleState.resumed);
          await tester.pump();
          await service.checkStartupPrompts();
          await _promptTick(tester);
          expect(service.draws, 1);
          expect(find.text('支持 Huevia'), findsNothing);
        } finally {
          service.dispose();
        }
      }
    },
  );
  testWidgets(
    'iOS update prompts and opens the IPA directly on the first tap',
    (tester) async {
      final state = AppState(HueviaCore());
      final navigator = GlobalKey<NavigatorState>();
      final download = Uri.parse(
        'https://huevia.cc/preset-library/ios/releases/dd87c30e-75e5-40a7-8eb4-e85cde60254e/file',
      );
      final service =
          AppLaunchServices(
              state: state,
              navigatorKey: navigator,
              canPrompt: () => true,
            )
            ..available = {'versionName': '0.31.1', 'versionCode': 242}
            ..iosDownload = download;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final launches = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        launches.add(call);
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        service.dispose();
        state.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('首页')),
        ),
      );
      service.schedulePrompt();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 0.31.1 · 构建 242'), findsOneWidget);
      await tester.tap(find.text('下载 IPA'));
      await tester.pumpAndSettle();

      expect(launches, hasLength(1));
      expect(launches.single.method, 'launch');
      expect(launches.single.arguments['url'], '$download');
      expect(launches.single.arguments['useSafariVC'], false);
      expect(launches.single.arguments['useWebView'], false);
      expect(find.text('首页'), findsOneWidget);
      expect(navigator.currentState!.canPop(), false);
    },
  );
  testWidgets(
    'Android update waits for the root route and prompts without a probability draw',
    (tester) async {
      final state = AppState(HueviaCore());
      final navigator = GlobalKey<NavigatorState>();
      final service = ReopenLaunchService(
        state: state,
        navigatorKey: navigator,
        canPrompt: () => true,
      )..started = true;
      addTearDown(() {
        service.dispose();
        state.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );
      navigator.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('相机连接'))),
      );
      await service.checkStartupPrompts();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('发现新版本 0.31.26 · 构建 271'), findsNothing);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 0.31.26 · 构建 271'), findsOneWidget);
      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();
      service.schedulePrompt();
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('发现新版本 0.31.26 · 构建 271'), findsNothing);
      service.didChangeAppLifecycleState(AppLifecycleState.paused);
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(service.checks, 2);
      expect(find.text('发现新版本 0.31.26 · 构建 271'), findsOneWidget);
    },
  );
  test(
    'anonymous ID is a random UUID and has no account or hardware identifier',
    () {
      final ids = List.generate(100, (_) => newUsageId());
      expect(ids.toSet(), hasLength(100));
      for (final id in ids) {
        expect(
          id,
          matches(
            RegExp(
              r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
            ),
          ),
        );
      }
    },
  );
}
