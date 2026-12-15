import 'dart:async';

import 'package:flutter/material.dart';

import 'activation_access.dart';
import 'ai_recipe_actions.dart';
import 'ai_recipe_store.dart';
import 'ai_retouch_shelf.dart' show aiTemplateTint;
import 'ai_retouch_templates.dart';
import 'domain.dart';
import 'editing_viewport.dart';
import 'editor.dart';
import 'legacy_glass_sheet.dart';
import 'legacy_sheets.dart';
import 'photo_grid.dart';
import 'profile.dart' show signInForPresetSave;
import 'raw_develop.dart';
import 'theme.dart';
import 'widgets.dart';

part 'ai_recipe_feed_detail.dart';
part 'ai_recipe_feed_picker.dart';

String _author(AiEditTemplate recipe) => recipe.source == 'official'
    ? 'Huevia 官方'
    : recipe.author.isEmpty
    ? '社区作者'
    : recipe.author;
String _category(AiEditTemplate recipe) =>
    recipe.category.isEmpty ? '未分类' : recipe.category;

class AiRecipeFeed extends StatefulWidget {
  const AiRecipeFeed({
    super.key,
    required this.state,
    required this.sourceSwitch,
    required this.enabled,
  });
  final AppState state;
  final Widget sourceSwitch;
  final bool enabled;

  @override
  State<AiRecipeFeed> createState() => _AiRecipeFeedState();
}

class _AiRecipeFeedState extends State<AiRecipeFeed> {
  late final store = AiRecipeStore.of(widget.state);
  bool searching = false, popular = false, busy = false, failed = false;
  String query = '', category = '', source = '', mode = '', collection = '';
  bool get hasFilters =>
      category.isNotEmpty ||
      source.isNotEmpty ||
      mode.isNotEmpty ||
      collection.isNotEmpty;
  final scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.enabled) unawaited(refresh());
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    if (busy || !widget.enabled || !widget.state.core.businessEnabled) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      await store.refresh();
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void change(VoidCallback update) {
    setState(update);
    if (scroll.hasClients && scroll.offset > 0) scroll.jumpTo(0);
  }

  List<AiEditTemplate> matches() {
    final term = query.trim().toLowerCase();
    final catalog = store.catalog;
    final results = catalog.indexed.where((entry) {
      final r = entry.$2;
      if (mode.isNotEmpty && r.mode.name != mode ||
          source.isNotEmpty && r.source != source ||
          category.isNotEmpty && _category(r) != category ||
          collection == 'pinned' && !store.pinned(r) ||
          collection == 'saved' && !store.saved(r)) {
        return false;
      }
      return term.isEmpty ||
          [
            r.name,
            r.prompt,
            r.description,
            _author(r),
            _category(r),
            ...r.tags,
          ].any((text) => text.toLowerCase().contains(term));
    }).toList();
    results.sort((a, b) {
      if (popular) {
        final rank = b.$2.favoriteCount.compareTo(a.$2.favoriteCount);
        if (rank != 0) return rank;
      }
      final date = b.$2.updatedAt.compareTo(a.$2.updatedAt);
      return date != 0 ? date : a.$1.compareTo(b.$1);
    });
    return results.map((entry) => entry.$2).toList();
  }

  Future<void> filters(List<String> categories) async {
    FocusManager.instance.primaryFocus?.unfocus();
    var nextMode = mode,
        nextSource = source,
        nextCategory = category,
        nextCollection = collection;
    final accepted = await showLegacyGlassSheet<bool>(
      context,
      wrap: false,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => HueFloatingSheet(
          title: '筛选 AI 配方',
          closeLabel: '关闭筛选',
          onReset: () => update(() {
            nextMode = nextSource = nextCategory = nextCollection = '';
          }),
          onApply: () => Navigator.pop(sheet, true),
          children: [
            HueSheetChoices(
              title: '修图模式',
              values: [
                ('', '全部'),
                for (final m in AiEditMode.values) (m.name, m.label),
              ],
              selected: nextMode,
              onSelected: (v) => update(() => nextMode = v),
            ),
            HueSheetChoices(
              title: '来源',
              values: const [
                ('', '全部'),
                ('official', '官方'),
                ('community', '社区'),
              ],
              selected: nextSource,
              onSelected: (v) => update(() => nextSource = v),
            ),
            HueSheetChoices(
              title: '收藏与保存',
              values: const [('', '全部'), ('pinned', '已收藏'), ('saved', '已保存')],
              selected: nextCollection,
              onSelected: (v) => update(() => nextCollection = v),
            ),
            HueSheetChoices(
              title: '分类',
              values: [('', '全部'), for (final c in categories) (c, c)],
              columns: 4,
              selected: nextCategory,
              onSelected: (v) => update(() => nextCategory = v),
            ),
          ],
        ),
      ),
    );
    if (accepted == true && mounted) {
      change(() {
        mode = nextMode;
        source = nextSource;
        category = nextCategory;
        collection = nextCollection;
      });
    }
  }

  Future<void> submissions() async {
    if (!requireActiveAccess(context, widget.state)) return;
    try {
      await showAiSubmissions(context, widget.state);
      if (mounted) await refresh();
    } catch (failure) {
      if (mounted) {
        report(context, failure is AppFailure ? failure : '投稿暂不可用，请稍后重试。');
      }
    }
  }

  Future<void> receive() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!requireActiveAccess(context, widget.state)) return;
    try {
      final item = await receiveAiRecipe(context, widget.state);
      if (mounted && item != null) {
        await _tryPhoto(context, widget.state, item);
      }
    } catch (failure) {
      if (mounted) {
        report(context, failure is AppFailure ? failure : '领取配方失败，请重试。');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HuePalette.of(context);
    return Scaffold(
      appBar: HueHeader(
        title: '预设',
        compact: MediaQuery.sizeOf(context).height < 480,
        leading: searching
            ? TextField(
                autofocus: true,
                onChanged: (v) => change(() => query = v),
                decoration: const InputDecoration(
                  hintText: '搜索配方、标签或作者',
                  isDense: true,
                ),
              )
            : null,
        actions: [
          if (searching)
            TextButton(
              onPressed: () => change(() {
                searching = false;
                query = '';
              }),
              child: const Text('取消'),
            )
          else ...[
            HueIconButton(
              kind: HueIconKind.search,
              label: '搜索 AI 配方',
              onPressed: widget.enabled
                  ? () => change(() => searching = true)
                  : null,
            ),
            HueIconButton(
              kind: HueIconKind.plus,
              label: '发布 AI 配方到社区',
              filled: true,
              onPressed: widget.enabled ? submissions : null,
            ),
          ],
        ],
      ),
      body: !widget.enabled
          ? ListView(
              children: [
                widget.sourceSwitch,
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 32,
                  ),
                  child: Text(
                    widget.state.session['logoutPending'] == true
                        ? '正在退出账号，稍后可查看 AI 配方。'
                        : '完成激活后即可查看 AI 配方。',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.secondary),
                  ),
                ),
              ],
            )
          : ListenableBuilder(
              listenable: store,
              builder: (context, _) {
                final rows = matches();
                final categories = <String>{
                  ...store.categories.where((item) => item.isNotEmpty),
                  ...store.catalog.map(_category),
                  if (category.isNotEmpty) category,
                }.toList();
                final columns = MediaQuery.sizeOf(context).width >= 600 ? 4 : 2;
                final blockSize = columns * 3;
                return RefreshIndicator(
                  onRefresh: refresh,
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    controller: scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            widget.sourceSwitch,
                            if (searching)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  icon: const Icon(
                                    Icons.key_outlined,
                                    size: 18,
                                  ),
                                  onPressed: receive,
                                  label: const Text('输入配方码'),
                                ),
                              ),
                            const SizedBox(height: 10),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
                              child: Row(
                                children: [
                                  for (final item in ['', ...categories])
                                    Padding(
                                      padding: const EdgeInsets.only(right: 4),
                                      child: Semantics(
                                        button: true,
                                        selected: item == category,
                                        child: TextButton(
                                          style: TextButton.styleFrom(
                                            foregroundColor: item == category
                                                ? palette.onPrimaryContainer
                                                : palette.ink,
                                            backgroundColor: item == category
                                                ? palette.primaryContainer
                                                : palette.container,
                                            minimumSize: const Size(48, 36),
                                            textStyle: TextStyle(
                                              fontSize: 12,
                                              fontWeight: item == category
                                                  ? FontWeight.w700
                                                  : FontWeight.w400,
                                            ),
                                          ),
                                          onPressed: () =>
                                              change(() => category = item),
                                          child: Text(
                                            item.isEmpty ? '全部' : item,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
                              child: Row(
                                children: [
                                  for (final item in [
                                    (false, '最新'),
                                    (true, '热门'),
                                  ])
                                    Semantics(
                                      selected: popular == item.$1,
                                      child: TextButton(
                                        style: TextButton.styleFrom(
                                          minimumSize: const Size(48, 48),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          foregroundColor: palette.ink,
                                        ),
                                        onPressed: () =>
                                            change(() => popular = item.$1),
                                        child: Text(
                                          item.$2,
                                          style: TextStyle(
                                            decoration: popular == item.$1
                                                ? TextDecoration.underline
                                                : null,
                                            fontWeight: popular == item.$1
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Expanded(
                                    child: Text(
                                      '${rows.length} 份',
                                      maxLines: 1,
                                      textAlign: TextAlign.end,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: palette.secondary,
                                      ),
                                    ),
                                  ),
                                  HueIconButton(
                                    kind: HueIconKind.adjust,
                                    label: hasFilters
                                        ? '筛选 AI 配方，已应用条件'
                                        : '筛选 AI 配方',
                                    filled: hasFilters,
                                    disc: hasFilters,
                                    iconSize: 20,
                                    onPressed: () => filters(categories),
                                  ),
                                ],
                              ),
                            ),
                            if (busy && rows.isEmpty)
                              const LinearProgressIndicator()
                            else if (!busy &&
                                (failed || store.error.isNotEmpty))
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        store.catalog.isEmpty
                                            ? '暂时无法更新配方。'
                                            : '暂时无法更新，已保留本机配方。',
                                        style: TextStyle(
                                          color: palette.secondary,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: refresh,
                                      child: const Text('重试'),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (!busy && rows.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 28, bottom: 36),
                            child: Column(
                              children: [
                                Text(
                                  query.isNotEmpty || hasFilters
                                      ? '没有符合条件的配方'
                                      : '暂时没有公开配方',
                                ),
                                if (query.isNotEmpty || hasFilters)
                                  TextButton(
                                    onPressed: () => change(() {
                                      searching = false;
                                      category = source = mode = collection =
                                          query = '';
                                    }),
                                    child: const Text('清除筛选和搜索'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          14,
                          0,
                          14,
                          108 + hueNavigationInset(context),
                        ),
                        sliver: SliverList.builder(
                          itemCount: (rows.length / blockSize).ceil(),
                          itemBuilder: (context, block) => Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (int col = 0; col < columns; col++)
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                    ),
                                    child: Column(
                                      children: [
                                        for (
                                          int i = col;
                                          i < blockSize &&
                                              block * blockSize + i <
                                                  rows.length;
                                          i += columns
                                        )
                                          _RecipeCard(
                                            state: widget.state,
                                            recipe: rows[block * blockSize + i],
                                            store: store,
                                            ratio: (col.isEven
                                                ? const [1.24, 1.02, .85]
                                                : const [
                                                    .85,
                                                    1.02,
                                                    1.24,
                                                  ])[i ~/ columns],
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class _RecipeCard extends StatelessWidget {
  const _RecipeCard({
    required this.state,
    required this.recipe,
    required this.store,
    required this.ratio,
  });
  final AppState state;
  final AiEditTemplate recipe;
  final AiRecipeStore store;
  final double ratio;

  @override
  Widget build(BuildContext context) {
    final palette = HuePalette.of(context);
    final favorite = store.pinned(recipe);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: InkWell(
        key: ValueKey('ai-feed-${recipe.id}'),
        onTap: () {
          if (!requireActiveAccess(context, state)) return;
          FocusManager.instance.primaryFocus?.unfocus();
          unawaited(showAiRecipeDetail(context, state, recipe));
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 1 / ratio,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(17),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _SampleImage(recipe: recipe),
                    Positioned(
                      bottom: 8,
                      left: 8,
                      right: 8,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _Badge(recipe.mode.label),
                      ),
                    ),
                    if (recipe.afterUrl.isEmpty)
                      const Positioned(top: 8, right: 8, child: _Badge('示意')),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              recipe.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.ink,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 3),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${_author(recipe)} · ${_category(recipe)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.secondary, fontSize: 11),
                  ),
                ),
                Icon(
                  favorite ? Icons.favorite : Icons.favorite_border,
                  size: 13,
                  color: favorite ? palette.primary : palette.secondary,
                ),
                if (recipe.favoriteCount > 0)
                  Text(
                    ' ${recipe.favoriteCount}',
                    style: TextStyle(fontSize: 11, color: palette.secondary),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
