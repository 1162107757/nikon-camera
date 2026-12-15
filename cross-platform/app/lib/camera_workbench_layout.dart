import 'dart:math' as math;

import 'package:flutter/material.dart';

const workbenchMonitor = Color(0xff191b17);
const workbenchMonitorBar = Color(0xff22241f);
const workbenchMonitorText = Color(0xfff5efe6);
const workbenchMonitorMuted = Color(0xffc7c1b5);

class WorkbenchColors extends ThemeExtension<WorkbenchColors> {
  const WorkbenchColors(Brightness brightness)
    : dark = brightness == Brightness.dark;

  final bool dark;

  Color get ink => dark ? const Color(0xfff5efe6) : const Color(0xff292721);
  Color get muted => dark ? const Color(0xffc0b9ab) : const Color(0xff635b50);
  Color get surface => dark ? const Color(0xff292822) : const Color(0xfffcfaf5);
  Color get film => dark ? const Color(0xff22231e) : const Color(0xfff1ede4);
  Color get line => dark ? const Color(0xff464238) : const Color(0xffded7cb);
  Color get accent => dark ? const Color(0xfff2af7b) : const Color(0xff964d26);
  Color get selection =>
      dark ? const Color(0xff4e3828) : const Color(0xfff4dfce);
  Color get ready => dark ? const Color(0xff93c2a5) : const Color(0xff35694a);

  static WorkbenchColors? maybeOf(BuildContext context) =>
      Theme.of(context).extension<WorkbenchColors>();

  @override
  WorkbenchColors copyWith({Brightness? brightness}) =>
      brightness == null ? this : WorkbenchColors(brightness);

  @override
  WorkbenchColors lerp(covariant WorkbenchColors? other, double t) =>
      t < .5 ? this : other ?? this;

  ThemeData toolTheme(ThemeData base) {
    final scheme = base.colorScheme.copyWith(
      primary: accent,
      onPrimary: dark ? const Color(0xff2b1a11) : const Color(0xfffff9f3),
      surface: surface,
      surfaceContainer: film,
      onSurface: ink,
      onSurfaceVariant: muted,
      surfaceContainerHighest: film,
      outline: muted,
      outlineVariant: line,
      primaryContainer: selection,
      onPrimaryContainer: accent,
      secondaryContainer: selection,
      onSecondaryContainer: accent,
    );
    return base.copyWith(
      colorScheme: scheme,
      extensions: [
        ...base.extensions.values.where(
          (extension) => extension is! WorkbenchColors,
        ),
        this,
      ],
      cardColor: surface,
      canvasColor: surface,
      dividerColor: line,
      iconTheme: IconThemeData(color: ink, size: 20),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: accent),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: scheme.onPrimary,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: accent,
        inactiveTrackColor: line,
        thumbColor: accent,
        overlayColor: accent.withValues(alpha: .13),
        trackHeight: 2,
      ),
    );
  }
}

class WorkbenchToolHeader extends StatelessWidget {
  const WorkbenchToolHeader({
    super.key,
    required this.title,
    required this.actions,
    this.leading,
  });

  final String title;
  final List<Widget> actions;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: leading == null ? 12 : 2,
          end: 2,
        ),
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 4)],
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

class WorkbenchToolAction extends StatelessWidget {
  const WorkbenchToolAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    tooltip: label,
    style: IconButton.styleFrom(
      visualDensity: VisualDensity.compact,
      minimumSize: const Size(40, 44),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
    icon: Icon(icon, size: 18),
  );
}

class WorkbenchSubtoolBack extends StatelessWidget {
  const WorkbenchSubtoolBack({super.key, required this.onPressed});

  final VoidCallback? onPressed;
  static const double height = 44;

  @override
  Widget build(BuildContext context) => WorkbenchToolAction(
    key: const Key('workbench-subtool-back-control'),
    icon: Icons.chevron_left_rounded,
    label: '返回上一级',
    onPressed: onPressed,
  );
}

/// Photo, filmstrip and inspector stay mounted in the same slots on rotation.
class CameraWorkbenchLayout extends StatelessWidget {
  const CameraWorkbenchLayout({
    super.key,
    required this.colors,
    required this.header,
    required this.viewer,
    required this.filmstrip,
    required this.footer,
    this.inspector,
    this.inspectorHeight = 270,
  });

  final WorkbenchColors colors;
  final Widget header, viewer, filmstrip, footer;
  final Widget? inspector;
  final double inspectorHeight;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: colors.surface,
    child: SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          Expanded(
            child: CustomMultiChildLayout(
              delegate: _WorkbenchSlots(
                landscape:
                    MediaQuery.orientationOf(context) == Orientation.landscape,
                hasInspector: inspector != null,
                inspectorHeight: inspectorHeight,
              ),
              children: [
                LayoutId(id: _Slot.viewer, child: viewer),
                LayoutId(id: _Slot.film, child: filmstrip),
                if (inspector != null)
                  LayoutId(id: _Slot.inspector, child: inspector!),
              ],
            ),
          ),
          footer,
        ],
      ),
    ),
  );
}

enum _Slot { viewer, film, inspector }

class _WorkbenchSlots extends MultiChildLayoutDelegate {
  _WorkbenchSlots({
    required this.landscape,
    required this.hasInspector,
    required this.inspectorHeight,
  });

  final bool landscape, hasInspector;
  final double inspectorHeight;

  @override
  void performLayout(Size size) {
    final double filmWidth = landscape
        ? (size.width * .15).clamp(76.0, 118.0)
        : size.width;
    final double filmHeight = landscape
        ? size.height
        : (size.height * (hasInspector ? .21 : .27)).clamp(0.0, 118.0);
    // Keep space for four editing actions beside the panel title. On narrow
    // landscape windows the monitor also needs room for its three controls.
    final double sideWidth = landscape && hasInspector
        ? math.min(
            (size.width * .32).clamp(252.0, 290.0),
            math.max(0, size.width - filmWidth - 204),
          )
        : 0;
    final double bottomHeight = !landscape && hasInspector
        ? inspectorHeight.clamp(
            0.0,
            math.min(
              size.height * .52,
              math.max(0, size.height - filmHeight - 168),
            ),
          )
        : 0;
    final viewSize = Size(
      landscape ? size.width - filmWidth - sideWidth : size.width,
      landscape ? size.height : size.height - filmHeight - bottomHeight,
    );
    BoxConstraints slot(double width, double height) =>
        BoxConstraints.tightFor(width: width, height: height);

    layoutChild(_Slot.viewer, slot(viewSize.width, viewSize.height));
    positionChild(_Slot.viewer, Offset(landscape ? filmWidth : 0, 0));
    layoutChild(_Slot.film, slot(filmWidth, filmHeight));
    positionChild(_Slot.film, Offset(0, landscape ? 0 : viewSize.height));
    if (hasInspector) {
      layoutChild(
        _Slot.inspector,
        slot(
          landscape ? sideWidth : size.width,
          landscape ? size.height : bottomHeight,
        ),
      );
      positionChild(
        _Slot.inspector,
        landscape
            ? Offset(size.width - sideWidth, 0)
            : Offset(0, viewSize.height + filmHeight),
      );
    }
  }

  @override
  bool shouldRelayout(_WorkbenchSlots oldDelegate) =>
      landscape != oldDelegate.landscape ||
      hasInspector != oldDelegate.hasInspector ||
      inspectorHeight != oldDelegate.inspectorHeight;
}

class WorkbenchProjectHeader extends StatelessWidget {
  const WorkbenchProjectHeader({
    super.key,
    required this.colors,
    required this.projectName,
    this.onBack,
    this.reception,
  });

  final WorkbenchColors colors;
  final String projectName;
  final VoidCallback? onBack;
  final Widget? reception;

  @override
  Widget build(BuildContext context) => Material(
    color: colors.surface,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.line)),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(4, 1, 8, 1),
        child: Row(
          children: [
            if (onBack != null)
              IconButton(
                key: const Key('workbench-overlay-back'),
                tooltip: '返回项目列表',
                onPressed: onBack,
                icon: Icon(
                  Icons.arrow_back_rounded,
                  color: colors.ink,
                  size: 21,
                ),
              )
            else
              const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                onTap: onBack,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          projectName.isEmpty ? '联机工作台' : projectName,
                          key: const Key('workbench-project-title'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (onBack != null)
                        Icon(
                          Icons.expand_more_rounded,
                          color: colors.muted,
                          size: 16,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (reception != null) ...[const SizedBox(width: 6), reception!],
          ],
        ),
      ),
    ),
  );
}

class WorkbenchDock extends StatelessWidget {
  const WorkbenchDock({
    super.key,
    required this.colors,
    required this.follow,
    this.onFollow,
    this.selectedTool,
    this.onTool,
    this.onReturnToSelectedTool,
    this.onExport,
  });

  final WorkbenchColors colors;
  final bool follow;
  final int? selectedTool;
  final VoidCallback? onFollow, onExport;
  final ValueChanged<int>? onTool;
  final VoidCallback? onReturnToSelectedTool;

  @override
  Widget build(BuildContext context) => Material(
    color: colors.surface,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              flex: 3,
              child: TextButton(
                key: const Key('workbench-follow'),
                onPressed: onFollow,
                style: _style(active: follow),
                child: Text(
                  follow ? '跟随最新' : '恢复跟随',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              flex: 8,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  for (final (id, label, icon) in [
                    (0, '预设', Icons.layers_outlined),
                    (1, '调节', Icons.tune_rounded),
                    (8, '人像', Icons.face_retouching_natural),
                  ])
                    Flexible(
                      child: Semantics(
                        selected: selectedTool == id,
                        child: TextButton(
                          key: ValueKey('workbench-mode-$id'),
                          onPressed:
                              selectedTool == id &&
                                  onReturnToSelectedTool != null
                              ? onReturnToSelectedTool
                              : onTool == null
                              ? null
                              : () => onTool!(id),
                          style: _style(active: selectedTool == id),
                          child: LayoutBuilder(
                            builder: (_, bounds) => Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (bounds.maxWidth >= 52) ...[
                                  Icon(icon, size: 15),
                                  const SizedBox(width: 4),
                                ],
                                Flexible(
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Flexible(
                    child: FilledButton(
                      key: const Key('workbench-overlay-export'),
                      onPressed: onExport,
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.ink,
                        foregroundColor: colors.surface,
                        minimumSize: const Size(44, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        textStyle: const TextStyle(fontSize: 12),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        visualDensity: VisualDensity.standard,
                      ),
                      child: const Text(
                        '导出',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  ButtonStyle _style({required bool active}) => TextButton.styleFrom(
    foregroundColor: active ? colors.accent : colors.ink,
    backgroundColor: active ? colors.selection : Colors.transparent,
    minimumSize: const Size(38, 32),
    padding: const EdgeInsets.symmetric(horizontal: 5),
    textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    tapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
  );
}
