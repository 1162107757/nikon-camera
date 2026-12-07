part of 'editor.dart';

/// The normalized photo point under the centre of every comparison window.
/// A new card size changes its fitted pixel size, not the area being inspected.
class _ComparisonViewport extends ChangeNotifier {
  double _scale = 1;
  Offset _focus = const Offset(.5, .5);
  late final _gesture = _ComparisonZoomGesture(this);

  double get scale => _scale;

  void toggle() => _set(scale > 1 ? 1 : 2, const Offset(.5, .5));

  void _set(double value, Offset focus) {
    if (_scale == value && _focus == focus) return;
    _scale = value;
    _focus = focus;
    notifyListeners();
  }

  void _move(Size frame, Size fitted, Offset from, Offset to, double factor) {
    if (frame.isEmpty || fitted.isEmpty || !factor.isFinite || factor <= 0) {
      return;
    }
    final next = (scale * factor).clamp(1.0, 3.0).toDouble();
    double axis(
      double focus,
      double before,
      double after,
      double box,
      double image,
    ) {
      final centre = box / 2;
      final anchored = focus + (before - centre) / (image * scale);
      final proposed = anchored - (after - centre) / (image * next);
      // If this axis is still letterboxed, keep the photo centred on it.
      final inset = math.min(.5, centre / (image * next));
      return proposed.clamp(inset, 1 - inset).toDouble();
    }

    _set(
      next,
      Offset(
        axis(_focus.dx, from.dx, to.dx, frame.width, fitted.width),
        axis(_focus.dy, from.dy, to.dy, frame.height, fitted.height),
      ),
    );
  }

  Matrix4 _matrix(Size frame, Size fitted) {
    final dx =
        frame.width * (1 - scale) / 2 + (.5 - _focus.dx) * fitted.width * scale;
    final dy =
        frame.height * (1 - scale) / 2 +
        (.5 - _focus.dy) * fitted.height * scale;
    return Matrix4.diagonal3Values(scale, scale, 1)
      ..setEntry(0, 3, dx)
      ..setEntry(1, 3, dy);
  }

  @override
  void dispose() {
    _gesture.dispose();
    super.dispose();
  }
}

/// All windows enroll touches in a single arena recognizer. Two fingers can
/// land in different grid cells; both are mapped into the first photo's frame.
class _ComparisonZoomGesture extends OneSequenceGestureRecognizer {
  _ComparisonZoomGesture(this.viewport);

  final _ComparisonViewport viewport;
  final _positions = <int, Offset>{};
  Matrix4? _globalToFrame;
  Size _frame = Size.zero, _fitted = Size.zero;
  Offset _down = Offset.zero;
  bool _manipulating = false;

  Offset _local(Offset global) => _globalToFrame == null
      ? global
      : MatrixUtils.transformPoint(_globalToFrame!, global);

  void register(PointerDownEvent event, Size frame, Size fitted) {
    if (event.buttons != kPrimaryButton || frame.isEmpty || fitted.isEmpty) {
      return;
    }
    if (_positions.isEmpty) {
      _frame = frame;
      _fitted = fitted;
      _globalToFrame = event.transform;
      _down = _local(event.position);
    }
    _positions[event.pointer] = _local(event.position);
    addPointer(event);
    if (_positions.length > 1 || _manipulating) {
      _manipulating = true;
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    final previous = _positions[event.pointer];
    if (previous == null) return;
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      // Yields a stationary single finger to the tile's tap recognizer.
      resolvePointer(event.pointer, GestureDisposition.rejected);
      _forget(event.pointer);
      return;
    }
    if (event is! PointerMoveEvent) return;
    final position = _local(event.position);
    if (_positions.length == 1) {
      _positions[event.pointer] = position;
      if (!_manipulating) {
        if (viewport.scale <= 1 ||
            (position - _down).distance <=
                computeHitSlop(event.kind, gestureSettings)) {
          return;
        }
        _manipulating = true;
        resolve(GestureDisposition.accepted);
        viewport._move(_frame, _fitted, _down, position, 1);
      } else {
        viewport._move(_frame, _fitted, previous, position, 1);
      }
      return;
    }
    final pair = _positions.keys.take(2).toList(growable: false);
    final a = _positions[pair.first]!, b = _positions[pair.last]!;
    _positions[event.pointer] = position;
    if (!pair.contains(event.pointer)) return;
    final nextA = _positions[pair.first]!, nextB = _positions[pair.last]!;
    final span = (a - b).distance;
    viewport._move(
      _frame,
      _fitted,
      (a + b) / 2,
      (nextA + nextB) / 2,
      span < 1 ? 1 : (nextA - nextB).distance / span,
    );
  }

  void _forget(int pointer) {
    if (_positions.remove(pointer) != null) stopTrackingPointer(pointer);
  }

  @override
  void rejectGesture(int pointer) => _forget(pointer);

  @override
  void didStopTrackingLastPointer(int pointer) {
    resolve(GestureDisposition.rejected);
    _manipulating = false;
    _globalToFrame = null;
  }

  @override
  String get debugDescription => 'preset comparison zoom';
}

class _ComparisonZoomFrame extends StatelessWidget {
  const _ComparisonZoomFrame({
    required this.viewport,
    required this.imageSize,
    required this.child,
  });

  final _ComparisonViewport viewport;
  final Size? imageSize;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final frame = bounds.biggest;
        final source = imageSize;
        final fitted = source == null || !source.isFinite || source.isEmpty
            ? frame
            : applyBoxFit(BoxFit.contain, source, frame).destination;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) =>
              viewport._gesture.register(event, frame, fitted),
          child: ClipRect(
            child: ListenableBuilder(
              listenable: viewport,
              child: child,
              builder: (context, child) => Transform(
                transform: viewport._matrix(frame, fitted),
                transformHitTests: false,
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}
