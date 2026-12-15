import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'camera_workbench_layout.dart';
import 'client_pick_store.dart';
import 'domain.dart';
import 'photo_swipe_surface.dart';

/// Only the photograph is transformed. Badges and pick controls stay in place.
class ClientPickStage extends StatefulWidget {
  const ClientPickStage({
    super.key,
    required this.photos,
    required this.current,
    required this.imageBuilder,
    required this.marks,
    required this.onFocus,
    required this.onMark,
    required this.onPrevious,
    required this.onNext,
    required this.zoomed,
    required this.onZoomChanged,
    required this.onInteract,
  });

  final List<Photo> photos;
  final Photo current;
  final Widget Function(Photo) imageBuilder;
  final Map<String, ClientMark> marks;
  final ValueChanged<Photo> onFocus;
  final void Function(Photo, ClientMark) onMark;
  final VoidCallback? onPrevious, onNext;
  final bool zoomed;
  final ValueChanged<bool> onZoomChanged;
  final VoidCallback onInteract;

  @override
  State<ClientPickStage> createState() => _ClientPickStageState();
}

// Offset is expressed in fractions of a pane so rotation and focus changes
// retain the same framing in every pane without reloading any photo.
typedef _View = ({double zoom, Offset offset});

class _ClientPickStageState extends State<ClientPickStage> {
  static const _fit = (zoom: 1.0, offset: Offset.zero);
  static const _detail = (zoom: 2.2, offset: Offset.zero);
  late final _view = ValueNotifier<_View>(widget.zoomed ? _detail : _fit);
  static const _colors = WorkbenchColors(Brightness.dark);

  bool get _zoomed => _view.value.zoom > 1;

  @override
  void didUpdateWidget(ClientPickStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.zoomed != _zoomed) {
      _view.value = widget.zoomed ? _detail : _fit;
    }
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _changeView(_View view) {
    final wasZoomed = _zoomed;
    _view.value = view;
    if (wasZoomed != _zoomed) widget.onZoomChanged(_zoomed);
  }

  Widget _surface(Photo photo, int index) => _PhotoSurface(
    key: ValueKey(photo.path),
    photo: photo,
    index: index,
    view: _view,
    onView: _changeView,
    onFocus: () {
      if (widget.current.path != photo.path) widget.onFocus(photo);
    },
    child: widget.imageBuilder(photo),
  );

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (_) => widget.onInteract(),
    child: ColoredBox(
      color: workbenchMonitor,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final compact = bounds.maxHeight < 300 || bounds.maxWidth < 600;
          final margin = compact ? 5.0 : 12.0;
          if (widget.photos.length == 1) {
            return Stack(
              fit: StackFit.expand,
              children: [
                PhotoSwipeSurface(
                  key: ValueKey(widget.current.path),
                  canSwipe: () => !_zoomed,
                  onPrevious: widget.onPrevious,
                  onNext: widget.onNext,
                  child: Padding(
                    padding: EdgeInsets.all(margin),
                    child: _surface(widget.photos.single, 0),
                  ),
                ),
                if (!widget.zoomed) ...[
                  _arrow(true, widget.onPrevious, margin),
                  _arrow(false, widget.onNext, margin),
                ],
              ],
            );
          }
          final columns =
              widget.photos.length == 2 && bounds.maxHeight > bounds.maxWidth
              ? 1
              : 2;
          final rows = (widget.photos.length / columns).ceil();
          return Padding(
            padding: EdgeInsets.all(margin / 2),
            child: Column(
              children: [
                for (var row = 0; row < rows; row++)
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var col = 0; col < columns; col++)
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.all(margin / 2),
                              child: _pane(row * columns + col),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );

  Widget _arrow(bool previous, VoidCallback? turn, double margin) => Align(
    alignment: previous ? Alignment.centerLeft : Alignment.centerRight,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: margin),
      child: Material(
        color: Colors.black38,
        shape: const CircleBorder(side: BorderSide(color: Colors.white12)),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          key: Key(previous ? 'client-pick-previous' : 'client-pick-next'),
          onPressed: turn,
          color: workbenchMonitorText,
          disabledColor: Colors.white30,
          iconSize: 25,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          tooltip: previous ? '上一张' : '下一张',
          icon: Icon(previous ? Icons.chevron_left : Icons.chevron_right),
        ),
      ),
    ),
  );

  Widget _pane(int index) {
    if (index >= widget.photos.length) return const SizedBox.shrink();
    final photo = widget.photos[index];
    final active = photo.path == widget.current.path;
    final mark = widget.marks[photo.starKey];
    const radius = BorderRadius.all(Radius.circular(7));
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: active ? _colors.accent : Colors.transparent),
      ),
      child: Material(
        color: const Color(0xff121410),
        clipBehavior: Clip.antiAlias,
        borderRadius: radius,
        child: LayoutBuilder(
          builder: (context, box) => Column(
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _surface(photo, index),
                    Positioned(
                      left: 8,
                      top: 8,
                      child: IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            border: Border.all(color: Colors.white38),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            String.fromCharCode(65 + index),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              color: workbenchMonitorText,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: math.min(box.maxHeight * .45, 44),
                child: Ink(
                  color: active ? _colors.selection : _colors.surface,
                  child: Row(
                    children: [
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          photo.name
                              .replaceFirst(RegExp(r'^DSC_'), '')
                              .replaceFirst(RegExp(r'\.[^.]+$'), ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: workbenchMonitorText,
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                      for (final target in [
                        ClientMark.pending,
                        ClientMark.picked,
                      ])
                        _button(
                          photo,
                          index,
                          target,
                          mark == target,
                          box.maxWidth,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _button(
    Photo photo,
    int index,
    ClientMark target,
    bool selected,
    double width,
  ) {
    final heart = target == ClientMark.picked;
    final label = heart ? '喜欢' : '待定';
    final color = selected ? _colors.accent : workbenchMonitorText;
    final icon = heart
        ? (selected ? Icons.favorite : Icons.favorite_border)
        : (selected ? Icons.bookmark : Icons.bookmark_border);
    return Semantics(
      button: true,
      selected: selected,
      label: '$label ${photo.name}',
      child: InkWell(
        key: ValueKey('client-pick-mark-${target.name}-$index'),
        onTap: () {
          if (widget.current.path != photo.path) widget.onFocus(photo);
          widget.onMark(photo, target);
        },
        child: SizedBox(
          width: math.min(width / 3, heart && width >= 220 ? 71 : 44),
          height: double.infinity,
          child: ExcludeSemantics(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: color, size: 18),
                if (heart && width >= 220)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        selected ? '已选' : label,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(color: color, fontSize: 13),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PhotoSurface extends StatefulWidget {
  const _PhotoSurface({
    super.key,
    required this.photo,
    required this.index,
    required this.view,
    required this.onView,
    required this.onFocus,
    required this.child,
  });

  final Photo photo;
  final int index;
  final ValueNotifier<_View> view;
  final ValueChanged<_View> onView;
  final VoidCallback onFocus;
  final Widget child;

  @override
  State<_PhotoSurface> createState() => _PhotoSurfaceState();
}

class _PhotoSurfaceState extends State<_PhotoSurface> {
  Offset _tap = Offset.zero, _anchor = Offset.zero;
  double _startZoom = 1;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest;
      if (size.isEmpty) return const SizedBox.shrink();
      final info = widget.photo.info;
      final source = Size(
        (info['width'] as num?)?.toDouble() ?? 0,
        (info['height'] as num?)?.toDouble() ?? 0,
      );
      final image = source.isEmpty || !source.isFinite
          ? size
          : applyBoxFit(BoxFit.contain, source, size).destination;
      Offset relative(Offset p) =>
          Offset(p.dx / size.width - .5, p.dy / size.height - .5);
      Offset bound(Offset p, double zoom) {
        final x = math.max(0.0, (image.width * zoom / size.width - 1) / 2);
        final y = math.max(0.0, (image.height * zoom / size.height - 1) / 2);
        return Offset(p.dx.clamp(-x, x), p.dy.clamp(-y, y));
      }

      void move(double zoom, Offset translation) {
        widget.onView(
          zoom <= 1.01
              ? _ClientPickStageState._fit
              : (zoom: zoom, offset: bound(translation, zoom)),
        );
      }

      return Semantics(
        onTap: widget.onFocus,
        child: Listener(
          onPointerDown: (_) => widget.onFocus(),
          child: GestureDetector(
            key: ValueKey('client-pick-photo-${widget.index}'),
            behavior: HitTestBehavior.opaque,
            onDoubleTapDown: (d) => _tap = relative(d.localPosition),
            onDoubleTap: () {
              final zoom = widget.view.value.zoom > 1
                  ? 1.0
                  : _ClientPickStageState._detail.zoom;
              move(zoom, _tap * (1 - zoom));
            },
            onScaleStart: (d) {
              final view = widget.view.value;
              _startZoom = view.zoom;
              _anchor =
                  (relative(d.localFocalPoint) -
                      bound(view.offset, view.zoom)) /
                  view.zoom;
            },
            onScaleUpdate: (d) {
              final zoom = (_startZoom * d.scale).clamp(1.0, 5.0);
              move(zoom, relative(d.localFocalPoint) - _anchor * zoom);
            },
            child: ClipRect(
              child: ValueListenableBuilder<_View>(
                valueListenable: widget.view,
                child: RepaintBoundary(child: widget.child),
                builder: (context, view, child) {
                  final p = bound(view.offset, view.zoom);
                  return Transform.translate(
                    offset: Offset(p.dx * size.width, p.dy * size.height),
                    child: Transform.scale(scale: view.zoom, child: child),
                  );
                },
              ),
            ),
          ),
        ),
      );
    },
  );
}
