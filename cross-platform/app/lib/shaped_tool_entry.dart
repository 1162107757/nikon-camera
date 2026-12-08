import 'package:flutter/material.dart';

/// The full icon-and-caption slot remains tappable. Its visible circle owns
/// feedback, so a press or keyboard focus never paints a rectangle over it.
class ShapedToolEntry extends StatefulWidget {
  const ShapedToolEntry({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    required this.selected,
    required this.background,
    required this.foreground,
    this.labelHeight,
  });
  final String label;
  final Widget icon;
  final VoidCallback? onTap;
  final bool selected;
  final Color background, foreground;
  final double? labelHeight;
  @override
  State<ShapedToolEntry> createState() => _ShapedToolEntryState();
}

class _ShapedToolEntryState extends State<ShapedToolEntry> {
  bool pressed = false, focused = false;
  @override
  void didUpdateWidget(ShapedToolEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = focused = false;
  }

  @override
  Widget build(BuildContext context) {
    final label = Text(
      widget.label,
      style: TextStyle(fontSize: 11, height: 1.17, color: widget.foreground),
    );
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      selected: widget.selected,
      enabled: widget.onTap != null,
      label: widget.label,
      onTap: widget.onTap,
      child: InkWell(
        onTap: widget.onTap,
        excludeFromSemantics: true,
        splashFactory: NoSplash.splashFactory,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        onHighlightChanged: (value) {
          if (pressed != value) setState(() => pressed = value);
        },
        onFocusChange: (value) {
          if (focused != value) setState(() => focused = value);
        },
        child: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Column(
            children: [
              Container(
                width: 39,
                height: 39,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: pressed
                      ? Color.alphaBlend(
                          const Color(0x24ffffff),
                          widget.background,
                        )
                      : widget.background,
                  border: focused ? Border.all(color: widget.foreground) : null,
                ),
                alignment: Alignment.center,
                child: widget.icon,
              ),
              const SizedBox(height: 4),
              if (widget.labelHeight case final height?)
                SizedBox(
                  height: height,
                  child: Center(
                    child: Transform.translate(
                      offset: const Offset(0, -1),
                      child: label,
                    ),
                  ),
                )
              else
                label,
            ],
          ),
        ),
      ),
    );
  }
}
