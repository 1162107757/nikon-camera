import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/app_activation.dart';
import 'package:huevia/library.dart';
import 'package:huevia/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_activation_test.dart'
    show ActivationCore, ActivationTestState, MemoryStorage, encoded;

void main() {
  testWidgets(
    'AI recipes follow restored and renewed access on the initial presets route',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const issued = 1796716800000;
      const account = 'recipe-account';
      final core = ActivationCore();
      final state = ActivationTestState(core)
        ..signIn(account, issued + 3600000);
      final restore = Completer<void>();
      final policies = (await tester.runAsync(() async {
        final signer = Ed25519();
        final key = await signer.newKeyPair();
        Future<String> policy(bool enabled, int revision) async {
          final payload = encoded(
            utf8.encode(
              jsonEncode({
                'type': 'huevia.activation.policy',
                'enabled': enabled,
                'revision': revision,
                'issuedAt': issued,
                'expiresAt': issued + 3600000,
              }),
            ),
          );
          final signature = await signer.sign(
            ascii.encode(payload),
            keyPair: key,
          );
          return '$payload.${encoded(signature.bytes)}';
        }

        return (
          key: encoded((await key.extractPublicKey()).bytes),
          open: await policy(false, 1),
          locked: await policy(true, 2),
          renewed: await policy(false, 3),
        );
      }))!;
      final activation = AppActivation(
        state: state,
        storage: MemoryStorage(),
        trustedPublicKey: policies.key,
        clock: () async {
          await restore.future;
          return (boot: 'test', monotonicMs: 120000, wallMs: issued);
        },
        wallTime: () => DateTime.fromMillisecondsSinceEpoch(issued),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        state.dispose();
      });
      int reads() => core.requests
          .where((args) => args['path'] == '/ai-recipes/catalog')
          .length;
      core.replies['activation.policy'] = {'policy': policies.open};
      await tester.pumpWidget(HueviaApp(state: state, activation: activation));
      await tester.pump();
      final page = tester.state(find.byType(LibraryPage));
      expect(activation.stage, ActivationStage.checking);
      expect(reads(), 0);

      // Hold the initial branch in place while the signed policy is restored.
      restore.complete();
      await tester.pumpAndSettle();
      expect(activation.stage, ActivationStage.open);
      expect(core.businessEnabled, isTrue);
      await tester.tap(find.text('AI 配方'));
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(LibraryPage)), same(page));
      // No fake response for the catalog: offline users must see the built-ins.
      expect(
        find.text('雨夜电影'),
        findsOneWidget,
        reason:
            'access=${activation.stage}, pageAllowed=${tester.widget<LibraryPage>(find.byType(LibraryPage)).businessAllowed}, catalogReads=${reads()}',
      );
      expect(reads(), 1);

      core.replies['activation.policy'] = {'policy': policies.locked};
      core.replies['activation.status'] = {
        'policy': policies.locked,
        'accountId': account,
      };
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(activation.stage, ActivationStage.activate);
      expect(find.text('雨夜电影'), findsNothing);
      expect(find.text('最新'), findsNothing);
      expect(reads(), 1);

      core.replies['activation.status'] = {
        'policy': policies.renewed,
        'accountId': account,
      };
      await activation.refresh(force: true);
      await tester.pumpAndSettle();
      expect(activation.stage, ActivationStage.open);
      expect(tester.state(find.byType(LibraryPage)), same(page));
      expect(find.text('雨夜电影'), findsOneWidget);
      expect(reads(), 2);
      expect(tester.takeException(), isNull);
    },
  );
}
