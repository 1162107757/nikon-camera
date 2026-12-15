import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import 'camera_trial_store.dart' show cameraTrialCaptureTime;
import 'camera_workbench_layout.dart';
import 'client_pick_store.dart';
import 'domain.dart';

String clientPhotoLabel(Photo photo) {
  final filename = photo.name;
  final dot = filename.lastIndexOf('.');
  final stem = dot <= 0 ? filename : filename.substring(0, dot);
  return stem.startsWith('DSC_') && stem.length > 4 ? stem.substring(4) : stem;
}

enum _Scope {
  all(null, '全部', Icons.grid_view_rounded),
  picked(ClientMark.picked, '已选', Icons.favorite_rounded),
  pending(ClientMark.pending, '待定', Icons.bookmark_rounded);

  const _Scope(this.mark, this.label, this.icon);
  final ClientMark? mark;
  final String label;
  final IconData icon;

  static _Scope forMark(ClientMark? mark) => switch (mark) {
    null => all,
    ClientMark.picked => picked,
    ClientMark.pending => pending,
  };
}

/// The filmstrip keeps the customer's position when new files arrive. Only a
/// changed focus, filter or viewport may ask it to reveal the current frame.
class ClientPickStrip extends StatefulWidget {
  const ClientPickStrip({
    super.key,
    required this.colors,
    required this.photos,
    required this.visible,
    required this.current,
    required this.marks,
    required this.filter,
    required this.panes,
    required this.onFilter,
    required this.onSelect,
    required this.onHold,
    required this.thumbnail,
    this.following = false,
  });

  final WorkbenchColors colors;
  final List<Photo> photos, visible, panes;
  final Photo? current;
  final Map<String, ClientMark> marks;
  final ClientMark? filter;
  final ValueChanged<ClientMark?> onFilter;
  final ValueChanged<Photo> onSelect;
  final VoidCallback onHold;
  final Widget Function(Photo) thumbnail;
  final bool following;

  @override
  State<ClientPickStrip> createState() => _ClientPickStripState();
}

class _ClientPickStripState extends State<ClientPickStrip> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _offsets = <(Axis, ClientMark?), double>{};
  (Axis, ClientMark?)? _view;
  Size? _viewport;
  bool _pendingReveal = false;

  WorkbenchColors get colors => widget.colors;
  _Scope get scope => _Scope.forMark(widget.filter);

  @override
  void didUpdateWidget(ClientPickStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current?.path != widget.current?.path ||
        (!oldWidget.following && widget.following)) {
      _pendingReveal = true;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _layout(Size size, Axis axis, double extent) {
    final view = (axis, widget.filter);
    final changed = _view != view;
    if (!changed && size == _viewport && !_pendingReveal) return;
    if (changed && _view != null && _scroll.hasClients) {
      _offsets[_view!] = _scroll.offset;
    }
    _pendingReveal = false;
    _view = view;
    _viewport = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || view != _view || !_scroll.hasClients) return;
      final pos = _scroll.position;
      if (!pos.hasContentDimensions) return;
      final index = widget.visible.indexWhere(
        (p) => p.path == widget.current?.path,
      );
      var target = changed ? _offsets[view] ?? 0 : pos.pixels;
      if (index >= 0) {
        final start = index * extent;
        final end = start + extent;
        if (start < target) {
          target = start;
        } else if (end > target + pos.viewportDimension) {
          target = end - pos.viewportDimension;
        }
      }
      target = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((target - pos.pixels).abs() > .5) _scroll.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final side = MediaQuery.orientationOf(context) == Orientation.landscape;
    final size = MediaQuery.sizeOf(context);
    return SizedBox(
      width: side ? (size.width * .14).clamp(100.0, 174.0) : null,
      height: side ? null : (size.height * .11).clamp(102.0, 136.0),
      child: Material(
        color: colors.film,
        child: Flex(
          direction: side ? Axis.vertical : Axis.horizontal,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(side, stacked: side && size.width * .14 < 132),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final axis = side ? Axis.vertical : Axis.horizontal;
                  // Photo area is 3:2 after subtracting caption, frame and gap.
                  final extent = side
                      ? (box.maxWidth - 24) * 2 / 3 + 36
                      : (box.maxHeight - 42) * 1.5 + 16;
                  _layout(box.biggest, axis, extent);
                  return NotificationListener<UserScrollNotification>(
                    onNotification: (notification) {
                      if (notification.depth == 0 &&
                          notification.direction != ScrollDirection.idle) {
                        widget.onHold();
                      }
                      return false;
                    },
                    child: ListView.builder(
                      key: const Key('client-filmstrip'),
                      controller: _scroll,
                      scrollDirection: axis,
                      padding: side
                          ? const EdgeInsets.symmetric(horizontal: 8)
                          : const EdgeInsets.symmetric(vertical: 7),
                      itemExtent: extent,
                      itemCount: widget.visible.length,
                      itemBuilder: (_, index) => _shot(
                        widget.visible[index],
                        side,
                        side ? box.maxWidth : extent,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(bool side, {required bool stacked}) {
    final active = widget.filter != null;
    final tint = active ? colors.accent : colors.ink;
    final button = PopupMenuButton<_Scope>(
      key: const Key('client-filter'),
      tooltip: '筛选照片',
      position: PopupMenuPosition.under,
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.line),
      ),
      onOpened: widget.onHold,
      onSelected: (item) => widget.onFilter(item.mark),
      itemBuilder: (_) {
        final counts = {for (final item in _Scope.values) item: 0};
        for (final photo in widget.photos) {
          final mark = widget.marks[photo.starKey];
          if (mark != null) {
            final key = _Scope.forMark(mark);
            counts[key] = counts[key]! + 1;
          }
        }
        counts[_Scope.all] = widget.photos.length;
        return [
          for (final item in _Scope.values) _filterItem(item, counts[item]!),
        ];
      },
      child: SizedBox(
        width: side ? 48 : 78,
        height: 48,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: active ? colors.selection : colors.surface,
              border: Border.all(color: active ? colors.accent : colors.line),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.filter_alt_outlined, color: tint, size: 20),
                if (!side) ...[
                  const SizedBox(width: 4),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '筛选',
                        style: TextStyle(color: tint, fontSize: 13),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return SizedBox(
      width: side ? null : 90,
      height: side ? 50 : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5),
        child: Flex(
          direction: side ? Axis.horizontal : Axis.vertical,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              fit: side ? FlexFit.tight : FlexFit.loose,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: FittedBox(
                  alignment: side ? Alignment.centerLeft : Alignment.center,
                  fit: BoxFit.scaleDown,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: active ? scope.label : '胶卷',
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        TextSpan(
                          text:
                              '${stacked ? '\n' : '  '}${widget.visible.length} 张',
                          style: TextStyle(color: colors.muted, fontSize: 13),
                        ),
                      ],
                    ),
                    maxLines: stacked ? 2 : 1,
                    textAlign: stacked ? TextAlign.center : TextAlign.start,
                  ),
                ),
              ),
            ),
            button,
          ],
        ),
      ),
    );
  }

  PopupMenuItem<_Scope> _filterItem(_Scope item, int count) {
    final selected = scope == item;
    return PopupMenuItem(
      key: ValueKey('client-filter-${item.name}'),
      value: item,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Container(
        decoration: BoxDecoration(
          color: selected ? colors.selection : null,
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(
          children: [
            Icon(item.icon, size: 18, color: colors.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                item.label,
                style: TextStyle(
                  color: selected ? colors.accent : colors.ink,
                  fontSize: 15,
                ),
              ),
            ),
            Text(
              '$count 张',
              style: TextStyle(color: colors.muted, fontSize: 13),
            ),
            const SizedBox(width: 6),
            if (selected)
              Icon(Icons.check_rounded, color: colors.accent, size: 18)
            else
              const SizedBox(width: 18),
          ],
        ),
      ),
    );
  }

  Widget _shot(Photo photo, bool side, double width) {
    final mark = _Scope.forMark(widget.marks[photo.starKey]);
    final selected = widget.current?.path == photo.path;
    final pane = widget.panes.indexWhere((p) => p.path == photo.path);
    final taken = width >= 148 ? cameraTrialCaptureTime(photo) : null;
    final raw = photo.info['raw'] == true;
    const radius = BorderRadius.all(Radius.circular(8));
    return Padding(
      padding: EdgeInsets.only(bottom: side ? 8 : 0, right: side ? 0 : 8),
      child: Semantics(
        key: ValueKey('client-shot-${photo.path}'),
        button: true,
        selected: selected,
        label: mark == _Scope.all ? photo.name : '${photo.name}，${mark.label}',
        child: Material(
          color: selected ? colors.selection : colors.surface,
          shape: RoundedRectangleBorder(
            side: BorderSide(
              color: selected ? colors.accent : colors.line,
              width: selected ? 2 : 1,
            ),
            borderRadius: radius,
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: () => widget.onSelect(photo),
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                child: Column(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            IgnorePointer(child: widget.thumbnail(photo)),
                            if (pane >= 0)
                              Positioned(
                                left: 4,
                                top: 4,
                                child: _badge(String.fromCharCode(65 + pane)),
                              ),
                            if (raw)
                              Positioned(
                                right: 4,
                                top: 4,
                                child: _badge('RAW'),
                              ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 24,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              clientPhotoLabel(photo),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: selected ? colors.accent : colors.ink,
                                fontSize: 12,
                                fontFamily: 'monospace',
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                          if (taken != null &&
                              MediaQuery.textScalerOf(context).scale(10) <= 11)
                            Text(
                              taken.toIso8601String().substring(11, 19),
                              style: TextStyle(
                                color: colors.muted,
                                fontSize: 10,
                                fontFamily: 'monospace',
                              ),
                            ),
                          if (mark != _Scope.all) ...[
                            const SizedBox(width: 3),
                            Icon(
                              mark.icon,
                              size: 15,
                              color: mark == _Scope.picked
                                  ? colors.accent
                                  : colors.muted,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _badge(String label) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black54,
      border: Border.all(color: Colors.white38),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          color: workbenchMonitorText,
          fontFamily: 'monospace',
        ),
      ),
    ),
  );
}
