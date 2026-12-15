import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_recipe_actions.dart' show aiSampleJpeg;
import 'package:huevia/ai_recipe_feed.dart';
import 'package:huevia/ai_recipe_store.dart';
import 'package:huevia/ai_retouch_templates.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/library.dart';
import 'package:huevia/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'editor_color_workspace_test.dart' show frames;
import 'editor_menu_prototype_test.dart' show PrototypeMenuCore, untilMenu;
import 'editor_realtime_preview_test.dart' show RealtimeState;

const _story = {
  'id': 'summer',
  'mode': 'image',
  'source': 'community',
  'author': '小岸',
  'prompt': '保留主体，背景加入傍晚的暖光。',
  'name': '海岸夕阳',
  'category': '海滨',
  'tags': ['假日'],
  'updatedAt': '2026-12-12T00:00:00Z',
  'favoriteCount': 12,
  'version': 2,
};
const _portrait = {
  'id': 'portrait',
  'mode': 'color',
  'source': 'official',
  'name': '清透人像',
  'prompt': '稍微降低高光，保留肤色。',
  'category': '人像',
  'style': 2,
  'updatedAt': '2026-12-13T00:00:00Z',
};

class _FeedCore extends PrototypeMenuCore {
  final recipeCalls = <(String, Json)>[];
  int sample = 0;
  bool stagingSamples = false;
  bool friendSamples = false;
  bool supportsSamples = true;
  Completer<void>? capabilitiesGate;
  String? receivedSample;
  Iterable<(String, Json)> get shareCalls => recipeCalls.where(
    (event) =>
        event.$2['path']?.toString().startsWith('/ai-recipes/share') == true,
  );
  bool offline = false;
  bool withdrawn = false;
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    recipeCalls.add((op, payload));
    if ((stagingSamples || friendSamples) && op == 'draft.load') return {};
    if ((stagingSamples || friendSamples) && op == 'media.originalPreview') {
      final folder = Directory('$root/previews')..createSync(recursive: true);
      final input = sample++ == 0 ? 'neon-street' : 'rainy-tokyo';
      final f = File('assets/ai-recipes/$input.jpg')
          .copySync('${folder.path}/$sample.jpg');
      if (friendSamples) {
        // A valid JPEG comment must not reach a friend, even if the renderer
        // left it in a preview. Use different pixels on the second pick.
        final bytes = f.readAsBytesSync();
        final private = ascii.encode('private-location-$sample');
        f.writeAsBytesSync([
          0xff,
          0xd8,
          0xff,
          0xfe,
          0,
          private.length + 2,
          ...private,
          ...bytes.skip(2),
        ]);
      }
      return {'path': f.path};
    }
    if (op == 'ui.preferences.set') return payload;
    if (op == 'online.page') return {'items': [], 'categories': []};
    if (op == 'personal.status') {
      return {'owner': payload['owner'], 'conflicts': 0};
    }
    if (op == 'community.get' && payload['path'] == '/ai-recipes/submissions') {
      return {'items': []};
    }
    if (op == 'community.get' &&
        payload['path'] == '/ai-recipes/share-capabilities') {
      await capabilitiesGate?.future;
      return {if (supportsSamples) 'sampleRequired': true};
    }
    if (op == 'community.write' && payload['path'] == '/ai-recipes/shares') {
      return {
        'code': 'HV-1234-ABCD-5678',
        'url': 'https://huevia.cc/s/HV-1234-ABCD-5678',
        'name': '海岸夕阳',
        'hasSample': true,
      };
    }
    if (op == 'community.get' &&
        payload['path'] == '/ai-recipes/shares/HV-1234-ABCD-5678') {
      return {
        'recipe': {..._story, 'name': '好友海岸', 'prompt': '好友的独立要求'},
        'snapshotId': 'friend-abc',
        if (receivedSample != null) 'afterBase64': receivedSample,
      };
    }
    if (op == 'community.get' && payload['path'] == '/ai-recipes/catalog') {
      if (offline) throw const AppFailure('server.example/private/error');
      return {
        'items': [_portrait, if (!withdrawn) _story],
        'categories': [
          {'name': '人像'},
          {'name': '海滨'},
        ],
      };
    }
    if (op == 'community.write') return {};
    return super.call(op, payload, jobId);
  }
}

Future<(_FeedCore, RealtimeState)> _open(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool guest = true,
  TargetPlatform platform = TargetPlatform.android,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({});
  final core = _FeedCore();
  final state = RealtimeState(core)
    ..photos = [
      Photo(core.source.path, '测试照片.png', const {'width': 1, 'height': 1}),
    ];
  if (!guest) state.changeOwner();
  const events = MethodChannel('cc.huevia/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(events, (_) async => null);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await frames(tester, count: 3);
    messenger.setMockMethodCallHandler(events, null);
    state.dispose();
    if (Directory(core.root).existsSync()) {
      await tester.runAsync(() async {
        try {
          await Directory(core.root).delete(recursive: true);
        } on FileSystemException {
          /* Temporary preview still in use. */
        }
      });
    }
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.light).copyWith(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: true,
          textScaler: TextScaler.linear(scale),
        ),
        child: child!,
      ),
      home: LibraryPage(state: state),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('AI 配方'));
  await tester.pumpAndSettle();
  return (core, state);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

final _pick = find.byKey(const Key('ai-share-pick-sample'));
final _sample = find.byKey(const Key('ai-share-sample'));
final _received = find.byKey(const Key('ai-received-sample'));
final _consent = find.byType(CheckboxListTile);
final _create = find.widgetWithText(FilledButton, '生成链接和配方码');

Future<(_FeedCore, RealtimeState)> _openFriendShare(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  final (core, state) = await _open(
    tester,
    guest: false,
    size: size,
    scale: scale,
  );
  core.friendSamples = true;
  await _tap(tester, find.text('海岸夕阳'));
  await _tap(tester, find.byTooltip('分享给朋友'));
  return (core, state);
}

Future<void> _chooseSample(WidgetTester tester, _FeedCore core) async {
  await _tap(tester, _pick);
  final count = core.sample;
  await tester.tap(find.byKey(ValueKey('ai-photo-${core.source.path}')));
  await untilMenu(
    tester,
    () =>
        core.sample > count &&
        _sample.evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  await tester.pumpAndSettle();
}

String _shownJpeg(WidgetTester tester, Finder preview) {
  final image = tester.widget<Image>(
    find.descendant(of: preview, matching: find.byType(Image), matchRoot: true),
  );
  final provider = image.image;
  final source = provider is ResizeImage ? provider.imageProvider : provider;
  return base64Encode((source as MemoryImage).bytes);
}

// Image recipes keep prompts out of the compact dock. Verify the actual
// editable request from the public or friend snapshot before closing it.
Future<void> _expectImagePrompt(WidgetTester tester, String prompt) async {
  expect(find.text(prompt), findsNothing);
  await _tap(tester, find.byKey(const Key('ai-edit-template')));
  expect(find.widgetWithText(TextField, prompt), findsOneWidget);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('ai-request')).hitTestable(), findsOneWidget);
}

void main() {
  testWidgets(
    'Recipes between online and saved presets have independent filters and offline cache',
    (tester) async {
      final (core, state) = await _open(tester);
      expect(
        tester.getCenter(find.text('AI 配方')).dx,
        greaterThan(tester.getCenter(find.text('在线预设')).dx),
      );
      expect(
        tester.getCenter(find.text('AI 配方')).dx,
        lessThan(tester.getCenter(find.text('我的预设')).dx),
      );
      expect(
        tester.getCenter(find.text('清透人像')).dx,
        lessThan(tester.getCenter(find.text('海岸夕阳')).dx),
      );
      await _tap(tester, find.text('热门'));
      expect(
        tester.getCenter(find.text('清透人像')).dx,
        greaterThan(tester.getCenter(find.text('海岸夕阳')).dx),
      );
      await _tap(tester, find.text('人像'));
      expect(find.text('海岸夕阳'), findsNothing);
      await _tap(tester, find.text('全部'));
      await _tap(tester, find.byTooltip('筛选 AI 配方'));
      await _tap(tester, find.text('社区'));
      await _tap(tester, find.text('应用'));
      expect(find.text('清透人像'), findsNothing);
      await _tap(tester, find.byTooltip('搜索 AI 配方'));
      expect(find.text('输入配方码'), findsOneWidget);
      for (final term in ['小岸', '假日', '暖光']) {
        await tester.enterText(find.byType(TextField), term);
        await tester.pumpAndSettle();
        expect(find.text('海岸夕阳'), findsOneWidget);
      }
      await tester.enterText(find.byType(TextField), '不存在');
      await tester.pumpAndSettle();
      await _tap(tester, find.text('清除筛选和搜索'));
      expect(find.text('清透人像'), findsOneWidget);
      core.offline = true;
      await AiRecipeStore.of(state).refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('已保留本机配方'), findsOneWidget);
      expect(find.textContaining('server.example'), findsNothing);
      expect(find.text('海岸夕阳'), findsOneWidget);
      await _tap(tester, find.text('在线预设'));
      expect(find.byTooltip('发布预设'), findsOneWidget);
      await _tap(
        tester,
        find.descendant(
          of: find.byType(CapsuleSwitch),
          matching: find.text('我的预设'),
        ),
      );
      expect(find.byTooltip('导入本地预设'), findsOneWidget);
      expect(
        core.recipeCalls.where(
          (r) => r.$1 == 'community.write' || r.$1.startsWith('media.ai'),
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'Versioned save, favorite, reporting, withdrawal and private data remain independent',
    (tester) async {
      final (core, state) = await _open(tester, guest: false);
      final store = AiRecipeStore.of(state);
      await _tap(tester, find.text('海岸夕阳'));
      expect(find.text('小岸'), findsOneWidget);
      expect(find.textContaining('第 2 版'), findsOneWidget);
      expect(find.byTooltip('分享给朋友'), findsOneWidget);
      await _tap(tester, find.text('收藏'));
      expect(find.text('已收藏'), findsOneWidget);
      await _tap(tester, find.text('存为我的配方'));
      expect(find.text('已保存到我的'), findsOneWidget);
      expect(store.mine.single.originId, 'summer');
      expect(store.mine.single.originVersion, 2);
      expect(store.mine.single.prompt, _story['prompt']);
      expect(store.enabled, isFalse);
      await _tap(tester, find.text('举报这份配方'));
      await _tap(tester, find.text('样片与效果不符'));
      expect(
        core.recipeCalls
            .where((r) => r.$1 == 'community.write')
            .map((r) => r.$2['path']),
        ['/ai-recipes/summer/favorite', '/ai-recipes/summer/report'],
      );
      core.withdrawn = true;
      await store.refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('配方已更新或下架'), findsOneWidget);
      expect(find.text('用我的照片试用'), findsNothing);
      expect(store.mine.single.prompt, _story['prompt']);
    },
  );

  testWidgets('Use in current editor returns only the recipe and no picker', (
    tester,
  ) async {
    final (core, state) = await _open(tester);
    final item = AiRecipeStore.of(state).catalog.last;
    final result = showAiRecipeDetail(
      tester.element(find.byType(AiRecipeFeed)),
      state,
      item,
      inEditor: true,
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('用当前照片试用'));
    expect(await result, same(item));
    expect(find.text('从设备导入照片'), findsNothing);
    expect(core.recipeCalls.where((r) => r.$1.startsWith('media.ai')), isEmpty);
  });

  testWidgets('Disabled business access never starts a catalog request', (
    tester,
  ) async {
    final core = HueviaCore();
    final state = AppState(core);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: AiRecipeFeed(
          state: state,
          sourceSwitch: const Text('AI 配方'),
          enabled: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('AI 配方'), findsOneWidget);
    expect(find.text('雨夜电影'), findsNothing);
    expect(
      tester
          .widget<HueIconButton>(
            find.ancestor(
              of: find.byTooltip('发布 AI 配方到社区'),
              matching: find.byType(HueIconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(core.recentOperations, isEmpty);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'Publishing waits for sample consent and keeps private sync off',
    (tester) async {
      final (core, state) = await _open(tester, guest: false);
      final store = AiRecipeStore.of(state);
      store.library.shelves[AiEditMode.color]!.save(
        name: '街角暖光',
        prompt: '降低高光',
        category: '人像',
      );
      await store.persist();
      core.stagingSamples = true;
      await _tap(tester, find.byTooltip('发布 AI 配方到社区'));
      final writes = core.recipeCalls.where(
        (item) => item.$1 == 'community.write',
      );
      for (final i in [0, 1]) {
        await _tap(tester, find.byType(OutlinedButton).at(i));
        await tester.tap(find.byKey(ValueKey('ai-photo-${core.source.path}')));
        for (var j = 0; j < 30; j++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 80));
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
              find.text('预览公开内容').evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
      }
      await _tap(tester, find.text('预览公开内容'));
      final confirm = find.widgetWithText(FilledButton, '确认提交审核');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      expect(writes, isEmpty);
      await _tap(tester, find.byType(CheckboxListTile));
      await _tap(tester, confirm);
      expect(writes.single.$2['path'], '/ai-recipes/submissions');
      final body = object(writes.single.$2['body']);
      expect(body.keys.toSet(), {
        'recipe',
        'beforeBase64',
        'afterBase64',
        'consent',
      });
      expect(body['consent'], true);
      expect(body['recipe']['name'], '街角暖光');
      expect(store.enabled, false);
      expect(body['afterBase64'], isNot(body['beforeBase64']));
    },
  );

  testWidgets('Leaving the submission page refreshes the public list only', (
    tester,
  ) async {
    final (core, state) = await _open(tester, guest: false);
    await _tap(tester, find.byTooltip('发布 AI 配方到社区'));
    expect(find.text('发布到社区'), findsOneWidget);
    core.withdrawn = true;
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('海岸夕阳'), findsNothing);
    expect(find.text('清透人像'), findsOneWidget);
    expect(
      core.recipeCalls.where((r) => r.$2['path'] == '/ai-recipes/catalog'),
      hasLength(2),
    );
    expect(core.recipeCalls.where((r) => r.$1 == 'community.write'), isEmpty);
    expect(AiRecipeStore.of(state).enabled, isFalse);
  });

  testWidgets(
    'Friend share requires fresh consent per sample and sends only the approved JPEG',
    (tester) async {
      final (core, state) = await _openFriendShare(
        tester,
        size: const Size(320, 568),
        scale: 1.3,
      );
      final store = AiRecipeStore.of(state);
      expect(tester.widget<FilledButton>(_create).onPressed, isNull);
      expect(_sample, findsNothing);
      await _chooseSample(tester, core);
      final first = _shownJpeg(tester, _sample);
      expect(tester.widget<CheckboxListTile>(_consent).value, isFalse);
      expect(tester.widget<FilledButton>(_create).onPressed, isNull);
      await _tap(tester, _consent);
      expect(tester.widget<FilledButton>(_create).onPressed, isNotNull);
      await _chooseSample(tester, core);
      final second = _shownJpeg(tester, _sample);
      expect(second, isNot(first));
      expect(tester.widget<CheckboxListTile>(_consent).value, isFalse);
      expect(tester.widget<FilledButton>(_create).onPressed, isNull);
      expect(core.shareCalls, isEmpty);
      await _tap(tester, _consent);
      await _tap(tester, _create);
      expect(core.shareCalls.map((c) => (c.$1, c.$2['path'])), [
        ('community.get', '/ai-recipes/share-capabilities'),
        ('community.write', '/ai-recipes/shares'),
      ]);
      final check = core.shareCalls.first.$2;
      expect(check.containsKey('body'), isFalse);
      expect(check.containsKey('afterBase64'), isFalse);
      final post = core.shareCalls.last.$2;
      expect(post['method'], 'POST');
      expect(post['ownerId'], state.signedInOwner);
      final body = object(post['body']);
      expect(body.keys.toSet(), {'recipe', 'afterBase64', 'consent'});
      expect(body['consent'], true);
      expect(
        body['recipe'],
        store.catalog.singleWhere((r) => r.id == 'summer').toJson(),
      );
      expect(body['afterBase64'], second);
      expect(
        latin1.decode(base64Decode(second)),
        isNot(contains('private-location')),
      );
      expect(jsonEncode(body), isNot(contains('测试照片.png')));
      expect(find.textContaining('HV-1234-ABCD-5678'), findsOneWidget);
      expect(store.enabled, isFalse);
      expect(store.mine, isEmpty);
      expect(
        core.recipeCalls.where((e) => e.$1.startsWith('media.ai')),
        isEmpty,
      );
      expect(
        core.recipeCalls.where((e) => e.$1 == 'community.write'),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'Friend share picker and dialog cancellation never upload a sample',
    (tester) async {
      final (core, _) = await _openFriendShare(tester);
      await _tap(tester, _pick);
      await _tap(tester, find.byTooltip('返回'));
      expect(core.sample, 0);
      expect(_sample, findsNothing);
      expect(tester.widget<FilledButton>(_create).onPressed, isNull);
      await _chooseSample(tester, core);
      await _tap(tester, _consent);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('配方详情'), findsOneWidget);
      expect(_sample, findsNothing);
      expect(core.shareCalls, isEmpty);
      expect(core.recipeCalls.where((e) => e.$1 == 'community.write'), isEmpty);
    },
  );

  testWidgets('Friend share with a legacy server fails closed before upload', (
    tester,
  ) async {
    final (core, _) = await _openFriendShare(tester);
    core.supportsSamples = false;
    await _chooseSample(tester, core);
    await _tap(tester, _consent);
    await _tap(tester, _create);
    expect(core.shareCalls.single.$1, 'community.get');
    expect(core.shareCalls.single.$2['path'], '/ai-recipes/share-capabilities');
    expect(core.recipeCalls.where((e) => e.$1 == 'community.write'), isEmpty);
    expect(find.text('系统分享'), findsNothing);
  });

  testWidgets(
    'Friend share consent expires if the account changes before upload',
    (tester) async {
      final (core, state) = await _openFriendShare(tester);
      await _chooseSample(tester, core);
      await _tap(tester, _consent);
      final gate = core.capabilitiesGate = Completer<void>();
      await tester.ensureVisible(_create);
      await tester.pumpAndSettle();
      await tester.tap(_create);
      await tester.pump();
      expect(core.shareCalls.single.$1, 'community.get');
      state.restoreOwner();
      gate.complete();
      await tester.pumpAndSettle();
      expect(core.recipeCalls.where((e) => e.$1 == 'community.write'), isEmpty);
      expect(find.text('系统分享'), findsNothing);
    },
  );

  testWidgets(
    'Friend share recipient previews a sample without saving it to a private recipe',
    (tester) async {
      final (core, state) = await _open(tester);
      final sample = File('assets/ai-recipes/portrait-smile.jpg')
          .readAsBytesSync();
      core.receivedSample = base64Encode(sample);
      await _tap(tester, find.byTooltip('搜索 AI 配方'));
      await _tap(tester, find.text('输入配方码'));
      await tester.enterText(find.byType(TextField).last, 'HV-1234-ABCD-5678');
      await _tap(tester, find.text('查看配方'));
      expect(_received, findsOneWidget);
      expect(_shownJpeg(tester, _received), base64Encode(aiSampleJpeg(sample)));
      expect(find.text('好友的独立要求'), findsOneWidget);
      await _tap(tester, find.text('存为我的配方'));
      final copy = AiRecipeStore.of(state).mine.single;
      expect(copy.prompt, '好友的独立要求');
      expect(copy.afterUrl, isEmpty);
      expect(copy.toJson().containsKey('afterBase64'), isFalse);
      expect(core.shareCalls.single.$1, 'community.get');
      expect(
        core.recipeCalls.where((e) => e.$1.startsWith('media.ai')),
        isEmpty,
      );
    },
  );

  testWidgets(
    'Pasted friend link tries a private snapshot absent from the public catalog',
    (tester) async {
      final (core, state) = await _open(tester);
      await _tap(tester, find.byTooltip('搜索 AI 配方'));
      await _tap(tester, find.text('输入配方码'));
      await tester.enterText(
        find.byType(TextField).last,
        'https://huevia.cc/s/HV-1234-ABCD-5678',
      );
      await _tap(tester, find.text('查看配方'));
      expect(_received, findsNothing);
      await _tap(tester, find.text('用这份配方'));
      await tester.tap(find.byKey(ValueKey('ai-photo-${core.source.path}')));
      await untilMenu(
        tester,
        () => find.byKey(const Key('ai-request')).evaluate().isNotEmpty,
      );
      await frames(tester);
      await _expectImagePrompt(tester, '好友的独立要求');
      expect(
        AiRecipeStore.of(state).catalog.where((r) => r.id == 'friend-abc'),
        isEmpty,
      );
      expect(
        core.recipeCalls.where(
          (r) => r.$1.startsWith('media.ai') || r.$1 == 'community.write',
        ),
        isEmpty,
      );
    },
  );

  for (final size in const [Size(320, 568), Size(844, 390), Size(800, 1280)]) {
    testWidgets('Feed and comparison remain usable at $size with larger text', (
      tester,
    ) async {
      final (_, state) = await _open(tester, size: size, scale: 1.4);
      await _tap(tester, find.text('清透人像'));
      expect(find.text('存为我的配方').hitTestable(), findsOneWidget);
      expect(find.text('用我的照片试用').hitTestable(), findsOneWidget);
      final compare = find.bySemanticsLabel('对比原图和效果');
      await tester.drag(compare, const Offset(30, 0));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('用我的照片试用'));
      expect(find.text('从设备导入照片'), findsOneWidget);
      await _tap(tester, find.byTooltip('返回'));
      expect(find.text('配方详情'), findsOneWidget);
      state.changeOwner();
      await tester.pumpAndSettle();
      expect(find.text('用我的照片试用'), findsNothing);
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'Trial opens AI editor with selected image recipe on $platform without sending',
      (tester) async {
        final (core, state) = await _open(tester, platform: platform);
        await _tap(tester, find.text('海岸夕阳'));
        await _tap(tester, find.text('用我的照片试用'));
        await tester.tap(find.byKey(ValueKey('ai-photo-${core.source.path}')));
        await untilMenu(
          tester,
          () => find.byKey(const Key('ai-request')).evaluate().isNotEmpty,
        );
        await frames(tester);
        expect(
          tester
              .widget<EditorPage>(find.byType(EditorPage))
              .initialAiRecipe
              ?.id,
          'summer',
        );
        await _expectImagePrompt(tester, _story['prompt']! as String);
        expect(find.text('生成新图'), findsWidgets);
        expect(
          core.recipeCalls.where(
            (r) => r.$1.startsWith('media.ai') || r.$1 == 'community.write',
          ),
          isEmpty,
        );
        expect(AiRecipeStore.of(state).mine, isEmpty);
        expect(tester.takeException(), isNull);
        // Preserve the editor's standard back stack: close AI, then the photo.
        await tester.binding.handlePopRoute();
        await frames(tester, count: 2);
        expect(find.byKey(const Key('ai-request')), findsNothing);
        await tester.binding.handlePopRoute();
        await untilMenu(tester, () => find.text('配方详情').evaluate().isNotEmpty);
        await frames(tester);
        expect(find.text('用我的照片试用').hitTestable(), findsOneWidget);
      },
    );
  }
}
