part of 'editor.dart';

enum _ComparisonLayout { grid, deck }

class _ComparisonBrowser extends StatelessWidget {
  const _ComparisonBrowser({
    super.key,
    required this.count,
    required this.selected,
    required this.onSelected,
    required this.layout,
    required this.onLayout,
    required this.zoom,
    required this.onZoom,
    required this.tileBuilder,
  });

  final int count, selected;
  final ValueChanged<int> onSelected;
  final _ComparisonLayout layout;
  final ValueChanged<_ComparisonLayout> onLayout;
  final double zoom;
  final VoidCallback onZoom;
  final Widget Function(int index, bool compact) tileBuilder;

  @override
  Widget build(BuildContext context) {
    final zoomText = zoom.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    final screen = MediaQuery.sizeOf(context);
    final shortLandscape = screen.width > screen.height && screen.height <= 550;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 3),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Material(
                    color: Colors.transparent,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          top: 5,
                          bottom: 5,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: .07),
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final mode in _ComparisonLayout.values)
                                Flexible(child: _layoutButton(mode)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: '同步缩放所有预览',
                child: TextButton.icon(
                  key: const ValueKey('preset-comparison-zoom'),
                  style: TextButton.styleFrom(
                    backgroundColor: _editorActionSurface,
                    foregroundColor: zoom > 1 ? _editorYellow : _editorMuted,
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: const StadiumBorder(),
                    visualDensity: VisualDensity.standard,
                    textStyle: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(fontSize: 12),
                  ),
                  onPressed: onZoom,
                  icon: const HueIcon(HueIconKind.search, size: 14),
                  label: Text('同步 $zoomText×'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: layout == _ComparisonLayout.grid
              ? _ComparisonGrid(browser: this)
              : _ComparisonDeck(
                  key: ValueKey(shortLandscape),
                  browser: this,
                  viewportFraction: shortLandscape ? .52 : .76,
                ),
        ),
      ],
    );
  }

  Widget _layoutButton(_ComparisonLayout mode) {
    final active = mode == layout;
    final grid = mode == _ComparisonLayout.grid;
    final color = active ? const Color(0xff2a1c12) : _editorMuted;
    return Semantics(
      selected: active,
      button: true,
      child: InkWell(
        key: ValueKey('preset-comparison-layout-${mode.name}'),
        onTap: () => onLayout(mode),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 66),
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: active ? _editorYellow : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  HueIcon(
                    grid ? HueIconKind.grid : HueIconKind.stack,
                    size: 14,
                    color: color,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      grid ? '双列' : '卡片',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 12,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ComparisonGrid extends StatefulWidget {
  const _ComparisonGrid({required this.browser});
  final _ComparisonBrowser browser;

  @override
  State<_ComparisonGrid> createState() => _ComparisonGridState();
}

class _ComparisonGridState extends State<_ComparisonGrid> {
  static const gap = 12.0, inset = 6.0;
  final scroll = ScrollController(keepScrollOffset: false);
  double extent = 0;
  bool revealScheduled = false;

  // The selected item may belong to a row the previous layout never built.
  // Compute its offset using the grid's own geometry, including partial rows.
  void revealSelected() {
    if (revealScheduled) return;
    revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      revealScheduled = false;
      if (!mounted || !scroll.hasClients) return;
      final position = scroll.position;
      if (!position.hasContentDimensions) return;
      final top = inset + (widget.browser.selected ~/ 2) * (extent + gap);
      final bottom = top + extent;
      final visibleEnd = position.pixels + position.viewportDimension;
      final offset = top < position.pixels
          ? top - inset
          : bottom > visibleEnd
          ? bottom - position.viewportDimension + inset
          : position.pixels;
      final target = offset.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() > 0.5) scroll.jumpTo(target);
    });
  }

  @override
  void didUpdateWidget(_ComparisonGrid old) {
    super.didUpdateWidget(old);
    if (widget.browser.selected != old.browser.selected) revealSelected();
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final browser = widget.browser;
      final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
      final tileHeight = math.max(
        78.0 + 40 * scale,
        (bounds.maxHeight - inset * 2 - gap) / 2,
      );
      if (tileHeight != extent) {
        extent = tileHeight;
        revealSelected();
      }
      return GridView.builder(
        key: const ValueKey('preset-comparison-grid'),
        controller: scroll,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: inset),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: gap,
          crossAxisSpacing: 10,
          mainAxisExtent: extent,
        ),
        itemCount: browser.count,
        itemBuilder: (context, index) => browser.tileBuilder(index, true),
      );
    },
  );
}

class _ComparisonDeck extends StatefulWidget {
  const _ComparisonDeck({
    super.key,
    required this.browser,
    required this.viewportFraction,
  });
  final double viewportFraction;
  final _ComparisonBrowser browser;
  @override
  State<_ComparisonDeck> createState() => _ComparisonDeckState();
}

class _ComparisonDeckState extends State<_ComparisonDeck> {
  late final controller = PageController(
    initialPage: widget.browser.selected,
    viewportFraction: widget.viewportFraction,
    keepPage: false,
  );
  late int centered;
  int? requestedPage;

  @override
  void initState() {
    super.initState();
    centered = widget.browser.selected;
  }

  @override
  void didUpdateWidget(_ComparisonDeck old) {
    super.didUpdateWidget(old);
    final next = widget.browser.selected;
    // A drag already centers its own page. Only move the viewport for external
    // choices, e.g. a tap on an exposed neighbor or the navigation arrows.
    if (old.browser.selected != next &&
        (centered != next || requestedPage != null)) {
      requestedPage = next;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !controller.hasClients || requestedPage != next) {
          return;
        }
        unawaited(moveToPage(next));
      });
    }
  }

  Future<void> moveToPage(int next) async {
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpToPage(next);
    } else {
      await controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    // A touch may interrupt before PageView crosses the midpoint and emits
    // onPageChanged. Reconcile the selected preset to the visible page.
    if (mounted && controller.hasClients && requestedPage == next) {
      requestedPage = null;
      followPage((controller.page ?? centered.toDouble()).round());
    }
  }

  void followPage(int index) {
    centered = index;
    if (requestedPage == index) requestedPage = null;
    if (requestedPage == null && widget.browser.selected != index) {
      widget.browser.onSelected(index);
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final browser = widget.browser;
      final showPager = bounds.maxHeight >= 110;
      final narrowHeight = bounds.maxHeight < 240;
      final pagerHeight = narrowHeight ? 32.0 : 40.0;
      final height = math.min(
        454.0,
        math.max(0.0, bounds.maxHeight - (showPager ? pagerHeight : 0) - 8),
      );
      return Column(
        children: [
          Expanded(
            child: NotificationListener<ScrollStartNotification>(
              onNotification: (event) {
                if (event.dragDetails != null && requestedPage != null) {
                  requestedPage = null;
                  followPage((controller.page ?? centered.toDouble()).round());
                }
                return false;
              },
              child: PageView.builder(
                key: const ValueKey('preset-comparison-deck'),
                controller: controller,
                itemCount: browser.count,
                onPageChanged: followPage,
                itemBuilder: (context, index) {
                  final active = browser.selected == index;
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: SizedBox(
                        height: height,
                        width: double.infinity,
                        child: AnimatedScale(
                          duration: const Duration(milliseconds: 160),
                          scale: active ? 1 : .93,
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 160),
                            opacity: active ? 1 : .66,
                            child: browser.tileBuilder(index, false),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (showPager)
            SizedBox(
              height: pagerHeight,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _step(-1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Text(
                      '${browser.selected + 1} / ${browser.count}',
                      style: const TextStyle(color: _editorMuted, fontSize: 12),
                    ),
                  ),
                  _step(1),
                ],
              ),
            ),
        ],
      );
    },
  );

  Widget _step(int direction) {
    final browser = widget.browser;
    final index = browser.selected + direction;
    final available = index >= 0 && index < browser.count;
    return Tooltip(
      message: direction < 0 ? '上一个预设' : '下一个预设',
      child: Semantics(
        button: true,
        enabled: available,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey(
              'preset-comparison-${direction < 0 ? 'prev' : 'next'}',
            ),
            onTap: available ? () => browser.onSelected(index) : null,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Ink(
                  width: 30,
                  height: 30,
                  decoration: const ShapeDecoration(
                    color: _editorActionSurface,
                    shape: CircleBorder(),
                  ),
                  child: Center(
                    child: RotatedBox(
                      quarterTurns: direction < 0 ? 2 : 0,
                      child: HueIcon(
                        HueIconKind.chevron,
                        size: 15,
                        color: available
                            ? _editorWhite
                            : _editorMuted.withValues(alpha: .35),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
