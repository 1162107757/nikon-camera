import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:huevia/activation_page.dart';
import 'package:huevia/app_activation.dart';
import 'package:huevia/camera.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/legacy_photos.dart';
import 'package:huevia/library.dart';
import 'package:huevia/main.dart';
import 'package:huevia/photo_print.dart';
import 'package:huevia/settings.dart';
import 'package:huevia/updates.dart';

class MemoryStorage implements ActivationStorage {
  String? snapshot;
  String installationId = 'installation-A-0123456789abcdefghijklmnop';

  @override
  Future<String> installation() async => installationId;

  @override
  Future<String?> read() async => snapshot;

  @override
  Future<void> write(String value) async => snapshot = value;
}

class ActivationCore extends HueviaCore {
  final operations = <String>[];
  final requests = <Json>[];
  final replies = <String, Json>{};

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    operations.add(operation);
    requests.add(payload);
    if (replies[operation] case final reply?) return reply;
    throw const AppFailure('无网络连接');
  }
}

class ActivationTestState extends AppState {
  ActivationTestState(super.core) {
    ready = true;
  }

  void signIn(String? id, int expiry) {
    session = id == null
        ? {}
        : {
            'user': {'id': id},
            'expiresAt': DateTime.fromMillisecondsSinceEpoch(expiry)
                .toUtc()
                .toIso8601String(),
          };
    notifyListeners();
  }
}

String encoded(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue);
}

void main() {
  const issued = 1796716800000;
  const lease = 60 * 60000;
  const account = 'account-a';
  const otherAccount = 'account-b';
  final signatures = Ed25519();
  late SimpleKeyPair keys;
  late String publicKey;
  late ActivationCore core;
  late ActivationTestState state;
  late MemoryStorage storage;
  late int wall, uptime;
  late String boot;
  late List<AppActivation> active;

  setUp(() async {
    keys = await signatures.newKeyPairFromSeed(
      List<int>.generate(32, (i) => i),
    );
    publicKey = encoded((await keys.extractPublicKey()).bytes);
    core = ActivationCore();
    state = ActivationTestState(core);
    storage = MemoryStorage();
    wall = issued;
    uptime = 120000;
    boot = 'boot-1';
    active = [];
  });

  tearDown(() {
    for (final item in active) {
      item.dispose();
    }
    state.dispose();
  });

  AppActivation launch({bool attach = true}) {
    final activation = AppActivation(
      state: state,
      storage: storage,
      clock: () async => (boot: boot, monotonicMs: uptime, wallMs: wall),
      trustedPublicKey: publicKey,
      wallTime: () => DateTime.fromMillisecondsSinceEpoch(wall),
    );
    active.add(activation);
    if (attach) activation.attach();
    return activation;
  }

  Future<String> signed(Json claims) async {
    final payload = encoded(utf8.encode(jsonEncode(claims)));
    final signature = await signatures.sign(
      ascii.encode(payload),
      keyPair: keys,
    );
    return '$payload.${encoded(signature.bytes)}';
  }

  Future<String> policy(bool enabled, int revision, {int at = issued}) =>
      signed({
        'type': 'huevia.activation.policy',
        'enabled': enabled,
        'revision': revision,
        'issuedAt': at,
        'expiresAt': at + lease,
      });

  Future<String> grant(
    String owner,
    String installation, {
    int ttl = lease,
    String kind = 'card',
  }) => signed({
    'type': 'huevia.activation.grant',
    'accountId': owner,
    'installationId': installation,
    'kind': kind,
    'revision': 2,
    'issuedAt': issued,
    'expiresAt': issued + ttl,
  });

  test(
    'a signed off policy supports guests and never checks signed-in status',
    () async {
      state.signIn(account, issued + lease);
      core.replies['activation.policy'] = {'policy': await policy(false, 1)};
      final first = launch();
      await until(
        () =>
            first.allowsBusiness && !first.pending && storage.snapshot != null,
      );
      expect(first.enforced, isFalse);
      expect(core.operations, ['activation.policy']);
      expect(core.requests, [{}]);

      first.dispose();
      active.remove(first);
      core.replies.clear();
      core.operations.clear();
      wall += 1000;
      uptime += 1000;
      state.signIn(null, issued + lease);
      final second = launch();
      await until(() => second.allowsBusiness);
      expect(core.operations, isEmpty);

      second.suspend();
      wall += lease;
      uptime += lease;
      await second.resume();
      expect(second.stage, ActivationStage.onlineRequired);
      expect(
        second.permits('request', {'operation': 'camera.connect'}),
        isFalse,
      );
    },
  );

  test('a valid OFF policy rechecks after fifteen minutes and throttles offline relaunches', () async {
    void advanceMinutes(int minutes) {
      final elapsed = Duration(minutes: minutes).inMilliseconds;
      wall += elapsed;
      uptime += elapsed;
    }

    core.replies['activation.policy'] = {'policy': await policy(false, 1)};
    final first = launch();
    await until(
      () => first.allowsBusiness && !first.pending && storage.snapshot != null,
    );
    final initialSnapshot = storage.snapshot;
    core.replies.clear();
    core.operations.clear();

    first.suspend();
    advanceMinutes(14);
    await first.resume();
    expect(core.operations, isEmpty);

    first.suspend();
    advanceMinutes(2);
    await first.resume();
    expect(core.operations, ['activation.policy']);
    expect(first.allowsBusiness, isTrue);
    await until(() => storage.snapshot != initialSnapshot);

    first.dispose();
    active.remove(first);
    core.operations.clear();
    core.replies['activation.policy'] = {
      'policy': await policy(true, 2, at: wall),
    };
    final second = launch();
    await until(() => second.allowsBusiness && !second.pending);
    expect(core.operations, isEmpty);

    second.dispose();
    active.remove(second);
    advanceMinutes(16);
    core.replies['activation.policy'] = {
      'policy': await policy(true, 2, at: wall),
    };
    final third = launch();
    await until(() => third.stage == ActivationStage.signIn && !third.pending);
    expect(core.operations, ['activation.policy']);
    expect(third.permits('request', {'operation': 'media.render'}), isFalse);
  });

  test(
    'a forced refresh sees newly enabled activation before the interval',
    () async {
      core.replies['activation.policy'] = {'policy': await policy(false, 1)};
      final activation = launch();
      await until(() => activation.allowsBusiness && !activation.pending);
      core.operations.clear();
      core.replies['activation.policy'] = {'policy': await policy(true, 2)};

      await activation.refresh(force: true);

      expect(core.operations, ['activation.policy']);
      expect(activation.stage, ActivationStage.signIn);
    },
  );

  test('the last observed on policy survives an offline process relaunch and rejects an old OFF', () async {
    core.replies['activation.policy'] = {'policy': await policy(true, 2)};
    final first = launch();
    await until(
      () => first.stage == ActivationStage.signIn && storage.snapshot != null,
    );
    expect(first.permits('request', {'operation': 'media.render'}), isFalse);
    expect(first.permits('request', {'operation': 'account.login'}), isTrue);
    first.dispose();
    active.remove(first);
    core.replies.clear();
    core.operations.clear();
    final second = launch();
    await until(() => second.stage == ActivationStage.signIn);
    expect(core.operations, isEmpty);
    core.replies['activation.policy'] = {
      'policy': await policy(false, 1, at: issued - 1000),
    };
    await second.refresh(force: true);
    expect(second.enforced, isTrue);
    expect(second.stage, ActivationStage.signIn);

    core.replies['activation.policy'] = {
      'policy': await policy(false, 3, at: issued + 1000),
    };
    await second.refresh(force: true);
    expect(second.enforced, isFalse);
    expect(second.allowsBusiness, isTrue);
  });

  test('a grant cannot be used by another installation or account', () async {
    state.signIn(account, issued + lease);
    final on = await policy(true, 2);
    core.replies['activation.policy'] = {'policy': on};
    core.replies['activation.status'] = {
      'accountId': account,
      'policy': on,
      'grant': await grant(account, 'different-installation-0123456789012345'),
    };
    final activation = launch();
    await until(
      () =>
          core.operations.contains('activation.status') && !activation.pending,
    );
    expect(activation.allowsBusiness, isFalse);
    core.replies['activation.status']!['grant'] = await grant(
      account,
      storage.installationId,
    );
    await activation.refresh(force: true);
    expect(activation.allowsBusiness, isTrue);
    state.signIn(otherAccount, issued + lease);
    await until(() => !activation.pending);
    expect(activation.stage, ActivationStage.activate);
    expect(activation.permits('request', {'operation': 'photo.copy'}), isFalse);
  });

  test(
    'expiry, invalid signature, clock rollback and reboot stop offline grants',
    () async {
      state.signIn(account, issued + lease);
      final on = await policy(true, 2);
      core.replies['activation.policy'] = {'policy': on};
      core.replies['activation.status'] = {
        'accountId': account,
        'policy': on,
        'grant': await grant(account, storage.installationId, ttl: 600000),
      };
      final activation = launch();
      await until(() => activation.allowsBusiness && !activation.pending);
      core.replies['activation.status']!['policy'] = '${on}garbage';
      await activation.refresh(force: true);
      expect(activation.allowsBusiness, isTrue);
      core.replies.clear();

      wall += 600001;
      uptime += 600001;
      await activation.resume();
      expect(activation.stage, ActivationStage.activate);
      wall -= 600001;
      await activation.resume();
      expect(activation.stage, ActivationStage.onlineRequired);
      boot = 'boot-2';
      await activation.resume();
      expect(activation.stage, ActivationStage.onlineRequired);
    },
  );

  testWidgets('settings update check stays usable when activation turns on', (
    tester,
  ) async {
    const updates = MethodChannel('cc.huevia/updates');
    const updateEvents = MethodChannel('cc.huevia/update-events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final updateChecks = <String>[];
    messenger.setMockMethodCallHandler(updates, (call) async {
      updateChecks.add(call.method);
      return <String, Object>{};
    });
    messenger.setMockMethodCallHandler(updateEvents, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(updates, null);
      messenger.setMockMethodCallHandler(updateEvents, null);
    });
    state.signIn(account, issued + lease);
    final off = (await tester.runAsync(() => policy(false, 1)))!;
    final on = (await tester.runAsync(() => policy(true, 2)))!;
    core.replies['activation.policy'] = {'policy': off};
    final activation = launch(attach: false);
    await tester.pumpWidget(HueviaApp(state: state, activation: activation));
    await tester.pumpAndSettle();
    final router =
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter;
    router.go('/settings');
    await tester.pumpAndSettle();
    expect(find.text('权益与兑换'), findsNothing);
    final check = find.text('检查更新');
    await tester.ensureVisible(check);

    core.replies['activation.policy'] = {'policy': on};
    core.replies['activation.status'] = {'policy': on, 'accountId': account};
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(activation.stage, ActivationStage.activate);
    expect(find.byType(UpdatesPage), findsOneWidget);
    expect(updateChecks, ['check']);
    expect(find.text('探索 Huevia'), findsNothing);
    expect(find.byType(ActivationPage), findsNothing);
    expect(router.routeInformationProvider.value.uri.path, '/settings');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    active.remove(activation);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'activation keeps the normal shell and checks access separately from navigation',
    (tester) async {
      state.signIn(account, issued + lease);
      final on = (await tester.runAsync(() => policy(true, 2)))!;
      final entitlement = (await tester.runAsync(
        () => grant(account, storage.installationId, ttl: 600000),
      ))!;
      core.replies['activation.policy'] = {'policy': on};
      core.replies['activation.status'] = {'policy': on, 'accountId': account};
      final activation = launch(attach: false);
      await tester.pumpWidget(HueviaApp(state: state, activation: activation));
      for (var index = 0; index < 10; index++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final router =
          tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
              as GoRouter;
      expect(activation.stage, ActivationStage.activate);
      expect(router.routeInformationProvider.value.uri.path, '/presets');
      expect(find.byType(HomeFrame), findsOneWidget);
      expect(find.byType(LibraryPage), findsOneWidget);
      expect(find.byType(ActivationPage), findsNothing);
      expect(find.text('探索 Huevia'), findsNothing);
      for (final label in ['预设', '同步', '相册', '设置']) {
        expect(find.text(label), findsWidgets);
      }

      router.go('/camera');
      await tester.pumpAndSettle();
      expect(find.byType(CameraPage), findsOneWidget);
      router.go('/photos');
      await tester.pumpAndSettle();
      expect(find.byType(PhotosPage), findsOneWidget);
      expect(
        activation.permits('request', {'operation': 'media.render'}),
        isFalse,
      );
      await expectLater(
        core.requestUsbPermission('camera-fixture'),
        throwsA(isA<AppFailure>()),
      );

      router.go('/settings');
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      final activate = find.text('权益与兑换');
      await tester.ensureVisible(activate);
      await tester.tap(activate);
      await tester.pumpAndSettle();
      expect(find.text('激活 Huevia'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(ActivationPage), findsNothing);

      await tester.ensureVisible(activate);
      await tester.tap(activate);
      await tester.pumpAndSettle();
      core.replies['activation.status']!['grant'] = entitlement;
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(
        activation.permits('request', {'operation': 'media.render'}),
        isTrue,
      );
      router.go('/photos');
      await tester.pumpAndSettle();
      expect(find.byType(PhotosPage), findsOneWidget);

      core.replies.clear();
      wall += 600001;
      uptime += 600001;
      await activation.resume();
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/photos');
      expect(find.byType(PhotosPage), findsOneWidget);
      expect(find.byType(ActivationPage), findsNothing);
      expect(activation.allowsBusiness, isFalse);
      expect(tester.takeException(), isNull);
      active.remove(activation);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Settings and activation show entitlement expiry rather than the offline lease',
    (tester) async {
      state.signIn(account, issued + lease);
      final (on, card, trial) = (await tester.runAsync(
        () async => (
          await policy(true, 2),
          await grant(account, storage.installationId),
          await grant(account, storage.installationId, kind: 'trial'),
        ),
      ))!;
      core.replies['activation.policy'] = {'policy': on};
      final response = core.replies['activation.status'] = {
        'policy': on,
        'accountId': account,
      };
      final activation = launch(attach: false);
      await tester.pumpWidget(HueviaApp(state: state, activation: activation));
      await tester.pumpAndSettle();
      final router =
          tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
              as GoRouter;
      router.go('/settings');
      await tester.pumpAndSettle();
      final entry = find.text('权益与兑换');
      await tester.ensureVisible(entry);
      expect(find.textContaining('已激活'), findsNothing);

      final expiry = issued + const Duration(days: 30).inMilliseconds;
      final end = '到期时间 ${formatActivationTime(expiry)}';
      response.addAll({
        'grant': card,
        'entitlement': {'expiresAt': expiry},
      });
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(find.text('已激活 · $end'), findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.text('已激活'), findsOneWidget);
      expect(find.text(end), findsOneWidget);
      expect(
        find.text('离线凭证有效至 ${formatActivationTime(issued + lease)}'),
        findsOneWidget,
      );
      router.pop();
      await tester.pumpAndSettle();

      response['entitlement'] = <String, Object?>{};
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(find.textContaining('永久有效'), findsNothing);
      response['entitlement'] = {'expiresAt': null};
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(find.text('已激活 · 永久有效'), findsOneWidget);

      response.addAll({
        'grant': trial,
        'entitlement': {'expiresAt': expiry},
      });
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(find.text('试用中 · $end'), findsOneWidget);
      state.signIn(null, issued + lease);
      await tester.pumpAndSettle();
      expect(find.textContaining(end), findsNothing);
      active.remove(activation);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a restricted print action opens activation and preserves Settings',
    (tester) async {
      state.signIn(account, issued + lease);
      final on = (await tester.runAsync(() => policy(true, 2)))!;
      core.replies['activation.policy'] = {'policy': on};
      core.replies['activation.status'] = {'policy': on, 'accountId': account};
      final activation = launch(attach: false);
      await tester.pumpWidget(HueviaApp(state: state, activation: activation));
      await tester.pumpAndSettle();
      expect(activation.stage, ActivationStage.activate);
      final router =
          tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
              as GoRouter;
      router.go('/settings');
      await tester.pumpAndSettle();
      final print = find.text('局域网打印');
      await tester.ensureVisible(print);
      await tester.tap(print);
      await tester.pumpAndSettle();
      expect(find.byType(ActivationPage), findsOneWidget);
      expect(find.byType(PhotoPrintPage), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(ActivationPage), findsNothing);
      expect(tester.takeException(), isNull);
      active.remove(activation);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('the normal home appears with unknown policy and no network', (
    tester,
  ) async {
    final activation = launch(attach: false);
    await tester.pumpWidget(HueviaApp(state: state, activation: activation));
    await tester.pumpAndSettle();
    expect(activation.stage, ActivationStage.onlineRequired);
    expect(find.byType(HomeFrame), findsOneWidget);
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(find.byType(ActivationPage), findsNothing);
    expect(find.text('探索 Huevia'), findsNothing);
    expect(
      activation.permits('request', {'operation': 'camera.connect'}),
      isFalse,
    );
    final router =
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter;
    router.go('/camera');
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, '/camera');
    expect(find.byType(CameraPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    active.remove(activation);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('signed-out users can open and close login from activation', (
    tester,
  ) async {
    final on = (await tester.runAsync(() => policy(true, 2)))!;
    core.replies['activation.policy'] = {'policy': on};
    final activation = launch(attach: false);
    await tester.pumpWidget(HueviaApp(state: state, activation: activation));
    await tester.pumpAndSettle();
    expect(activation.stage, ActivationStage.signIn);
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(find.text('登录 Huevia'), findsNothing);
    expect(core.operations, isNot(contains('account.login')));

    final router =
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter;
    router.go('/settings');
    await tester.pumpAndSettle();
    final activate = find.text('权益与兑换');
    await tester.ensureVisible(activate);
    await tester.tap(activate);
    await tester.pumpAndSettle();
    expect(find.text('登录 Huevia'), findsOneWidget);
    final login = find.text('登录账号');
    await tester.ensureVisible(login);
    await tester.tap(login);
    await tester.pumpAndSettle();
    expect(find.text('账号登录'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ActivationPage), findsOneWidget);
    expect(find.text('登录 Huevia'), findsOneWidget);
    await tester.tap(login);
    await tester.pumpAndSettle();
    core.replies['activation.status'] = {'policy': on, 'accountId': account};
    state.signIn(account, issued + lease);
    await tester.pumpAndSettle();
    expect(find.text('激活 Huevia'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(ActivationPage), findsNothing);
    expect(tester.takeException(), isNull);
    active.remove(activation);
    await tester.pumpWidget(const SizedBox());
  });
}
