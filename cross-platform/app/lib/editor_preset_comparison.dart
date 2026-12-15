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
  Size? size;
  bool loading = false, failed = false;
}

class _PresetComparisonPageState extends State<_PresetComparisonPage> {
  static const maxCandidates = 6;
  final slots = [_ComparisonPreview()];
  final viewport = _ComparisonViewport();
  late _ComparisonLayout layout;
  double shownZoom = 1;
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
    layout =
        editor.widget.state.uiPreferences['editorComparisonLayout'] == 'deck'
        ? _ComparisonLayout.deck
        : _ComparisonLayout.grid;
    viewport.addListener(updateZoomLabel);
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
    if (slots.length >= maxCandidates) return;
    final category = editor._currentFilterCategory;
    final candidates = <Preset>[
      ?editor.selectedFilter,
      ...editor._sourceFilters.where(
        (preset) =>
            category.isEmpty ||
            editor._popularFilters ||
            editor._filterCategoryLabel(preset) == category,
      ),
      ...editor._sourceFilters,
      ...editor.allFilters,
    ];
    final used = slots.map(idOf).nonNulls.toSet();
    for (final preset in candidates) {
      if (used.length >= maxCandidates) break;
      if (!used.add(editor.filters.identity(preset))) continue;
      final slot = slots.first.preset == null
          ? slots.first
          : _ComparisonPreview();
      if (!identical(slot, slots.first)) slots.add(slot);
      renderSlot(slot, preset);
    }
  }

  void updateZoomLabel() {
    final next = (viewport.scale * 10).round() / 10;
    if (next != shownZoom) setState(() => shownZoom = next);
  }

  Future<void> changeLayout(_ComparisonLayout value) async {
    if (layout == value) return;
    setState(() => layout = value);
    try {
      await editor.widget.state.saveUiPreferences({
        'editorComparisonLayout': value.name,
      });
    } catch (_) {
      // The chosen layout still works for this visit if storage is unavailable.
    }
  }

  void selectSlot(int index) {
    if (current && !picking && selected != index) {
      setState(() => selected = index);
    }
  }

  void retire(_ComparisonPreview slot) {
    final path = slot.path;
    final job = slot.job;
    slot.path = slot.job = null;
    slot.size = null;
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
        if (preset == null) {
          final before = await editor.renderOriginalFrame(
            recipe,
            job: job,
            maxEdge: 960,
          );
          if (!active()) {
            await editor.discardPreview(before.path, waitForDecode: false);
            return;
          }
          setState(() {
            slot.path = before.path;
            slot.size = before.size;
          });
          return;
        }
        final previewRecipe = (recipe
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
        final width = result['width'], height = result['height'];
        setState(() {
          slot.path = path;
          slot.size = width is num && height is num && width > 0 && height > 0
              ? Size(width.toDouble(), height.toDouble())
              : null;
        });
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
            forComparison: true,
          );
        },
      );
      await pickerRoute?.completed;
      if (current && preset != null) {
        final id = editor.filters.identity(preset);
        final existing = slots.indexWhere((candidate) => idOf(candidate) == id);
        if (existing >= 0 && existing != index) {
          // Move the whole slot so pending jobs, failures and ready previews
          // stay attached to the preset they actually describe.
          setState(() {
            slots[index] = slots[existing];
            slots[existing] = slot;
          });
        }
        final target = slots[index];
        if (existing < 0 || target.failed) renderSlot(target, preset);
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
    viewport.dispose();
    for (final slot in [...slots, original]) {
      retire(slot);
    }
    super.dispose();
  }

  Widget tile(int index, bool compact) {
    final slot = slots[index];
    final preset = slot.preset;
    final active = selected == index;
    final frame = showingOriginal ? original : slot;
    final path = frame.path;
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
                selectSlot(index);
                if (slot.failed) renderSlot(slot, preset);
              },
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: radius,
                    child: ColoredBox(
                      color: const Color(0xff171d1a),
                      child: path != null
                          ? _ComparisonZoomFrame(
                              viewport: viewport,
                              imageSize: frame.size,
                              child: Image.file(
                                key: ValueKey('comparison-frame-$index-$path'),
                                File(path),
                                fit: BoxFit.contain,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) => const Center(
                                  child: Icon(Icons.broken_image_outlined),
                                ),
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
                          border: Border.all(color: _editorYellow, width: 1.5),
                        ),
                      ),
                    ),
                    const Positioned(
                      top: 8,
                      right: 8,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: _editorYellow,
                            shape: BoxShape.circle,
                          ),
                          child: SizedBox.square(
                            dimension: 24,
                            child: Center(
                              child: HueIcon(
                                HueIconKind.check,
                                color: Color(0xff191e17),
                                size: 15,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: compact ? 4 : 7),
            if (preset != null)
              PresetDisplayName(
                state: editor.widget.state,
                preset: preset,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _editorWhite,
                  fontSize: compact ? 13 : 14,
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
                          child: _ComparisonBrowser(
                            key: const ValueKey('preset-comparison-browser'),
                            count: slots.length,
                            selected: selected,
                            onSelected: selectSlot,
                            layout: layout,
                            onLayout: changeLayout,
                            zoom: shownZoom,
                            onZoom: viewport.toggle,
                            tileBuilder: tile,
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
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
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
