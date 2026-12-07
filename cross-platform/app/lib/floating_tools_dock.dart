import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'legacy_glass_sheet.dart';
import 'theme.dart';

class FloatingTool {
  const FloatingTool(
    this.icon,
    this.label,
    this.onPressed, {
    this.key,
    this.detail,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Key? key;
  final String? detail;
  final bool destructive;
}

/// A floating panel that opens and closes around its bottom-right anchor.
class FloatingToolsDock extends StatefulWidget {
  const FloatingToolsDock({
    super.key,
    required this.dockKey,
    required this.panelKey,
    required this.title,
    required this.tools,
    this.badgeCount = 0,
    this.collapsedAccessory,
  });

  static const double entrySize = 52;

  final Key dockKey, panelKey;
  final String title;
  final List<FloatingTool> tools;
  final int badgeCount;
  final Widget? collapsedAccessory;

  @override
  State<FloatingToolsDock> createState() => _FloatingToolsDockState();
}

class _FloatingToolsDockState extends State<FloatingToolsDock> {
  bool expanded = false;

  void changeExpanded(bool value) {
    if (mounted && value != expanded) setState(() => expanded = value);
  }

  Widget entry(BuildContext context) {
    final palette = HuePalette.of(context);
    final remaining = widget.badgeCount;
    final button = SizedBox(
      key: widget.dockKey,
      width: FloatingToolsDock.entrySize,
      height: FloatingToolsDock.entrySize,
      child: Semantics(
        button: true,
        label: widget.title + (remaining > 0 ? '，$remaining 项下载待完成' : ''),
        expanded: false,
        child: Tooltip(
          message: widget.title,
          excludeFromSemantics: true,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: LegacyGlassSheet(
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => changeExpanded(true),
                    child: const Center(
                      child: ExcludeSemantics(
                        child: Icon(Icons.tune_rounded, size: 22),
                      ),
                    ),
                  ),
                ),
              ),
              if (remaining > 0)
                Positioned(
                  right: -2,
                  top: -3,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: Container(
                        constraints: const BoxConstraints(
                          minWidth: 20,
                          minHeight: 20,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: palette.primaryContainer,
                          shape: BoxShape.circle,
                          border: Border.all(color: palette.surface, width: 2),
                        ),
                        child: Text(
                          remaining > 99 ? '99+' : '$remaining',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 9,
                            color: palette.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final accessory = widget.collapsedAccessory;
    if (accessory == null) return button;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [accessory, const SizedBox(height: 12), button],
    );
  }

  Widget panel(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return ConstrainedBox(
      key: widget.dockKey,
      constraints: BoxConstraints(
        maxWidth: math.min(252, size.width - 32),
        maxHeight: math.max(64, size.height * .65),
      ),
      child: LegacyGlassSheet(
        child: SingleChildScrollView(
          key: widget.panelKey,
          padding: const EdgeInsets.fromLTRB(7, 6, 7, 9),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 11, right: 1),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '收起${widget.title}',
                      onPressed: () => changeExpanded(false),
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
                  ],
                ),
              ),
              for (final tool in widget.tools) toolRow(context, tool),
            ],
          ),
        ),
      ),
    );
  }

  Widget toolRow(BuildContext context, FloatingTool tool) {
    final palette = HuePalette.of(context);
    final action = tool.onPressed;
    final color = action == null
        ? Theme.of(context).disabledColor
        : tool.destructive
        ? Theme.of(context).colorScheme.error
        : palette.ink;
    final detail = tool.detail;
    return InkWell(
      key: tool.key,
      onTap: action == null
          ? null
          : () {
              changeExpanded(false);
              action();
            },
      borderRadius: BorderRadius.circular(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
          child: Row(
            children: [
              Icon(tool.icon, size: 22, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tool.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: color,
                      ),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 5),
                      Text(
                        detail,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: palette.secondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: tool.destructive ? color : palette.secondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return TapRegion(
      enabled: expanded,
      onTapOutside: (_) => changeExpanded(false),
      child: AnimatedSwitcher(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 220),
        reverseDuration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 150),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            alignment: Alignment.bottomRight,
            scale: Tween<double>(begin: .92, end: 1).animate(animation),
            child: child,
          ),
        ),
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.bottomRight,
          children: [
            for (final child in previous)
              ExcludeFocus(
                child: ExcludeSemantics(child: IgnorePointer(child: child)),
              ),
            ?current,
          ],
        ),
        child: KeyedSubtree(
          key: ValueKey(expanded),
          child: expanded ? panel(context) : entry(context),
        ),
      ),
    );
  }
}
