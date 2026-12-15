import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:huevia/app_activation.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/main.dart';
import 'package:huevia/photo_list_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_activation_test.dart' show MemoryStorage, encoded;
import 'editor_color_workspace_test.dart' show frames;
import 'editor_menu_prototype_test.dart' show PrototypeMenuCore, untilMenu;

class _IdleCore extends PrototypeMenuCore {
  late String policy;
  int checks = 0, draftLoads = 0;

  @override
  Future<Json> call(String op, [Json args = const {}, String? jobId]) async {
    if (op == 'activation.policy') {
      checks++;
      return {'policy': policy};
    }
    if (op == 'draft.load') draftLoads++;
    if (op == 'gallery.access') return {'access': 'none'};
    if (op == 'photo.stars') return {'keys': []};
    return super.call(op, args, jobId);
  }
}

void main() {
  testWidgets('idle policy renewal keeps the album editor and AI draft', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const events = MethodChannel('cc.huevia/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    final core = _IdleCore();
    final photo = Photo(core.source.path, 'working.png', const {
      'width': 1,
      'height': 1,
      'editingBase': 'RAW_LINEAR_16',
      'rawSource': 'DSC_1234.NEF',
    });
    final state = AppState(core)
      ..ready = true
      ..photos = [photo];
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await frames(tester, count: 3);
      messenger.setMockMethodCallHandler(events, null);
      state.dispose();
      await tester.runAsync(
        () async => Directory(core.root).delete(recursive: true),
      );
    });

    // A short, valid test policy exercises the real periodic refresh in fake time.
    const issued = 1796716800000;
    var elapsed = 0;
    final publicKey = await tester.runAsync(() async {
      final algorithm = Ed25519();
      final keys = await algorithm.newKeyPair();
      final payload = encoded(
        utf8.encode(
          jsonEncode({
            'type': 'huevia.activation.policy',
            'enabled': false,
            'revision': 1,
            'issuedAt': issued,
            'expiresAt': issued + const Duration(minutes: 4).inMilliseconds,
          }),
        ),
      );
      final signature = await algorithm.sign(
        ascii.encode(payload),
        keyPair: keys,
      );
      core.policy = '$payload.${encoded(signature.bytes)}';
      return encoded((await keys.extractPublicKey()).bytes);
    });
    final access = AppActivation(
      state: state,
      storage: MemoryStorage(),
      trustedPublicKey: publicKey!,
      clock: () async =>
          (boot: 'test', wallMs: issued + elapsed, monotonicMs: elapsed),
      wallTime: () => DateTime.fromMillisecondsSinceEpoch(issued + elapsed),
    );
    await tester.pumpWidget(HueviaApp(state: state, activation: access));
    await untilMenu(tester, () => access.allowsBusiness && !access.pending);
    final router =
        tester.widget<MaterialApp>(find.byType(MaterialApp)).routerConfig!
            as GoRouter;
    router.go('/photos');
    await frames(tester);
    bool returned = false;
    unawaited(
      openPhotoList(tester.element(find.byType(HomeFrame)), state, [
        photo,
      ], photo).then((_) => returned = true),
    );
    await frames(tester);
    final editor = find.byType(EditorPage);
    final original = tester.state(editor);
    Finder key(String name) => find.byKey(ValueKey(name));
    Future<void> tap(Finder target) async {
      await untilMenu(tester, () => target.hitTestable().evaluate().isNotEmpty);
      await tester.tap(target);
      await frames(tester, count: 3);
    }

    await tap(find.text('调节'));
    await tap(key('editor-adjustment-group-ai'));
    await tap(key('ai-mode-image'));
    await tap(key('ai-template-neon'));
    await tap(key('ai-edit-template'));
    await tester.enterText(find.byType(TextField), '只在背景添加霓虹反光');
    await tap(find.text('使用本次要求'));
    await frames(tester);
    final initialLoads = core.draftLoads;
    void expectSameEditor() {
      expect(find.byType(PhotoListEditor), findsOneWidget);
      expect(tester.state(editor), same(original));
      expect(core.draftLoads, initialLoads);
      expect(find.text('已修改 · 霓虹街头'), findsOneWidget);
      expect(key('ai-request').hitTestable(), findsOneWidget);
      expect(returned, isFalse);
    }

    expectSameEditor();
    final checks = core.checks;
    elapsed = const Duration(minutes: 2).inMilliseconds;
    await tester.pump(const Duration(minutes: 2));
    await untilMenu(tester, () => core.checks > checks && !access.pending);
    await frames(tester);
    expect(access.allowsBusiness, isTrue);
    expectSameEditor();
    access.suspend();
    await access.resume();
    await frames(tester);
    expectSameEditor();

    await tester.binding.handlePopRoute();
    await frames(tester);
    expect(key('ai-request'), findsNothing);
    await tester.binding.handlePopRoute();
    await frames(tester);
    expect(returned, isTrue);

    // Genuine loss of access still redirects the pushed route, even when
    // the route information provider reports the underlying /photos URI.
    unawaited(
      openPhotoList(tester.element(find.byType(HomeFrame)), state, [
        photo,
      ], photo),
    );
    await frames(tester);
    expect(editor, findsOneWidget);
    elapsed += const Duration(minutes: 4).inMilliseconds;
    await access.resume();
    await frames(tester);
    expect(access.allowsBusiness, isFalse);
    expect(editor, findsNothing);
    expect(
      router.routerDelegate.currentConfiguration.last.matchedLocation,
      '/photos',
    );
    expect(tester.takeException(), isNull);
  });
}
