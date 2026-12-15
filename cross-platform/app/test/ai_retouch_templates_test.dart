import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_recipe_feed.dart' show aiRecipeSampleAsset;
import 'package:huevia/ai_retouch_shelf.dart' show AiTemplateTile;
import 'package:huevia/ai_retouch_templates.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/portrait_ai_controls.dart';
import 'package:huevia/retouch_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'editor_menu_prototype_test.dart'
    show PrototypeMenuCore, openMenu, untilMenu;
import 'editor_color_workspace_test.dart' show frames;

String _sample(WidgetTester tester, Finder tile) {
  final image = tester.widget<Image>(
    find.descendant(of: tile, matching: find.byType(Image)),
  );
  final provider = image.image;
  final source = provider is ResizeImage ? provider.imageProvider : provider;
  expect(source, isA<AssetImage>());
  return (source as AssetImage).assetName;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets(
    'all local templates use bundled samples, including personal recipes',
    (tester) async {
      const custom = AiEditTemplate(
        'user1',
        '清透',
        '肤色自然',
        1,
        custom: true,
        categoryName: '人像',
      );
      expect(
        aiRecipeSampleAsset(custom),
        'assets/ai-recipes/portrait-smile.jpg',
      );
      final assets = {
        for (final item in aiTemplates.values.expand((shelf) => shelf))
          aiRecipeSampleAsset(item),
        aiRecipeSampleAsset(
          const AiEditTemplate('user2', '日常', '自然', 2, custom: true),
        ),
      };
      for (final asset in assets) {
        expect((await rootBundle.load(asset)).lengthInBytes, greaterThan(0));
      }
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 96,
            height: 100,
            child: AiTemplateTile(
              item: custom,
              shelf: AiTemplateShelf(AiEditMode.color),
              onTap: () {},
            ),
          ),
        ),
      );
      expect(
        _sample(tester, find.byType(AiTemplateTile)),
        aiRecipeSampleAsset(custom),
      );
    },
  );

  test('AI templates are reusable per account and temporary edits stay on the photo', () async {
    final lib = AiTemplateLibrary('alice');
    final shelf = lib.shelves[AiEditMode.color]!;
    final images = lib.shelves[AiEditMode.image]!;
    expect(shelf.all.length, 8);
    expect(images.all.length, 8);
    final original = shelf.selected;
    shelf.useOnce('稍冷一点');
    expect(original.prompt, isNot('稍冷一点'));
    shelf.toggle(shelf.all[5]);
    expect(shelf.ordered.first.name, '日系柔光');
    shelf.save(name: '我的冷调', prompt: shelf.prompt);
    expect(shelf.ordered.first.name, '我的冷调');
    shelf.save(name: '我的冷调', prompt: '偏蓝，保留高光。', updating: shelf.selected);
    shelf.useOnce('临时补充');
    await lib.persist();
    final reopen = AiTemplateLibrary('alice');
    await reopen.load();
    final saved = reopen.shelves[AiEditMode.color]!;
    expect(saved.prompt, '偏蓝，保留高光。');
    expect(saved.selected.name, '我的冷调');
    expect(saved.pinned(saved.selected), isTrue);
    saved.remove(saved.selected);
    expect(saved.selected.name, '日系柔光');
    expect(images.selected.name, '冬夜飘雪');
    final other = AiTemplateLibrary('bob');
    await other.load();
    expect(other.shelves[AiEditMode.color]!.all.length, 8);
    expect(other.shelves[AiEditMode.color]!.selected.name, '雨夜电影');
  });

  test('built-in templates cannot be replaced, duplicates and invalid entries are rejected', () {
    final shelf = AiTemplateShelf(AiEditMode.image);
    final item = shelf.selected;
    expect(
      () => shelf.save(name: '新名称', prompt: '修改', updating: item),
      throwsA(isA<AppFailure>()),
    );
    expect(
      () => shelf.save(name: item.name, prompt: 'test'),
      throwsA(isA<AppFailure>()),
    );
    expect(() => shelf.useOnce('   '), throwsA(isA<AppFailure>()));
    expect(
      () => shelf.useOnce('sk-1234567890abcdefgh'),
      throwsA(isA<AppFailure>()),
    );
    shelf.remove(item);
    expect(shelf.selected, item);
    shelf.restore({
      'selected': 'missing',
      'mine': [{}, null],
      'favorites': ['missing'],
    });
    expect(shelf.selected, item);
    expect(shelf.ordered.length, 8);
  });

  testWidgets(
    'whole photo portrait shortcut stays inline, preserves the recipe and skips an active request',
    (tester) async {
      final core = PrototypeMenuCore();
      core.portrait.snapshots['start']!['portrait']['faces'] = [];
      final result = await openMenu(
        tester,
        suppliedCore: core,
        size: const Size(568, 320),
        textScale: 1.3,
      );
      await tester.tap(find.text('调节'));
      await frames(tester, count: 4);
      await tester.tap(find.byKey(const Key('editor-adjustment-group-ai')));
      await untilMenu(
        tester,
        () => find.byTooltip('全部配方').evaluate().isNotEmpty,
      );
      final ai = result.state.aiEdit;
      final selected = ai.shelf.selected.id;
      for (final busy in [true, false]) {
        await tester.tap(find.byTooltip('全部配方'));
        await frames(tester, count: 12);
        final pushes = result.routes.pushes;
        ai.sending = busy;
        await tester.tap(find.text('人像 AI 精修'));
        await frames(tester, count: 12);
        expect(find.text('调色配方'), findsNothing);
        if (busy) {
          expect(find.byType(PortraitAiControls), findsNothing);
          expect(find.byType(RetouchWorkspace), findsNothing);
          expect(result.state.embeddedTool, isNull);
          ai.sending = false;
          continue;
        }
        expect(find.byType(RetouchWorkspace), findsNothing);
        expect(find.byType(PortraitAiControls), findsOneWidget);
        expect(find.text('开始精修').hitTestable(), findsOneWidget);
        expect(find.text('手动框选人脸'), findsNothing);
        expect(result.routes.pushes, pushes);
        await tester.binding.handlePopRoute();
        await untilMenu(
          tester,
          () =>
              result.state.embeddedTool == null &&
              find.byTooltip('全部配方').evaluate().isNotEmpty,
        );
        expect(ai.shelf.selected.id, selected);
        expect(tester.takeException(), isNull);
      }
    },
  );

  for (final (size, scale) in [
    (const Size(390, 812), 1.0),
    (const Size(320, 568), 2.0),
    (const Size(568, 320), 1.3),
  ]) {
    testWidgets('AI templates live inside the same editor at $size x$scale', (
      tester,
    ) async {
      final result = await openMenu(tester, size: size, textScale: scale);
      final adjust = find.text('调节');
      await tester.ensureVisible(adjust);
      await tester.tap(adjust);
      await frames(tester, count: 4);
      final photo = find.byKey(const Key('editor-photo-viewport'));
      final originalFrame = tester.getRect(photo);
      final pushes = result.routes.pushes;
      final enter = find.byKey(const Key('editor-adjustment-group-ai'));
      await tester.ensureVisible(enter);
      await tester.tap(enter);
      await untilMenu(
        tester,
        () => find.byKey(const Key('ai-template-strip')).evaluate().isNotEmpty,
      );
      await frames(tester, count: 4);
      expect(result.routes.pushes, pushes);
      expect(tester.getRect(photo), originalFrame);
      expect(find.text('雨夜电影'), findsOneWidget);
      expect(find.text('接入'), findsNothing);
      expect(find.text('接入服务'), findsNothing);
      expect(find.byTooltip('AI 服务设置'), findsNothing);
      expect(find.byKey(const Key('ai-usage')), findsNothing);
      expect(find.text('预览调色').hitTestable(), findsOneWidget);
      final strip = find.byKey(const Key('ai-template-strip'));
      final first = find.byKey(const Key('ai-template-rain'));
      expect(_sample(tester, first), 'assets/ai-recipes/rainy-tokyo.jpg');
      final top = tester.getTopLeft(first);
      await tester.drag(strip, const Offset(0, -100));
      await frames(tester, count: 5);
      expect(tester.getTopLeft(first), top);
      expect(tester.getRect(photo), originalFrame);
      expect(first.hitTestable(at: const Alignment(0, .9)), findsOneWidget);
      final images = find.byKey(const Key('ai-mode-image'));
      await tester.tap(images);
      await frames(tester, count: 4);
      expect(find.text('冬夜飘雪'), findsOneWidget);
      final snowAsset = _sample(
        tester,
        find.byKey(const Key('ai-template-snow')),
      );
      expect(snowAsset, 'assets/ai-recipes/alpine-lake.jpg');
      expect(tester.getRect(photo), originalFrame);
      expect(find.byKey(const Key('ai-request')).hitTestable(), findsOneWidget);
      final gallery = find.byTooltip('全部配方');
      await tester.tap(gallery);
      await frames(tester, count: 12);
      expect(find.text('生成新图配方'), findsOneWidget);
      final snowInGallery = find.byWidgetPredicate(
        (w) => w is AiTemplateTile && w.grid && w.item.id == 'snow',
      );
      expect(_sample(tester, snowInGallery), snowAsset);
      expect(find.text('人像 AI 精修').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('蓝调时刻').last);
      await tester.tap(find.text('蓝调时刻').last);
      await frames(tester, count: 14);
      expect(find.text('生成新图配方'), findsNothing);
      expect(find.text('蓝调时刻'), findsOneWidget);
      final pencil = find.byKey(const Key('ai-edit-template'));
      await tester.tap(pencil);
      await frames(tester, count: 14);
      final prompt = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '修图要求',
      );
      expect(
        (tester.widget<TextField>(prompt)).controller!.text,
        contains('蓝调时刻'),
      );
      await tester.enterText(prompt, '降低饱和度，保留天空');
      final save = find.text('存为我的配方');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await frames(tester, count: 4);
      await tester.enterText(find.byKey(const Key('ai-recipe-name')), '自定义蓝调');
      final confirm = find.text('保存并选用');
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await frames(tester, count: 16);
      expect(find.text('自定义蓝调'), findsOneWidget);
      expect(find.text('降低饱和度，保留天空'), findsNothing);
      expect(find.text('编辑生成要求'), findsOneWidget);
      await tester.tap(pencil);
      await frames(tester, count: 14);
      expect(tester.widget<TextField>(prompt).controller!.text, '降低饱和度，保留天空');
      expect(tester.takeException(), isNull);
    });
  }
}
