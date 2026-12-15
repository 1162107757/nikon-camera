import 'dart:async';

import 'package:flutter/material.dart';

import 'camera_live.dart';
import 'camera_trial_store.dart' show cameraTrialCaptureTime;
import 'camera_workbench_layout.dart';
import 'client_pick_image.dart';
import 'client_pick_lock.dart';
import 'client_pick_stage.dart';
import 'client_pick_store.dart';
import 'client_pick_strip.dart';
import 'domain.dart';

part 'client_pick_review.dart';

enum _Panel { photos, review, done, pin, failedExit }

/// Replaces only the editor subtree. The live project owns the receiver,
/// membership checks and automatic preset; browsing never starts a transfer.
class ClientPickWorkspace extends StatefulWidget {
  const ClientPickWorkspace({
    super.key,
    required this.state,
    required this.live,
    required this.projectId,
    required this.name,
    required this.camera,
    required this.photos,
    required this.lock,
    required this.initial,
    required this.store,
    required this.onLeave,
    required this.readError,
    required this.retry,
  });
  final AppState state;
  final CameraLive live;
  final String projectId, name, camera;
  final List<Photo> photos;
  final ClientPickLock lock;
  final ClientPickStore store;
  final ClientPickRecord initial;
  final ValueChanged<ClientPickRecord> onLeave;
  final String? readError;
  final VoidCallback retry;

  @override
  State<ClientPickWorkspace> createState() => _ClientPickWorkspaceState();
}

class _ClientPickWorkspaceState extends State<ClientPickWorkspace> {
  late final _owner = widget.live.currentOwner;
  late ClientPickRecord _data = widget.initial, _saved = widget.initial;
  late Photo? _current = widget.photos.lastOrNull;
  late List<Photo> _visible = widget.photos;
  List<Photo> _panes = const [];
  ClientMark? _filter;
  bool _follow = true, _cinema = false, _zoomed = false, _busy = false;
  final _unseen = <String>{};
  final _markTouches = <int>{};
  _Panel _panel = _Panel.photos, _previous = _Panel.photos;
  List<Photo> _review = [];
  Set<String> _draft = {};
  Photo? _detail;
  String? _error, _reviewError;
  WorkbenchColors get colors => WorkbenchColors(Theme.of(context).brightness);
  void _change(VoidCallback update) => setState(update);
  bool get _allowed =>
      widget.state.core.businessEnabled &&
      widget.live.currentOwner == _owner &&
      widget.state.session['logoutPending'] != true;
  int get _index => _visible.indexWhere((p) => p.path == _current?.path);
  final _groups = <ClientMark, List<Photo>>{};
  Map<String, ClientMark>? _lastMarks;
  List<Photo> _marked(ClientMark mark) {
    if (!identical(_lastMarks, _data.marks)) {
      _lastMarks = _data.marks;
      _groups.clear();
      if (_data.marks.isNotEmpty) {
        for (final photo in widget.photos) {
          final value = _data.marks[photo.starKey];
          if (value != null) (_groups[value] ??= []).add(photo);
        }
      }
    }
    return _groups[mark] ?? const [];
  }

  @override
  void didUpdateWidget(ClientPickWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.photos, oldWidget.photos)) return;
    _lastMarks = null;
    final previous = {for (final p in oldWidget.photos) p.path};
    final index = _index;
    final byPath = {for (final p in widget.photos) p.path: p};
    _unseen.removeWhere((path) => !byPath.containsKey(path));
    // Keep the frame under a finger stable until the tap has resolved.
    if (_markTouches.isNotEmpty &&
        byPath.keys.any((path) => !previous.contains(path))) {
      _follow = false;
    }
    if (!_follow) {
      _unseen.addAll(byPath.keys.where((path) => !previous.contains(path)));
    }
    _reconcile(index);
    if (_panel == _Panel.review) {
      _review.removeWhere((p) => !byPath.containsKey(p.path));
      _draft.retainAll(_review.map((p) => p.starKey).toSet());
      if (!byPath.containsKey(_detail?.path)) _detail = null;
    }
  }

  void _reconcile(int index) {
    _visible = _filter == null ? widget.photos : _marked(_filter!);
    final visibleByPath = {for (final p in _visible) p.path: p};
    final oldCurrent = _current;
    _current = _follow
        ? _visible.lastOrNull
        : visibleByPath[_current?.path] ??
              (_visible.isEmpty
                  ? null
                  : _visible[index.clamp(0, _visible.length - 1)]);
    if (_panes.any((p) => !visibleByPath.containsKey(p.path))) {
      _panes = [];
      _zoomed = false;
    } else if (_panes.isNotEmpty) {
      _panes = [for (final p in _panes) visibleByPath[p.path]!];
    }
    if (_current?.path != oldCurrent?.path) _zoomed = false;
    if (_current == null) _cinema = false;
    _unseen.remove(_current?.path);
  }

  void _hold() {
    if (_follow) setState(() => _follow = false);
  }

  void _latest() => setState(() {
    _follow = true;
    _filter = null;
    _panes = [];
    _zoomed = false;
    _unseen.clear();
    _reconcile(0);
  });
  void _focus(Photo p) {
    if (!_visible.any((a) => a.path == p.path)) return;
    setState(() {
      _follow = false;
      if (_panes.isEmpty) {
        _zoomed = false;
      } else if (!_panes.any((a) => a.path == p.path)) {
        _panes = [
          for (final a in _panes)
            if (a.path == _current?.path) p else a,
        ];
      }
      _current = p;
      _unseen.remove(p.path);
    });
  }

  void _setFilter(ClientMark? mark) => setState(() {
    _filter = mark;
    _follow = false;
    _zoomed = false;
    _panes = [];
    _reconcile(0);
  });
  void _compare(int n) {
    if (n > _visible.length || _current == null) return;
    setState(() {
      _follow = false;
      _zoomed = false;
      final i = _index.clamp(0, _visible.length - n);
      _panes = _visible.sublist(i, i + n);
      _unseen.removeAll(_panes.map((p) => p.path));
    });
  }

  Widget _image(Photo p, {bool small = false}) => ClientPickImage(
    key: ValueKey((p.path, small)),
    state: widget.state,
    photo: p,
    projectId: widget.projectId,
    thumbnail: small,
  );

  // Writes are serialized by the store. Only the newest attempt owns the
  // error banner. Never acknowledge a confirmation before its rename succeeds.
  Future<void> _write(ClientPickRecord snapshot) async {
    try {
      await widget.store.write(snapshot);
      if (!mounted) return;
      _saved = snapshot;
      if (identical(_data, snapshot) && _error != null) {
        setState(() => _error = null);
      }
    } catch (_) {
      if (mounted && identical(_data, snapshot)) {
        setState(() => _error = '选片尚未保存，请检查本机空间后重试。');
      }
    }
  }

  ClientPickRecord _replace(Map<String, ClientMark> marks) => ClientPickRecord(
    marks: marks,
    confirmed: _data.confirmed,
    confirmedAt: _data.confirmedAt,
  );
  void _mark(Photo photo, ClientMark mark) {
    if (_busy ||
        !_allowed ||
        _panel != _Panel.photos ||
        !_visible.any((p) => p.path == photo.path)) {
      return;
    }
    final key = photo.starKey;
    final marks = Map.of(_data.marks);
    if (marks[key] == mark) {
      marks.remove(key);
    } else {
      marks[key] = mark;
    }
    setState(() {
      _current = photo;
      _data = _replace(marks);
      _reconcile(_index);
    });
    unawaited(_write(_data));
  }

  void _startReview() {
    final chosen = _marked(ClientMark.picked);
    if (chosen.isEmpty || !_allowed) return;
    setState(() {
      _follow = false;
      _panel = _Panel.review;
      _reviewError = null;
      _review = List.of(chosen);
      _draft = {for (final p in chosen) p.starKey};
      _detail = null;
    });
  }

  Future<void> _commit({required bool confirm}) async {
    if (!_allowed ||
        _busy ||
        _panel != _Panel.review ||
        confirm && _draft.isEmpty) {
      return;
    }
    final marks = Map.of(_data.marks);
    for (final p in _review) {
      if (!_draft.contains(p.starKey)) marks.remove(p.starKey);
    }
    final next = confirm
        ? ClientPickRecord(
            marks: marks,
            confirmed: Set.of(_draft),
            confirmedAt: DateTime.now(),
          )
        : _replace(marks);
    setState(() {
      _busy = true;
      _reviewError = null;
    });
    try {
      await widget.store.write(next);
      if (!mounted) return;
      setState(() {
        _saved = _data = next;
        _panel = confirm ? _Panel.done : _Panel.photos;
        _reconcile(_index);
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _reviewError = '未能保存选片，请检查本机空间后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _askPin() => setState(() {
    _follow = false;
    _previous = _panel;
    _panel = _Panel.pin;
  });
  Future<void> _leave() async {
    if (_busy) return;
    setState(() => _busy = true);
    if (!identical(_saved, _data)) await _write(_data);
    if (!mounted) return;
    if (identical(_saved, _data)) {
      widget.onLeave(_saved);
    } else {
      setState(() {
        _busy = false;
        _panel = _Panel.failedExit;
      });
    }
  }

  void _back() {
    if (_busy) return;
    if (_panel == _Panel.pin) {
      setState(() => _panel = _previous);
    } else if (_panel != _Panel.photos) {
      setState(() {
        if (_detail != null) {
          _detail = null;
        } else {
          _panel = _Panel.photos;
        }
      });
    } else if (_zoomed) {
      setState(() => _zoomed = false);
    } else if (_cinema) {
      setState(() => _cinema = false);
    } else if (_panes.isNotEmpty) {
      _compare(0);
    } else if (_filter != null) {
      _setFilter(null);
    } else {
      _askPin();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.state,
    builder: (context, _) => _workspace(context),
  );

  Widget _workspace(BuildContext context) {
    final c = colors;
    final allowed = _allowed;
    final modal =
        _panel != _Panel.photos &&
        (allowed || _panel == _Panel.pin || _panel == _Panel.failedExit);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _back();
      },
      child: Theme(
        data: c.toolTheme(Theme.of(context)),
        child: Scaffold(
          backgroundColor: c.surface,
          body: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(
                  excluding: modal,
                  child: ExcludeFocus(
                    excluding: modal,
                    child: allowed
                        ? _layout(c)
                        : Center(
                            child: FilledButton.icon(
                              onPressed: _askPin,
                              icon: const Icon(Icons.lock_outline),
                              label: const Text('请摄影师返回工作台查看使用权限'),
                            ),
                          ),
                  ),
                ),
                if (modal) ...[
                  const ModalBarrier(dismissible: false, color: Colors.black54),
                  AbsorbPointer(
                    absorbing: _busy,
                    child: switch (_panel) {
                      _Panel.pin => ClientPickKeypad(
                        colors: c,
                        lock: widget.lock,
                        onCancel: _back,
                        onSuccess: (_) => _leave(),
                      ),
                      _Panel.review => _reviewPanel(c),
                      _Panel.done => _done(c),
                      _Panel.failedExit => AlertDialog(
                        title: const Text('选片尚未保存'),
                        content: const Text(
                          '请检查本机剩余空间。放弃本次未保存的修改将恢复上次成功保存的记录。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => widget.onLeave(_saved),
                            child: const Text('放弃未保存的修改'),
                          ),
                          FilledButton(
                            onPressed: _leave,
                            child: const Text('重试保存'),
                          ),
                        ],
                      ),
                      _Panel.photos => const SizedBox.shrink(),
                    },
                  ),
                ],
                if (_busy) const Center(child: CircularProgressIndicator()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _layout(WorkbenchColors c) {
    final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
    final strip = ClientPickStrip(
      key: const ValueKey('client-film'),
      following: _follow,
      colors: c,
      photos: widget.photos,
      visible: _visible,
      current: _current,
      marks: _data.marks,
      filter: _filter,
      panes: _panes,
      onFilter: _setFilter,
      onSelect: _focus,
      onHold: _hold,
      thumbnail: (p) => _image(p, small: true),
    );
    final monitor = Expanded(child: _monitor(c));
    return Column(
      children: [
        if (!_cinema) _header(c),
        if (_error != null || widget.readError != null)
          Row(
            children: [
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _error ?? '暂时无法读取新照片',
                  style: TextStyle(color: c.accent, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: _error == null ? widget.retry : () => _write(_data),
                child: const Text('重试'),
              ),
            ],
          ),
        Expanded(
          child: Flex(
            direction: wide ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!_cinema && wide) strip,
              monitor,
              if (!_cinema && !wide) strip,
            ],
          ),
        ),
        if (!_cinema) _footer(c),
      ],
    );
  }

  Widget _header(WorkbenchColors c) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 640;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 16,
        vertical: compact ? 3 : 7,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          if (width >= 380) ...[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: c.film,
                border: Border.all(color: c.line),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.folder_open_outlined, size: 21, color: c.muted),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Flex(
              direction: compact ? Axis.vertical : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: compact
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Flexible(
                  fit: FlexFit.loose,
                  child: Text(
                    widget.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.ink,
                      fontSize: compact ? 14 : 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (!compact)
                  Container(
                    height: 18,
                    width: 1,
                    color: c.line,
                    margin: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                Text(
                  '客户选片',
                  style: TextStyle(fontSize: compact ? 12 : 14, color: c.muted),
                ),
              ],
            ),
          ),
          if (width > 800 && widget.camera.isNotEmpty) ...[
            Icon(Icons.camera_alt_outlined, color: c.muted, size: 18),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 168),
              child: Text(
                widget.camera,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: c.muted),
              ),
            ),
            const SizedBox(width: 16),
          ],
          ListenableBuilder(
            listenable: widget.live,
            builder: (_, _) {
              final live = widget.live;
              final ours =
                  live.owner == _owner && live.projectId == widget.projectId;
              final text = !ours || !live.active
                  ? '未接收'
                  : switch (live.phase) {
                      CameraLivePhase.blocked => '接收需确认',
                      CameraLivePhase.paused => '接收已暂停',
                      CameraLivePhase.stopping => '正在停止',
                      CameraLivePhase.starting => '正在准备',
                      CameraLivePhase.failed => '接收失败',
                      _ => '接收中',
                    };
              final color = text == '接收中' ? c.ready : c.muted;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.circle, size: 7, color: color),
                  const SizedBox(width: 6),
                  Text(
                    text,
                    style: TextStyle(
                      fontSize: compact ? 11 : 13,
                      color: color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              );
            },
          ),
          SizedBox(width: compact ? 7 : 16),
          OutlinedButton.icon(
            key: const Key('client-handoff'),
            onPressed: _askPin,
            icon: const Icon(Icons.lock_outline_rounded, size: 17),
            label: const Text('摄影师'),
            style: OutlinedButton.styleFrom(
              foregroundColor: c.ink,
              side: BorderSide(color: c.line),
              padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 14),
              textStyle: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(fontSize: compact ? 12 : 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _monitor(WorkbenchColors c) {
    final current = _current, idx = _index;
    final taken = current == null ? null : cameraTrialCaptureTime(current);
    final count = _visible.length, compare = _panes.isNotEmpty;
    return ColoredBox(
      color: workbenchMonitor,
      child: LayoutBuilder(
        builder: (context, box) {
          final compact =
              box.maxWidth < 555 ||
              MediaQuery.textScalerOf(context).scale(14) > 19;
          final text = Theme.of(context).textTheme.bodyMedium!.copyWith(
            color: workbenchMonitorMuted,
            fontSize: compact ? 11 : 13,
          );
          final controls = TextButton.styleFrom(
            foregroundColor: workbenchMonitorText,
            disabledForegroundColor: Colors.white38,
            minimumSize: Size(38, box.maxHeight < 350 ? 36 : 43),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 12),
            textStyle: text,
          );
          Widget control(IconData icon, String label) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18),
              if (!compact || box.maxWidth > 400) ...[
                const SizedBox(width: 6),
                Text(label),
              ],
            ],
          );
          Widget countButton(ClientMark mark) {
            final picked = mark == ClientMark.picked;
            final amount = _marked(mark).length;
            return TextButton(
              key: Key('client-count-${mark.name}'),
              onPressed: () => _setFilter(_filter == mark ? null : mark),
              style: controls.copyWith(
                foregroundColor: WidgetStatePropertyAll(
                  _filter == mark
                      ? const Color(0xfff2af7b)
                      : workbenchMonitorText,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    picked ? Icons.favorite_rounded : Icons.bookmark_rounded,
                    size: 16,
                    color: picked
                        ? const Color(0xfff2af7b)
                        : const Color(0xffe3cf9d),
                  ),
                  const SizedBox(width: 4),
                  Text('${picked ? '已选' : '待定'} $amount${compact ? '' : ' 张'}'),
                ],
              ),
            );
          }

          return Column(
            children: [
              ColoredBox(
                color: workbenchMonitorBar,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 15),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                '${(idx + 1).toString().padLeft(2, '0')} / ${count.toString().padLeft(2, '0')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.copyWith(
                                  color: workbenchMonitorText,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                            if (!compact) ...[
                              const SizedBox(width: 18),
                              Text(
                                compare
                                    ? (_zoomed ? '同步放大' : '同屏对比')
                                    : _follow
                                    ? '跟随最新'
                                    : '暂停跟随',
                                style: text,
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (compare)
                        TextButton(
                          key: const Key('client-compare-end'),
                          style: controls,
                          onPressed: () => _compare(0),
                          child: control(Icons.crop_original_rounded, '退出对比'),
                        )
                      else
                        PopupMenuButton<int>(
                          key: const Key('client-compare'),
                          tooltip: '同屏对比',
                          enabled: count >= 2,
                          onOpened: _hold,
                          onSelected: _compare,
                          color: c.surface,
                          position: PopupMenuPosition.under,
                          itemBuilder: (_) => [
                            for (final n in [2, 4])
                              PopupMenuItem(
                                value: n,
                                enabled: count >= n,
                                key: Key('client-compare-$n'),
                                child: Row(
                                  children: [
                                    Icon(
                                      n == 2
                                          ? Icons.view_column_outlined
                                          : Icons.grid_view_rounded,
                                      color: count >= n ? c.ink : c.muted,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 10),
                                    Text(n == 2 ? '两张对比' : '四张对比'),
                                  ],
                                ),
                              ),
                          ],
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 9),
                            child: SizedBox(
                              height: box.maxHeight < 350 ? 36 : 43,
                              child: IconTheme(
                                data: IconThemeData(
                                  color: count >= 2
                                      ? workbenchMonitorText
                                      : Colors.white38,
                                ),
                                child: DefaultTextStyle(
                                  style: text.copyWith(
                                    color: count >= 2
                                        ? workbenchMonitorText
                                        : Colors.white38,
                                  ),
                                  child: control(
                                    Icons.space_dashboard_outlined,
                                    '同屏对比',
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      TextButton(
                        key: const Key('client-zoom'),
                        style: controls,
                        onPressed: current == null
                            ? null
                            : () => setState(() {
                                _follow = false;
                                _zoomed = !_zoomed;
                              }),
                        child: control(
                          _zoomed
                              ? Icons.fit_screen_outlined
                              : Icons.zoom_in_rounded,
                          _zoomed ? '还原' : '放大',
                        ),
                      ),
                      IconButton(
                        key: const Key('client-fullscreen'),
                        color: workbenchMonitorText,
                        disabledColor: Colors.white38,
                        tooltip: _cinema ? '退出全屏' : '全屏看图',
                        onPressed: current == null && !_cinema
                            ? null
                            : () => setState(() {
                                _cinema = !_cinema;
                                _follow = false;
                              }),
                        icon: Icon(
                          _cinema
                              ? Icons.fullscreen_exit_rounded
                              : Icons.fullscreen_rounded,
                          size: 23,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (current == null)
                      Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                switch (_filter) {
                                  ClientMark.picked => '还没有已选照片',
                                  ClientMark.pending => '还没有待定照片',
                                  null => '本次拍摄还没有照片',
                                },
                                style: text.copyWith(
                                  color: workbenchMonitorText,
                                  fontSize: 16,
                                ),
                              ),
                              if (_filter != null)
                                TextButton(
                                  style: controls,
                                  onPressed: () => _setFilter(null),
                                  child: const Text('查看全部照片'),
                                ),
                            ],
                          ),
                        ),
                      )
                    else
                      ClientPickStage(
                        photos: compare ? _panes : [current],
                        current: current,
                        imageBuilder: (p) => _image(p),
                        marks: _data.marks,
                        onFocus: _focus,
                        onMark: _mark,
                        onPrevious: idx > 0
                            ? () => _focus(_visible[idx - 1])
                            : null,
                        onNext: idx >= 0 && idx + 1 < count
                            ? () => _focus(_visible[idx + 1])
                            : null,
                        zoomed: _zoomed,
                        onZoomChanged: (v) => setState(() {
                          _zoomed = v;
                          _follow = false;
                        }),
                        onInteract: _hold,
                      ),
                    if (_unseen.isNotEmpty)
                      Align(
                        alignment: const Alignment(0, .87),
                        child: FilledButton.icon(
                          key: const Key('client-new-photos'),
                          onPressed: _latest,
                          style: FilledButton.styleFrom(
                            backgroundColor: c.surface,
                            foregroundColor: c.accent,
                          ),
                          icon: const Icon(Icons.sensors_rounded),
                          label: Text('${_unseen.length} 张新照片'),
                        ),
                      ),
                    if (_cinema && current != null && !compare)
                      Positioned(
                        right: 18,
                        bottom: 16,
                        child: IconButton.filled(
                          key: const Key('client-cinema-like'),
                          color: const Color(0xfff2af7b),
                          onPressed: () => _mark(current, ClientMark.picked),
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.black54,
                            foregroundColor: const Color(0xfff2af7b),
                          ),
                          tooltip: '喜欢',
                          icon: Icon(
                            _data.marks[current.starKey] == ClientMark.picked
                                ? Icons.favorite
                                : Icons.favorite_border,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (!_cinema)
                ColoredBox(
                  color: workbenchMonitorBar,
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: compact ? 10 : 18,
                      right: compact ? 3 : 8,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  current?.name ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.copyWith(
                                    fontFamily: 'monospace',
                                    color: workbenchMonitorText,
                                  ),
                                ),
                              ),
                              if (!compact && taken != null)
                                Padding(
                                  padding: const EdgeInsets.only(left: 14),
                                  child: Text(
                                    taken.toIso8601String().substring(11, 19),
                                    style: text,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        countButton(ClientMark.pending),
                        countButton(ClientMark.picked),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _footer(WorkbenchColors c) {
    final current = _current,
        mark = current == null ? null : _data.marks[current.starKey];
    final total = _marked(ClientMark.picked).length;
    final width = MediaQuery.sizeOf(context).width;
    final small = width < 600;
    final tight =
        width < 360 ||
        (small && MediaQuery.textScalerOf(context).scale(13) > 16);
    Widget button(
      String key,
      String title,
      IconData icon,
      bool active,
      VoidCallback? action, {
      bool hide = false,
    }) {
      return TextButton(
        key: Key('client-$key'),
        onPressed: action,
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 44),
          padding: EdgeInsets.symmetric(horizontal: small ? 7 : 16),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          foregroundColor: active ? c.accent : c.ink,
          backgroundColor: active ? c.selection : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!hide || tight)
              Icon(
                icon,
                size: small ? 18 : 21,
                semanticLabel: tight ? title : null,
              ),
            if (!tight) ...[
              if (!hide) SizedBox(width: small ? 4 : 8),
              Text(title, style: TextStyle(fontSize: small ? 13 : 15)),
            ],
          ],
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: small ? 5 : 14,
          vertical: small ? 4 : 9,
        ),
        child: Row(
          children: [
            button(
              'follow',
              _follow ? '跟随最新' : '恢复跟随',
              Icons.sensors_rounded,
              _follow,
              _follow ? _hold : _latest,
              hide: small,
            ),
            const Spacer(),
            Listener(
              key: ValueKey(current?.path),
              onPointerDown: (event) => _markTouches.add(event.pointer),
              onPointerUp: (event) => _markTouches.remove(event.pointer),
              onPointerCancel: (event) => _markTouches.remove(event.pointer),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  button(
                    'pending',
                    '待定',
                    mark == ClientMark.pending
                        ? Icons.bookmark
                        : Icons.bookmark_border,
                    mark == ClientMark.pending,
                    current == null
                        ? null
                        : () => _mark(current, ClientMark.pending),
                  ),
                  button(
                    'picked',
                    mark == ClientMark.picked ? '已选' : '喜欢',
                    mark == ClientMark.picked
                        ? Icons.favorite
                        : Icons.favorite_border,
                    mark == ClientMark.picked,
                    current == null
                        ? null
                        : () => _mark(current, ClientMark.picked),
                  ),
                ],
              ),
            ),
            if (!small)
              Container(
                height: 22,
                width: 1,
                color: c.line,
                margin: const EdgeInsets.symmetric(horizontal: 16),
              )
            else
              const SizedBox(width: 5),
            FilledButton(
              key: const Key('client-review'),
              onPressed: total == 0 ? null : _startReview,
              style: FilledButton.styleFrom(
                backgroundColor: c.ink,
                foregroundColor: c.surface,
                padding: EdgeInsets.symmetric(horizontal: small ? 10 : 20),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(50, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              child: Text(
                '确认选片  $total',
                style: TextStyle(
                  fontSize: small ? 13 : 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
