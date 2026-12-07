import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Recognizes a single-finger horizontal swipe without taking pinch or pan
/// gestures away from the image viewer. The first and last images never wrap.
class PhotoSwipeSurface extends StatefulWidget {
  const PhotoSwipeSurface({
    super.key,
    required this.child,
    this.onPrevious,
    this.onNext,
    this.canSwipe,
  });

  final Widget child;
  final VoidCallback? onPrevious, onNext;
  final bool Function()? canSwipe;

  @override
  State<PhotoSwipeSurface> createState() => _PhotoSwipeSurfaceState();
}

class _PhotoSwipeSurfaceState extends State<PhotoSwipeSurface> {
  final _pointers = <int>{};
  Offset? _start;
  Duration _started = Duration.zero;

  bool get enabled => widget.canSwipe?.call() ?? true;

  void down(PointerDownEvent event) {
    _pointers.add(event.pointer);
    _start = _pointers.length == 1 && enabled && event.buttons == kPrimaryButton
        ? event.position
        : null;
    _started = event.timeStamp;
  }

  void up(PointerUpEvent event) {
    final start = _start;
    _start = null;
    if (!_pointers.remove(event.pointer) ||
        _pointers.isNotEmpty ||
        start == null ||
        !enabled) {
      return;
    }
    final delta = event.position - start;
    final dx = delta.dx.abs();
    final ms = (event.timeStamp - _started).inMilliseconds;
    if (dx < 34 ||
        dx < delta.dy.abs() * 1.5 ||
        dx < 64 && (ms <= 0 || dx * 1000 / ms < 450)) {
      return;
    }
    (delta.dx < 0 ? widget.onNext : widget.onPrevious)?.call();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: down,
    onPointerMove: (event) {
      final start = _start;
      if (start == null) return;
      final delta = event.position - start;
      if (!enabled ||
          (delta.dy.abs() > 24 && delta.dy.abs() > delta.dx.abs())) {
        _start = null;
      }
    },
    onPointerUp: up,
    onPointerCancel: (event) {
      _pointers.remove(event.pointer);
      _start = null;
    },
    child: widget.child,
  );
}

/// Captures the visible order at entry. Replacing the keyed child on a turn
/// also resets its zoom and disposes any pending preview for the old image.
class PhotoSequence<T> extends StatefulWidget {
  const PhotoSequence({
    super.key,
    required this.items,
    required this.initial,
    required this.builder,
    this.idOf,
  });

  final List<T> items;
  final T initial;
  final Object? Function(T)? idOf;
  final Widget Function(T, VoidCallback?, VoidCallback?) builder;

  @override
  State<PhotoSequence<T>> createState() => _PhotoSequenceState<T>();
}

class _PhotoSequenceState<T> extends State<PhotoSequence<T>> {
  late final items = List<T>.unmodifiable(widget.items);
  late int index = widget.idOf == null
      ? items.indexOf(widget.initial)
      : items.indexWhere(
          (item) => widget.idOf!(item) == widget.idOf!(widget.initial),
        );

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: ValueKey(index),
    child: widget.builder(
      index < 0 ? widget.initial : items[index],
      index > 0 ? () => setState(() => index--) : null,
      index >= 0 && index + 1 < items.length
          ? () => setState(() => index++)
          : null,
    ),
  );
}

class SwipeZoomImage extends StatefulWidget {
  const SwipeZoomImage({
    super.key,
    required this.child,
    this.onPrevious,
    this.onNext,
  });
  final Widget child;
  final VoidCallback? onPrevious, onNext;

  @override
  State<SwipeZoomImage> createState() => _SwipeZoomImageState();
}

class _SwipeZoomImageState extends State<SwipeZoomImage> {
  final transform = TransformationController();

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PhotoSwipeSurface(
    onPrevious: widget.onPrevious,
    onNext: widget.onNext,
    canSwipe: () => transform.value.getMaxScaleOnAxis() <= 1.01,
    child: InteractiveViewer(
      transformationController: transform,
      child: widget.child,
    ),
  );
}
