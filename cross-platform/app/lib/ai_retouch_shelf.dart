import 'dart:async';

import 'ai_recipe_actions.dart';
import 'ai_recipe_feed.dart';
import 'ai_recipe_store.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ai_retouch_templates.dart';
import 'domain.dart';
import 'hue_icons.dart';

const _yellow = Color(0xffffe335);
const _background = Color(0xff23312b);
const _muted = Color(0xffc8cdca);

ColorFilter aiTemplateTint(AiEditMode mode, AiEditTemplate item) {
  final (r, g, b, light, saturation) = (mode == AiEditMode.color
      ? const [
          (.88, 1.0, 1.24, -12, 1.2),
          (1.16, 1.0, .81, 9, .76),
          (1.0, 1.0, 1.02, 20, .85),
          (1.20, .96, .64, -24, 1.25),
          (.72, .93, 1.28, -4, .8),
          (1.07, 1.02, .96, 33, .6),
          (.88, 1.10, .88, -10, 1.35),
          (.92, .94, 1.0, 13, .28),
        ]
      : const [
          (.75, .96, 1.19, 18, .65),
          (1.19, .65, 1.38, -2, 1.4),
          (1.05, 1.05, 1.05, -8, 0.0),
          (1.29, .92, .61, 25, 1.1),
          (.93, 1.03, 1.20, 45, .48),
          (.56, .77, 1.34, -26, 1.16),
          (1.22, .84, .72, 15, .86),
          (1.18, .93, .63, -5, 1.1),
        ])[item.style];
  final m = 1 - saturation;
  return ColorFilter.matrix([
    r * (saturation + .30 * m),
    r * .59 * m,
    r * .11 * m,
    0,
    light.toDouble(),
    g * .30 * m,
    g * (saturation + .59 * m),
    g * .11 * m,
    0,
    light.toDouble(),
    b * .30 * m,
    b * .59 * m,
    b * (saturation + .11 * m),
    0,
    light.toDouble(),
    0,
    0,
    0,
    1,
    0,
  ]);
}

/// Use the catalog's fixed samples in both the strip and the gallery. Only
/// community covers in the gallery come from an author's uploaded image.
class AiTemplateTile extends StatelessWidget {
  const AiTemplateTile({
    super.key,
    required this.item,
    required this.shelf,
    required this.onTap,
    this.grid = false,
  });
  final AiEditTemplate item;
  final AiTemplateShelf shelf;
  final VoidCallback onTap;
  final bool grid;

  ColorFilter get tint => aiTemplateTint(shelf.mode, item);
  Widget badge(HueIconKind icon) => Container(
    width: 18,
    height: 18,
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      color: Color(0xb8121c17),
      shape: BoxShape.circle,
    ),
    child: HueIcon(icon, size: 13, color: _yellow),
  );

  @override
  Widget build(BuildContext context) {
    final selected = shelf.selected.id == item.id;
    return Semantics(
      button: true,
      selected: selected,
      label: item.name,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: const Color(0xff303932),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: BorderSide(
            color: selected ? _yellow : const Color(0x25ffffff),
            width: selected ? 1.25 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (grid && item.community && item.afterUrl.isNotEmpty)
                      Image.network(
                        item.afterUrl,
                        fit: BoxFit.cover,
                        cacheWidth: 240,
                        errorBuilder: (_, e, st) =>
                            const Center(child: Icon(Icons.photo_outlined)),
                      )
                    else
                      ColorFiltered(
                        colorFilter: tint,
                        child: Image.asset(
                          aiRecipeSampleAsset(item),
                          fit: BoxFit.cover,
                          cacheWidth: 220,
                          errorBuilder: (_, e, st) =>
                              const Center(child: HueIcon(HueIconKind.album)),
                        ),
                      ),
                    if (selected)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: badge(HueIconKind.check),
                      ),
                    if (grid && shelf.pinned(item))
                      Positioned(
                        left: 4,
                        top: 4,
                        child: badge(HueIconKind.starFilled),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    height: 1.2,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AiShelfView extends StatefulWidget {
  const AiShelfView({
    super.key,
    required this.shelf,
    required this.onMode,
    required this.onChanged,
    required this.onPreview,
    required this.onPortrait,
    required this.isCurrent,
    required this.recipes,
  });
  final AiTemplateShelf shelf;
  final ValueChanged<AiEditMode> onMode;
  final VoidCallback onChanged, onPreview, onPortrait;
  final bool Function() isCurrent;
  final AiRecipeStore recipes;
  @override
  State<AiShelfView> createState() => _AiShelfViewState();
}

class _AiShelfViewState extends State<AiShelfView> {
  final scroll = ScrollController();
  ModalRoute<dynamic>? _sheetRoute;
  AiTemplateShelf get shelf => widget.shelf;
  double width = 66;

  void reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final left =
          (width + 14) *
          shelf.strip.indexWhere((t) => t.id == shelf.selected.id);
      final end = left + width + 36 - scroll.position.viewportDimension;
      final target = math
          .max(end, math.min(left, scroll.offset))
          .clamp(0.0, scroll.position.maxScrollExtent);
      if (target != scroll.offset) scroll.jumpTo(target);
    });
  }

  @override
  void initState() {
    super.initState();
    reveal();
  }

  @override
  void dispose() {
    final route = _sheetRoute;
    if (route != null) _dismissRetiredSheet(route);
    scroll.dispose();
    super.dispose();
  }

  void _dismissRetiredSheet(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void changed() {
    if (!mounted || !widget.isCurrent()) return;
    widget.onChanged();
    reveal();
  }

  Future<void> sheet({bool gallery = false, bool create = false}) async {
    final theme = Theme.of(context);
    final library = shelf;
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _background,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final route = ModalRoute.of(ctx)!;
        if (!mounted || !widget.isCurrent()) {
          _dismissRetiredSheet(route);
          return const SizedBox.shrink();
        }
        _sheetRoute = route;
        return Theme(
          data: theme,
          child: _AiTemplateSheet(
            shelf: library,
            recipes: widget.recipes,
            gallery: gallery,
            create: create,
            isCurrent: () => mounted && widget.isCurrent(),
          ),
        );
      },
    );
    _sheetRoute = null;
    if (!mounted || !widget.isCurrent()) return;
    if (selected == 'portrait-ai') {
      widget.onPortrait();
      return;
    }
    if (selected != null && selected.startsWith('use-')) {
      widget.onMode(AiEditMode.values.byName(selected.substring(4)));
    }
    if (selected == 'latest') {
      await sheet(gallery: true);
      return;
    }
    if (selected == 'new') {
      await sheet(create: true);
      return;
    }
    changed();
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    final items = shelf.strip;
    width = 66 * scale;
    final current = shelf.selected;
    final image = shelf.mode == AiEditMode.image;
    return LayoutBuilder(
      builder: (context, box) {
        final narrow = box.maxWidth < 370 || scale > 1.25;
        final showGalleryLabel = box.maxWidth >= 330 * scale;
        const gallery = HueIcon(HueIconKind.grid, size: 18);
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 16, right: 10),
                child: SizedBox(
                  height: 44 + (scale - 1) * 8,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0x99101813),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.all(3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final mode in AiEditMode.values)
                                Flexible(
                                  child: Semantics(
                                    selected: shelf.mode == mode,
                                    child: TextButton(
                                      key: ValueKey('ai-mode-${mode.name}'),
                                      onPressed: () => widget.onMode(mode),
                                      style: TextButton.styleFrom(
                                        backgroundColor: shelf.mode == mode
                                            ? const Color(0xff414d45)
                                            : Colors.transparent,
                                        foregroundColor: shelf.mode == mode
                                            ? Colors.white
                                            : _muted,
                                        minimumSize: const Size(52, 36),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            9,
                                          ),
                                        ),
                                        padding: EdgeInsets.symmetric(
                                          horizontal: narrow ? 8 : 14,
                                        ),
                                      ),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          mode.label,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (showGalleryLabel)
                        Tooltip(
                          message: '全部配方',
                          child: TextButton.icon(
                            onPressed: () => sheet(gallery: true),
                            icon: gallery,
                            label: const Text(
                              '全部配方',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        )
                      else
                        IconButton(
                          tooltip: '全部配方',
                          onPressed: () => sheet(gallery: true),
                          icon: gallery,
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: ListView.separated(
                  key: const Key('ai-template-strip'),
                  controller: scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  itemCount: items.length + 1,
                  separatorBuilder: (_, i) => const SizedBox(width: 14),
                  itemBuilder: (ctx, i) {
                    if (i == items.length) {
                      return SizedBox(
                        width: width,
                        child: TextButton(
                          onPressed: () => sheet(create: true),
                          style: TextButton.styleFrom(padding: EdgeInsets.zero),
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              HueIcon(HueIconKind.plus),
                              Text('自定义', style: TextStyle(fontSize: 11)),
                            ],
                          ),
                        ),
                      );
                    }
                    final t = items[i];
                    return SizedBox(
                      width: width,
                      child: AiTemplateTile(
                        key: ValueKey('ai-template-${t.id}'),
                        item: t,
                        shelf: shelf,
                        onTap: () {
                          shelf.select(t);
                          changed();
                        },
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        key: const Key('ai-edit-template'),
                        onPressed: () => sheet(),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          backgroundColor: const Color(0xaa101713),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          minimumSize: const Size(44, 40),
                        ),
                        child: Row(
                          children: [
                            const HueIcon(HueIconKind.edit, size: 15),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                image
                                    ? (shelf.prompt == current.prompt
                                          ? '编辑生成要求'
                                          : '已修改生成要求')
                                    : shelf.prompt == current.prompt
                                    ? shelf.prompt
                                    : '已修改 · ${current.name}',
                                style: const TextStyle(fontSize: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const Key('ai-request'),
                      onPressed: widget.onPreview,
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.symmetric(
                          horizontal: narrow ? 11 : 17,
                        ),
                        minimumSize: const Size(70, 42),
                      ),
                      child: Text(
                        image ? '生成新图' : '预览调色',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AiTemplateSheet extends StatefulWidget {
  const _AiTemplateSheet({
    required this.shelf,
    required this.gallery,
    required this.create,
    required this.isCurrent,
    required this.recipes,
  });
  final AiTemplateShelf shelf;
  final bool gallery, create;
  final bool Function() isCurrent;
  final AiRecipeStore recipes;
  @override
  State<_AiTemplateSheet> createState() => _AiTemplateSheetState();
}

class _AiTemplateSheetState extends State<_AiTemplateSheet> {
  AiTemplateShelf get shelf => widget.shelf;
  AiEditTemplate get current => shelf.selected;
  late final text = TextEditingController(
    text: widget.create ? '' : shelf.prompt,
  );
  late final name = TextEditingController(
    text: widget.create ? '' : current.name,
  );
  int filter = 0;
  late bool naming = widget.create || current.custom;
  bool confirm = false;
  String? error;

  @override
  void dispose() {
    text.dispose();
    store.removeListener(rebuild);
    tags.dispose();
    name.dispose();
    super.dispose();
  }

  void perform(VoidCallback action) {
    if (!widget.isCurrent()) {
      Navigator.pop(context);
      return;
    }
    try {
      action();
      Navigator.pop(context);
    } on AppFailure catch (e) {
      setState(() => error = e.message);
    }
  }

  late String category = shelf.selectedCategory;
  String query = '';
  late String pickedCategory = widget.create ? '' : current.category;
  late final tags = TextEditingController(
    text: widget.create ? '' : current.tags.join(' '),
  );
  AiRecipeStore get store => widget.recipes;
  @override
  void initState() {
    super.initState();
    store.addListener(rebuild);
    if (widget.gallery) unawaited(store.refresh());
  }

  void rebuild() {
    if (mounted && widget.isCurrent()) setState(() {});
  }

  Future<void> showItem(AiEditTemplate item) async {
    if (!item.community) {
      perform(() => shelf.select(item));
      return;
    }
    final chosen = await showAiRecipeDetail(
      context,
      store.state,
      item,
      inEditor: true,
    );
    if (chosen != null && mounted && widget.isCurrent()) {
      perform(() => shelf.select(chosen));
    }
  }

  Future<void> receive() async {
    final r = await receiveAiRecipe(context, store.state);
    if (!mounted || !widget.isCurrent() || r == null) return;
    if (r.mode != shelf.mode) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('切换至${r.mode.label}？'),
          content: const Text('会保留当前模式的临时修图要求。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('切换'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true || !widget.isCurrent()) return;
    }
    store.library.shelves[r.mode]!.chooseForSession(r);
    Navigator.pop(context, 'use-${r.mode.name}');
  }

  Future<void> send(bool publish) async {
    if (text.text.trim() != current.prompt ||
        name.text.trim() != current.name ||
        pickedCategory != current.category ||
        tags.text.trim() != current.tags.join(' ')) {
      setState(() => error = '请先保存修改，再分享这一版配方。');
      return;
    }
    if (publish) {
      await showAiSubmissions(context, store.state, recipe: current);
    } else {
      await shareAiRecipe(context, store.state, current);
    }
  }

  Widget gallery() {
    final source = shelf.ordered
        .where(
          (r) => switch (filter) {
            0 => r.source == 'official',
            1 => shelf.pinned(r),
            2 => r.custom,
            _ => r.community,
          },
        )
        .toList();
    String group(AiEditTemplate r) => r.category.isEmpty ? '未分类' : r.category;
    final available = source.map(group).toSet();
    final choices = {
      '全部',
      ...store.categories.where(available.contains),
      ...available,
    };
    final active = choices.contains(category) ? category : '全部';
    final items = source
        .where(
          (r) =>
              (active == '全部' || group(r) == active) &&
              [
                r.name,
                r.description,
                r.author,
                r.category,
                ...r.tags,
              ].join(' ').toLowerCase().contains(query),
        )
        .toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                onChanged: (v) =>
                    setState(() => query = v.trim().toLowerCase()),
                decoration: const InputDecoration(
                  hintText: '搜索名称、作者或标签',
                  isDense: true,
                  prefixIcon: Icon(Icons.search),
                ),
              ),
            ),
            IconButton(
              tooltip: '刷新配方',
              onPressed: store.refresh,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: '新建配方',
              onPressed: () => Navigator.pop(context, 'new'),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (i, label) in ['官方', '常用', '我的', '社区'].indexed)
                TextButton(
                  onPressed: () => setState(() {
                    filter = i;
                    category = shelf.selectedCategory = '全部';
                  }),
                  style: TextButton.styleFrom(
                    foregroundColor: i == filter ? _yellow : _muted,
                  ),
                  child: Text(label),
                ),
            ],
          ),
        ),
        if (filter == 2)
          Wrap(
            children: [
              TextButton(
                onPressed: () => showAiSync(context, store),
                child: Text(store.enabled ? '配方同步 · 已开' : '配方同步'),
              ),
              TextButton(
                onPressed: () => showAiSubmissions(context, store.state),
                child: const Text('投稿管理'),
              ),
              TextButton(
                onPressed: () => manageAiShares(context, store),
                child: const Text('好友分享管理'),
              ),
            ],
          ),
        if (choices.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final label in choices)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: active == label,
                      showCheckmark: false,
                      onSelected: (_) => setState(
                        () => category = shelf.selectedCategory = label,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (filter == 3 || filter == 0)
          if (store.error.isNotEmpty)
            Text(
              store.error,
              style: const TextStyle(color: _muted, fontSize: 12),
            ),
        Row(
          children: [
            Expanded(
              child: Text(
                '${items.length} 份配方',
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
            ),
            TextButton(onPressed: receive, child: const Text('输入配方码')),
          ],
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              query.isNotEmpty
                  ? '没有匹配的配方。'
                  : filter == 1
                  ? '点星标把配方加入常用。'
                  : filter == 2
                  ? '点右上角 ＋ 新建配方，或从社区另存。'
                  : '暂无可用配方。',
            ),
          )
        else
          LayoutBuilder(
            builder: (context, c) {
              final scale = MediaQuery.textScalerOf(context)
                  .scale(1)
                  .clamp(1.0, 2.0);
              final count = (c.maxWidth / (80 * scale)).floor().clamp(2, 6);
              final w = (c.maxWidth - (count - 1) * 10) / count;
              return Wrap(
                spacing: 10,
                runSpacing: 14,
                children: [
                  for (final item in items)
                    SizedBox(
                      width: w,
                      height: w * .75 + 12.6 * scale + 10,
                      child: AiTemplateTile(
                        item: item,
                        shelf: shelf,
                        grid: true,
                        onTap: () => showItem(item),
                      ),
                    ),
                ],
              );
            },
          ),
        const SizedBox(height: 14),
        const Text(
          '缩略图仅作风格示意。点选后可修改要求，不会自动发送照片。',
          style: TextStyle(fontSize: 12, color: _muted),
        ),
      ],
    );
  }

  Widget form() {
    final mine = !widget.create && current.custom;
    final pinned = shelf.pinned(current);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${shelf.mode.label} · ${widget.create
                  ? '新建'
                  : mine
                  ? '我的配方'
                  : current.community
                  ? '社区配方'
                  : '官方配方'}',
              style: const TextStyle(color: _muted, fontSize: 13),
            ),
            if (!widget.create)
              TextButton.icon(
                onPressed: () async {
                  if (widget.isCurrent()) {
                    try {
                      await store.toggle(current);
                    } catch (e) {
                      if (mounted) setState(() => error = e.toString());
                    }
                  }
                },
                icon: HueIcon(
                  pinned ? HueIconKind.starFilled : HueIconKind.star,
                  color: _yellow,
                  size: 18,
                ),
                label: Text(pinned ? '已加常用' : '加入常用'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: text,
          minLines: 3,
          maxLines: 5,
          maxLength: 500,
          decoration: const InputDecoration(
            labelText: '修图要求',
            hintText: '写下想保留和调整的内容',
          ),
        ),
        if (!widget.create)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: () => text.text = current.prompt,
                child: const Text('恢复配方要求'),
              ),
              if (mine)
                TextButton(
                  onPressed: () {
                    if (!confirm) {
                      setState(() => confirm = true);
                      return;
                    }
                    perform(() => shelf.remove(current));
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xffffb4a7),
                  ),
                  child: Text(confirm ? '确认删除' : '删除配方'),
                )
              else if (!naming)
                TextButton(
                  onPressed: () => setState(() {
                    naming = true;
                    name.text = '${current.name}·我的';
                  }),
                  child: const Text('存为我的配方'),
                ),
            ],
          ),
        if (naming)
          TextField(
            key: const Key('ai-recipe-name'),
            controller: name,
            maxLength: 24,
            decoration: const InputDecoration(
              labelText: '配方名',
              hintText: '例如 雨夜暖调',
            ),
          ),
        if (naming) ...[
          DropdownButtonFormField<String>(
            initialValue: pickedCategory,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '主分类'),
            items: [
              for (final label in {'', ...store.categories, pickedCategory})
                DropdownMenuItem(
                  value: label,
                  child: Text(label.isEmpty ? '未分类' : label),
                ),
            ],
            onChanged: (v) => setState(() => pickedCategory = v ?? ''),
          ),
          TextField(
            controller: tags,
            maxLength: 74,
            decoration: const InputDecoration(
              labelText: '标签（可选）',
              hintText: '空格分隔，最多三个',
            ),
          ),
        ],
        if (!widget.create)
          Wrap(
            children: [
              TextButton(
                onPressed: () => send(false),
                child: const Text('分享给朋友'),
              ),
              if (mine)
                TextButton(
                  onPressed: () => send(true),
                  child: const Text('发布到社区'),
                ),
              if (shelf.hasUpdate)
                TextButton(
                  onPressed: () => Navigator.pop(context, 'latest'),
                  child: const Text('查看配方库'),
                ),
            ],
          ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        const SizedBox(height: 6),
        if (naming && !widget.create)
          TextButton(
            onPressed: () => perform(() => shelf.useOnce(text.text)),
            child: const Text('仅用于本次'),
          ),
        FilledButton(
          onPressed: () => perform(() {
            if (naming) {
              shelf.save(
                name: name.text,
                prompt: text.text,
                updating: mine ? current : null,
                source: widget.create ? null : current,
                category: pickedCategory,
                tags: tags.text
                    .trim()
                    .split(RegExp(r'[\s,，]+'))
                    .where((s) => s.isNotEmpty)
                    .toSet()
                    .toList(),
              );
            } else {
              shelf.useOnce(text.text);
            }
          }),
          child: Text(
            mine
                ? '更新配方'
                : naming
                ? '保存并选用'
                : '使用本次要求',
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.gallery
        ? '${shelf.mode == AiEditMode.color ? '调色' : '生成新图'}配方'
        : widget.create
        ? '新建配方'
        : current.name;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: widget.gallery
                        ? FittedBox(
                            alignment: Alignment.centerLeft,
                            fit: BoxFit.scaleDown,
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          )
                        : Text(
                            title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                  ),
                  if (widget.gallery)
                    Flexible(
                      child: TextButton(
                        onPressed: () => Navigator.pop(context, 'portrait-ai'),
                        child: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              HueIcon(
                                HueIconKind.person,
                                size: 17,
                                color: _yellow,
                              ),
                              SizedBox(width: 5),
                              Text(
                                '人像 AI 精修',
                                style: TextStyle(color: _yellow),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: '收起',
                    onPressed: () => Navigator.pop(context),
                    icon: const HueIcon(HueIconKind.close),
                  ),
                ],
              ),
              widget.gallery ? gallery() : form(),
            ],
          ),
        ),
      ),
    );
  }
}
