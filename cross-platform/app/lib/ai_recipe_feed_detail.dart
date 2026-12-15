part of 'ai_recipe_feed.dart';

/// The editor reuses this route and consumes only an explicit "use" selection.
Future<AiEditTemplate?> showAiRecipeDetail(
  BuildContext context,
  AppState state,
  AiEditTemplate recipe, {
  bool inEditor = false,
}) => hueRootPage<AiEditTemplate>(
  context,
  MaterialPageRoute(
    builder: (_) => _RecipeDetail(
      state: state,
      recipe: recipe,
      store: AiRecipeStore.of(state),
      inEditor: inEditor,
    ),
  ),
);

class _RecipeDetail extends StatefulWidget {
  const _RecipeDetail({
    required this.state,
    required this.recipe,
    required this.store,
    required this.inEditor,
  });
  final AppState state;
  final AiEditTemplate recipe;
  final AiRecipeStore store;
  final bool inEditor;

  @override
  State<_RecipeDetail> createState() => _RecipeDetailState();
}

class _RecipeDetailState extends State<_RecipeDetail> {
  late final owner = widget.state.signedInOwner;
  bool busy = false;
  AiEditTemplate get recipe => widget.recipe;
  AiRecipeStore get store => widget.store;
  bool get current =>
      mounted &&
      widget.state.signedInOwner == owner &&
      widget.state.session['logoutPending'] != true &&
      widget.state.core.businessEnabled;
  bool get available =>
      current &&
      store.catalog.any(
        (r) => r.id == recipe.id && r.version == recipe.version,
      );

  Future<void> run(Future<void> Function() task) async {
    if (!available || busy || !requireActiveAccess(context, widget.state)) {
      return;
    }
    setState(() => busy = true);
    try {
      await task();
    } catch (error) {
      if (mounted) {
        report(context, error is AppFailure ? error : '操作未完成，请稍后重试。');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> flag() async {
    final state = widget.state;
    final reason = await hueDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('举报这份配方'),
        children: [
          for (final text in const [
            '样片或配方侵权',
            '泄露个人信息',
            '样片与效果不符',
            '垃圾广告或不当内容',
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, text),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Text(text),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (!mounted || reason == null || !available) return;
    final account = await signInForPresetSave(context, state);
    if (!mounted || account == null || state.signedInOwner != account) return;
    final target = account == owner ? store : AiRecipeStore.of(state);
    await target.report(recipe, reason);
    if (mounted && account == state.signedInOwner) {
      report(context, '已提交举报，感谢反馈。');
    }
  }

  Future<void> use() async {
    if (widget.inEditor) {
      Navigator.pop(context, recipe);
    } else {
      await _tryPhoto(
        context,
        widget.state,
        recipe,
        stillAvailable: () => available,
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, widget.state]),
    builder: (context, _) {
      final palette = HuePalette.of(context);
      final enabled = available;
      final active = enabled && !busy;
      final favorite = enabled && store.pinned(recipe);
      final saved = enabled && store.saved(recipe);
      return Scaffold(
        appBar: HueHeader(
          title: '配方详情',
          back: true,
          compact: MediaQuery.sizeOf(context).height < 480,
          actions: [
            IconButton(
              tooltip: '分享给朋友',
              icon: const Icon(Icons.ios_share_rounded, size: 21),
              onPressed: active
                  ? () =>
                        run(() => shareAiRecipe(context, widget.state, recipe))
                  : null,
            ),
          ],
        ),
        body: !enabled
            ? Center(
                child: Text(
                  current ? '配方已更新或下架，请返回列表重新选择。' : '登录或授权状态已改变，请返回列表。',
                ),
              )
            : SafeArea(
                top: false,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      children: [
                        _SampleComparison(recipe: recipe),
                        const SizedBox(height: 16),
                        Text(
                          recipe.name,
                          style: const TextStyle(
                            fontSize: 22,
                            height: 1.22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${_category(recipe)} · ${recipe.mode.label} · 第 ${recipe.version} 版',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.secondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (recipe.tags.isNotEmpty)
                          Text(
                            recipe.tags.map((t) => '#$t').join('  '),
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.secondary,
                            ),
                          ),
                        const Divider(),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _author(recipe),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: active
                                  ? () => run(() => store.toggle(recipe))
                                  : null,
                              icon: Icon(
                                favorite
                                    ? Icons.favorite
                                    : Icons.favorite_outline,
                                size: 18,
                              ),
                              label: Text(favorite ? '已收藏' : '收藏'),
                            ),
                          ],
                        ),
                        if (recipe.description.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(recipe.description),
                          ),
                        if (recipe.tags.isNotEmpty)
                          Text(
                            recipe.tags.map((t) => '#$t').join('  '),
                            style: TextStyle(
                              color: palette.secondary,
                              fontSize: 13,
                            ),
                          ),
                        if (recipe.originAuthor.isNotEmpty)
                          Text(
                            '原作 · ${recipe.originAuthor} · 第 ${recipe.originVersion} 版',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.secondary,
                            ),
                          ),
                        const SizedBox(height: 16),
                        const Text(
                          '修图要求',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: palette.container,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: SelectableText(
                            recipe.prompt,
                            style: const TextStyle(fontSize: 14, height: 1.55),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '保存后可在「AI 修图 → 全部配方 → 我的」修改。试用时使用你自己的模型和额度，确认修图前不会发送照片。',
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: palette.secondary,
                          ),
                        ),
                        if (recipe.community)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: active ? () => run(flag) : null,
                              child: const Text('举报这份配方'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
        bottomNavigationBar: enabled
            ? SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                        ),
                        onPressed: !active || saved
                            ? null
                            : () => run(() async {
                                await store.saveCopy(recipe);
                                if (mounted && current) {
                                  report(this.context, '已存为独立副本，可在「我的」中修改。');
                                }
                              }),
                        child: Text(
                          saved ? '已保存到我的' : '存为我的配方',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                        ),
                        onPressed: active ? () => run(use) : null,
                        child: Text(
                          widget.inEditor ? '用当前照片试用' : '用我的照片试用',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            : null,
      );
    },
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: const Color(0xa8191a1b),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 10,
        height: 1.2,
        fontWeight: FontWeight.w600,
        color: Colors.white,
      ),
    ),
  );
}

// Project showcase assets and their credits are listed in
// app/src/main/assets/preset-showcase/manifest.json. Never show a private photo
// as an illustration or substitute a stock photo for an unavailable upload.
String aiRecipeSampleAsset(AiEditTemplate recipe) {
  final example = switch (recipe.id) {
    'portrait' || 'bokeh' => 'portrait-smile',
    'street' || 'neon' || 'leak' => 'neon-street',
    'gold' || 'rain' || 'mono' => 'rainy-tokyo',
    'nature' || 'snow' => 'alpine-lake',
    'warm' || 'fog' => 'sunlit-forest',
    'muted' || 'blue' || 'sunset' => 'coastal-water',
    'soft' => 'pink-tulips',
    _ => switch (recipe.category) {
      '人像' => 'portrait-smile',
      '街拍' => 'neon-street',
      '夜景' => 'rainy-tokyo',
      '风景' => 'coastal-water',
      '创意' => 'alpine-lake',
      '胶片' => 'sunlit-forest',
      _ => 'breakfast',
    },
  };
  return 'assets/ai-recipes/$example.jpg';
}

class _SampleImage extends StatelessWidget {
  const _SampleImage({
    required this.recipe,
    this.before = false,
    this.detail = false,
  });
  final AiEditTemplate recipe;
  final bool before, detail;

  @override
  Widget build(BuildContext context) {
    final url = before ? recipe.beforeUrl : recipe.afterUrl;
    final edge = detail ? 1080 : 480;
    Widget failure(BuildContext context, Object error, StackTrace? stack) =>
        Center(
          child: Icon(
            Icons.broken_image_outlined,
            color: HuePalette.of(context).secondary,
          ),
        );
    final image = url.isNotEmpty
        ? Image.network(
            url,
            fit: BoxFit.cover,
            cacheWidth: edge,
            errorBuilder: failure,
          )
        : recipe.community
        ? const Center(child: Icon(Icons.broken_image_outlined))
        : Image.asset(
            aiRecipeSampleAsset(recipe),
            fit: BoxFit.cover,
            errorBuilder: failure,
          );
    return ColoredBox(
      color: HuePalette.of(context).container,
      child: !before && url.isEmpty && !recipe.community
          ? ColorFiltered(
              colorFilter: aiTemplateTint(recipe.mode, recipe),
              child: image,
            )
          : image,
    );
  }
}

class _SampleComparison extends StatefulWidget {
  const _SampleComparison({required this.recipe});
  final AiEditTemplate recipe;
  @override
  State<_SampleComparison> createState() => _SampleComparisonState();
}

class _SampleComparisonState extends State<_SampleComparison> {
  double split = .45;
  void move(double value) => setState(() => split = value.clamp(.02, .98));
  @override
  Widget build(BuildContext context) {
    final r = widget.recipe;
    final illustration =
        !r.community && r.beforeUrl.isEmpty && r.afterUrl.isEmpty;
    final paired =
        illustration || (r.beforeUrl.isNotEmpty && r.afterUrl.isNotEmpty);
    return ClipRRect(
      borderRadius: BorderRadius.circular(17),
      child: AspectRatio(
        aspectRatio: 1.28,
        child: LayoutBuilder(
          builder: (context, size) {
            final width = size.maxWidth;
            final after = _SampleImage(recipe: r, detail: true);
            if (!paired) return after;
            String percent(double value) =>
                '原图 ${(value.clamp(.02, .98) * 100).round()}%';
            return Semantics(
              excludeSemantics: true,
              label: '对比原图和效果',
              value: percent(split),
              increasedValue: percent(split + .1),
              decreasedValue: percent(split - .1),
              onIncrease: () => move(split + .1),
              onDecrease: () => move(split - .1),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (event) => move(event.localPosition.dx / width),
                onHorizontalDragUpdate: (event) =>
                    move(event.localPosition.dx / width),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    after,
                    ClipRect(
                      clipper: _RevealClip(split),
                      child: _SampleImage(
                        recipe: r,
                        before: true,
                        detail: true,
                      ),
                    ),
                    Positioned(
                      left: width * split - 1,
                      top: 0,
                      bottom: 0,
                      child: const ColoredBox(
                        color: Colors.white,
                        child: SizedBox(width: 2),
                      ),
                    ),
                    Positioned(
                      left: width * split - 16,
                      top: size.maxHeight / 2 - 16,
                      child: const CircleAvatar(
                        radius: 16,
                        backgroundColor: Colors.white,
                        child: RotatedBox(
                          quarterTurns: 1,
                          child: Icon(
                            Icons.unfold_more_rounded,
                            size: 20,
                            color: Colors.black,
                          ),
                        ),
                      ),
                    ),
                    const Positioned(left: 10, bottom: 10, child: _Badge('原图')),
                    Positioned(
                      right: 10,
                      bottom: 10,
                      child: _Badge(illustration ? '风格示意' : '效果图'),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _RevealClip extends CustomClipper<Rect> {
  const _RevealClip(this.split);
  final double split;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * split, size.height);
  @override
  bool shouldReclip(_RevealClip oldClipper) => oldClipper.split != split;
}
