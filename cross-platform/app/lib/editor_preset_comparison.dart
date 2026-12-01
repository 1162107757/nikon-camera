part of 'editor.dart';

extension _EditorPresetComparison on _EditorPageState {
  Future<void> openPresetComparison() async {
    if (!toolsEnabled) return;
    final window = _legacyFilterWindows[this] ??= _LegacyFilterWindow();
    if (window.open) return;
    window.open = true;
    final expectedRevision = revision;
    final path = widget.photo.path;
    bool current() =>
        mounted &&
        toolsEnabled &&
        filters.valid &&
        revision == expectedRevision &&
        widget.photo.path == path;

    try {
      final route = MaterialPageRoute<Preset>(
        builder: (_) => _PresetComparisonPage(
          editor: this,
          path: path,
          sourceSha: sourceSha,
          current: current,
        ),
      );
      final preset = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(route);
      await route.completed;
      if (preset != null && current()) await selectFilter(preset);
    } finally {
      window.open = false;
    }
  }
}

class _PresetComparisonPage extends StatefulWidget {
  const _PresetComparisonPage({
    required this.editor,
    required this.path,
    required this.sourceSha,
    required this.current,
  });

  final _EditorPageState editor;
  final String path, sourceSha;
  final bool Function() current;

  @override
  State<_PresetComparisonPage> createState() => _PresetComparisonPageState();
}

class _ComparisonPreview {
  Preset? preset;
  String? path, job;
  bool loading = false, failed = false;
}

class _PresetComparisonPageState extends State<_PresetComparisonPage> {
  final slots = [_ComparisonPreview(), _ComparisonPreview()];
  final original = _ComparisonPreview();
  int selected = 0;
  bool showingOriginal = false, picking = false, closing = false;
  Future<void> renderTail = Future.value();
  ModalRoute<Preset>? route;

  _EditorPageState get editor => widget.editor;
  HueviaCore get core => editor.widget.state.core;
  bool get current =>
      mounted && !closing && route?.isActive != false && widget.current();
  String? idOf(_ComparisonPreview slot) =>
      slot.preset == null ? null : editor.filters.identity(slot.preset!);

  @override
  void initState() {
    super.initState();
    editor.panelRevision.addListener(refresh);
    fillSlots();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of<Preset>(context);
  }

  void refresh() {
    if (!current) {
      WidgetsBinding.instance.addPostFrameCallback((_) => finish());
    } else if (!picking) {
      fillSlots();
    }
  }

  void fillSlots() {
    final candidates = <Preset>[
      ?editor.selectedFilter,
      ...editor._sourceFilters.where(
        (preset) =>
            editor._currentFilterCategory.isEmpty ||
            editor._popularFilters ||
            editor._filterCategoryLabel(preset) ==
                editor._currentFilterCategory,
      ),
      ...editor._sourceFilters,
      ...editor.allFilters,
    ];
    for (final slot in slots.where((slot) => slot.preset == null)) {
      final next = candidates.where((preset) {
        final id = editor.filters.identity(preset);
        return slots.every((slot) => idOf(slot) != id);
      }).firstOrNull;
      if (next != null) renderSlot(slot, next);
    }
  }

  void retire(_ComparisonPreview slot) {
    final path = slot.path;
    final job = slot.job;
    slot.path = slot.job = null;
    if (job != null) unawaited(core.cancel(job));
    if (path != null) {
      unawaited(editor.discardPreview(path, waitForDecode: false));
    }
  }

  void renderSlot(_ComparisonPreview slot, Preset? preset) {
    retire(slot);
    final job =
        'compare-preset-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(slot)}';
    setState(() {
      slot.preset = preset;
      slot.job = job;
      slot.loading = true;
      slot.failed = false;
    });
    // Start preparing online presets immediately, but render the bounded
    // bitmap requests one at a time to limit memory use on large/RAW photos.
    unawaited(render(slot, preset, job));
  }

  Future<void> render(
    _ComparisonPreview slot,
    Preset? preset,
    String job,
  ) async {
    bool active() => current && slot.job == job;
    try {
      final id = preset == null ? '' : await editor.filters.prepare(preset);
      if (!active()) return;
      final pending = renderTail.then((_) async {
        await editor.settleLocalAdjustments();
        if (!active()) return;
        final recipe = editor.recipe.clone().data;
        final previewRecipe = preset == null
            ? (Recipe().data..addEntries(
                recipe.entries.where(
                  (field) => field.key == 'geometry' || field.key == 'border',
                ),
              ))
            : (recipe
                ..['presetId'] = id
                ..['presetName'] = preset.name
                ..remove('presetCameraName')
                ..['strength'] = 100);
        final result = await core.call('media.reviewPreview', {
          'path': widget.path,
          'owner': editor.owner,
          'recipe': previewRecipe,
          'maxEdge': 960,
          if (widget.sourceSha.isNotEmpty) ...{
            'snapshot': true,
            'expectedSourceSha': widget.sourceSha,
          },
        }, job);
        final path = result['path'];
        if (path is! String ||
            !p.isWithin(p.join(core.root, 'previews'), path)) {
          throw const AppFailure('无法读取试色预览。');
        }
        if (!active()) {
          await editor.discardPreview(path, waitForDecode: false);
          return;
        }
        setState(() => slot.path = path);
      });
      renderTail = pending.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await pending;
    } catch (_) {
      if (active()) setState(() => slot.failed = true);
    } finally {
      if (active()) {
        setState(() {
          slot.loading = false;
          slot.job = null;
        });
        if (preset != null &&
            slots.every((slot) => !slot.loading) &&
            original.path == null &&
            !original.loading &&
            !original.failed) {
          renderSlot(original, null);
        }
      }
    }
  }

  Future<void> choose(int index) async {
    if (!current || picking) return;
    final slot = slots[index];
    final other = slots[1 - index];
    setState(() {
      selected = index;
      picking = true;
      showingOriginal = false;
    });
    ModalRoute<Preset>? pickerRoute;
    try {
      final preset = await showModalBottomSheet<Preset>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (context) {
          pickerRoute = ModalRoute.of<Preset>(context);
          return _LegacyFilterPicker(
            editor: editor,
            window: _LegacyFilterWindow(),
            excludedComparisonId: idOf(other) ?? '',
          );
        },
      );
      await pickerRoute?.completed;
      if (current && preset != null) {
        final id = editor.filters.identity(preset);
        if (id != idOf(slot) || slot.failed) renderSlot(slot, preset);
      }
    } finally {
      if (current) {
        setState(() => picking = false);
        fillSlots();
      }
    }
  }

  void showOriginal(bool show) {
    if (!current || showingOriginal == show) return;
    setState(() => showingOriginal = show);
    if (show && !original.loading && original.path == null) {
      renderSlot(original, null);
    }
  }

  void applySelection() {
    final slot = slots[selected];
    if (current && !picking && !showingOriginal && slot.path != null) {
      finish(slot.preset);
    }
  }

  void finish([Preset? preset]) {
    final ownRoute = route;
    if (!mounted || closing || ownRoute == null || !ownRoute.isActive) return;
    closing = true;
    if (ownRoute.isCurrent) {
      Navigator.of(context).pop(preset);
    } else {
      Navigator.of(context).removeRoute(ownRoute);
    }
  }

  @override
  void dispose() {
    closing = true;
    editor.panelRevision.removeListener(refresh);
    for (final slot in [...slots, original]) {
      retire(slot);
    }
    super.dispose();
  }

  Widget tile(BuildContext context, int index, double height) {
    final slot = slots[index];
    final preset = slot.preset;
    final active = selected == index;
    final frame = showingOriginal ? original : slot;
    final path = frame.path;
    final colors = Theme.of(context).colorScheme;
    const radius = BorderRadius.all(Radius.circular(12));
    return Semantics(
      selected: active,
      button: true,
      child: InkWell(
        key: ValueKey('preset-comparison-tile-$index'),
        borderRadius: radius,
        onTap: preset == null
            ? () => choose(index)
            : () {
                setState(() => selected = index);
                if (slot.failed) renderSlot(slot, preset);
              },
        child: Column(
          children: [
            SizedBox(
              height: height,
              width: double.infinity,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: radius,
                    child: ColoredBox(
                      color: _editorActionSurface,
                      child: path != null
                          ? Image.file(
                              key: ValueKey('comparison-frame-$index-$path'),
                              File(path),
                              fit: BoxFit.contain,
                              excludeFromSemantics: true,
                              errorBuilder: (_, _, _) => const Center(
                                child: Icon(Icons.broken_image_outlined),
                              ),
                            )
                          : Center(
                              child: frame.loading
                                  ? const SizedBox.square(
                                      dimension: 22,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: _editorYellow,
                                      ),
                                    )
                                  : HueIcon(
                                      frame.failed
                                          ? HueIconKind.refresh
                                          : HueIconKind.plus,
                                      color: _editorMuted,
                                    ),
                            ),
                    ),
                  ),
                  if (active && preset != null) ...[
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: radius,
                          border: Border.all(color: colors.primary, width: 1.5),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 8,
                      right: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: SizedBox.square(
                          dimension: 24,
                          child: Center(
                            child: HueIcon(
                              HueIconKind.check,
                              color: colors.onPrimary,
                              size: 15,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (preset != null)
              PresetDisplayName(
                state: editor.widget.state,
                preset: preset,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: _editorWhite,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              )
            else
              const Text('选择预设', textAlign: TextAlign.center),
            if (slot.failed && !showingOriginal)
              const Text(
                '预览失败，轻点重试',
                style: TextStyle(fontSize: 12, color: _editorMuted),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final slot = slots[selected];
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return Theme(
      data: editor.workspaceTheme,
      child: PhotoWorkspaceSystemBars(
        color: Colors.transparent,
        child: Scaffold(
          key: const ValueKey('preset-comparison-page'),
          body: Stack(
            fit: StackFit.expand,
            children: [
              editor.backdrop(),
              SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      children: [
                        SizedBox(
                          height: 56 + (textScale - 1).clamp(0.0, 1.0) * 16,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Row(
                              children: [
                                EditorHeaderButton(
                                  icon: HueIconKind.back,
                                  label: '返回编辑器',
                                  onPressed: finish,
                                ),
                                const Expanded(
                                  child: Text(
                                    '同屏试色',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: _editorWhite,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 48),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: LayoutBuilder(
                              builder: (context, bounds) {
                                final height = math.min(
                                  (bounds.maxWidth - 10) / 2 * 1.44,
                                  math.max(
                                    64.0,
                                    bounds.maxHeight - 18 - textScale * 38,
                                  ),
                                );
                                return SingleChildScrollView(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: bounds.maxHeight,
                                    ),
                                    child: Center(
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: tile(context, 0, height),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: tile(context, 1, height),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        Material(
                          color: _editorFilterSurface,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(20),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                            child: LayoutBuilder(
                              builder: (context, bounds) {
                                final wide =
                                    bounds.maxWidth >=
                                    math.max(540.0, 325 * textScale);
                                final replace = OutlinedButton.icon(
                                  icon: const HueIcon(
                                    HueIconKind.presets,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    '更换预设',
                                    textAlign: TextAlign.center,
                                  ),
                                  onPressed: picking
                                      ? null
                                      : () => choose(selected),
                                );
                                final originalButton =
                                    _ComparisonOriginalButton(
                                      key: const ValueKey(
                                        'preset-comparison-original',
                                      ),
                                      label: showingOriginal
                                          ? original.failed
                                                ? '原图加载失败'
                                                : '正在看原图'
                                          : '按住看原图',
                                      active: showingOriginal,
                                      onHold: showOriginal,
                                    );
                                final apply = FilledButton(
                                  key: const ValueKey(
                                    'preset-comparison-apply',
                                  ),
                                  onPressed:
                                      slot.path == null ||
                                          showingOriginal ||
                                          picking
                                      ? null
                                      : applySelection,
                                  child: const Text(
                                    '应用到当前照片',
                                    textAlign: TextAlign.center,
                                  ),
                                );
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(child: replace),
                                        const SizedBox(width: 8),
                                        Expanded(child: originalButton),
                                        if (wide) ...[
                                          const SizedBox(width: 12),
                                          Expanded(child: apply),
                                        ],
                                      ],
                                    ),
                                    if (!wide) ...[
                                      const SizedBox(height: 8),
                                      apply,
                                    ],
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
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

class _ComparisonOriginalButton extends StatelessWidget {
  const _ComparisonOriginalButton({
    super.key,
    required this.label,
    required this.onHold,
    required this.active,
  });

  final String label;
  final ValueChanged<bool> onHold;
  final bool active;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: active,
    child: Material(
      color: active
          ? _editorYellow.withValues(alpha: .15)
          : _editorActionSurface,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTapDown: (_) => onHold(true),
        onTapUp: (_) => onHold(false),
        onTapCancel: () => onHold(false),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              HueIcon(
                HueIconKind.compare,
                size: 18,
                color: active ? _editorYellow : _editorWhite,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(color: active ? _editorYellow : _editorWhite),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
