part of 'editor.dart';

class _AdjustmentSlider extends StatefulWidget {
  const _AdjustmentSlider({
    super.key,
    required this.slider,
    required this.onReset,
  });

  final Slider slider;
  final VoidCallback onReset;

  @override
  State<_AdjustmentSlider> createState() => _AdjustmentSliderState();
}

class _AdjustmentSliderState extends State<_AdjustmentSlider> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final slider = widget.slider;
    if (slider.onChanged == null) return slider;

    return Semantics(
      customSemanticsActions: {
        const CustomSemanticsAction(label: '恢复默认值'): widget.onReset,
      },
      child: Stack(
        children: [
          slider,
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Both adjustment docks use an unpadded rectangular track.
                final rtl = Directionality.of(context) == TextDirection.rtl;
                double valueAt(Offset position) {
                  if (constraints.maxWidth == 0) return slider.value;
                  final fraction = (position.dx / constraints.maxWidth).clamp(
                    0.0,
                    1.0,
                  );
                  return slider.min +
                      (rtl ? 1 - fraction : fraction) *
                          (slider.max - slider.min);
                }

                void endDrag() {
                  final value = _dragValue;
                  if (value == null) return;
                  _dragValue = null;
                  slider.onChangeEnd?.call(value);
                }

                // Handle pointer input above Slider so its tap-down cannot
                // change the recipe before the double tap is resolved.
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  dragStartBehavior: DragStartBehavior.down,
                  onTapUp: (details) {
                    if (_dragValue != null) return;
                    final value = valueAt(details.localPosition);
                    if (value.round() == slider.value.round()) return;
                    slider.onChangeStart?.call(slider.value);
                    slider.onChanged!(value);
                    slider.onChangeEnd?.call(value);
                  },
                  onDoubleTap: () {
                    if (_dragValue == null) widget.onReset();
                  },
                  onHorizontalDragStart: (details) {
                    slider.onChangeStart?.call(slider.value);
                    final value = valueAt(details.localPosition);
                    _dragValue = value;
                    slider.onChanged!(value);
                  },
                  onHorizontalDragUpdate: (details) {
                    final previous = _dragValue;
                    if (previous == null) return;
                    final value = valueAt(details.localPosition);
                    if (previous.round() == value.round()) return;
                    _dragValue = value;
                    slider.onChanged!(value);
                  },
                  onHorizontalDragEnd: (_) => endDrag(),
                  onHorizontalDragCancel: endDrag,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
