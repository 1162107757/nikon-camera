import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'album_batch.dart';
import 'camera_live.dart';
import 'camera_workbench_layout.dart';
import 'camera_workbench_preset.dart';
import 'domain.dart';
import 'editor.dart';
import 'photo_grid.dart';
import 'widgets.dart';
import 'workbench_immersive.dart';
import 'capture_plans.dart';

enum _WorkbenchFormat {
  jpeg('JPEG'),
  raw('RAW');

  const _WorkbenchFormat(this.label);
  final String label;

  bool matches(Photo photo) => (photo.info['raw'] == true) == (this == raw);
}

/// Edits the originals committed to one shooting project as they arrive.
class CameraLiveWorkbenchPage extends StatefulWidget {
  const CameraLiveWorkbenchPage({
    super.key,
    required this.state,
    required this.live,
    required this.projectId,
    this.initialProjectName = '',
    this.onConnect,
    this.autoStart = true,
  });

  final AppState state;
  final CameraLive live;
  final String projectId;
  final String initialProjectName;
  final Future<bool> Function()? onConnect;
  final bool autoStart;

  @override
  State<CameraLiveWorkbenchPage> createState() =>
      _CameraLiveWorkbenchPageState();
}

class _CameraLiveWorkbenchPageState extends State<CameraLiveWorkbenchPage> {
  final _editor = EditorWorkbenchController();
  final _filmstripPosition = _FilmstripPosition();
  late final String _owner = widget.live.currentOwner;
  late List<Photo> _library = widget.state.photos;
  late Set<String> _stars = widget.state.starredPhotos;
  final _seenPaths = <String>{};
  final _thumbnails = <String, Future<ImageProvider?>>{};
  List<String> _paths = [];
  List<Photo> _photos = [], _visiblePhotos = [];
  _WorkbenchFormat? _selectedFormat;
  _WorkbenchFormat get _format => _selectedFormat ?? _WorkbenchFormat.jpeg;
  Photo? _selected;
  (int, String?)? _lastReceipt;
  CameraWorkbenchPreset? _autoPreset;
  late String _projectName = widget.initialProjectName.trim();
  String? _readError, _presetError, _receiveError;
  bool _changingReception = false, _needsConnection = false;
  bool _follow = true, _reading = false, _reload = false, _switching = false;
  String _cameraModel = '', _cameraTransport = '';
  bool _loaded = false, _invalid = false;
  int _revealNewest = 0;

  bool get _current =>
      mounted &&
      !_invalid &&
      _owner == widget.live.currentOwner &&
      widget.state.session['logoutPending'] != true;

  bool get _matchingReception =>
      widget.live.owner == _owner && widget.live.projectId == widget.projectId;

  @override
  void initState() {
    super.initState();
    _lastReceipt = _receipt;
    widget.live.addListener(_received);
    widget.state.addListener(_libraryChanged);
    unawaited(_openProject());
  }

  Future<void> _openProject() async {
    await _refresh();
    if (_current && widget.autoStart && !widget.live.active) {
      await _startReceiving(interactive: false);
    }
  }

  bool get _canStart =>
      _current && _loaded && ModalRoute.of(context)?.isCurrent != false;

  bool _hasSession(Json status) =>
      status['connected'] == true &&
      status['session'] is String &&
      (status['session'] as String).trim().isNotEmpty;

  Future<void> _startReceiving({required bool interactive}) async {
    final live = widget.live;
    if (!_canStart || _changingReception || live.active || live.working) return;
    setState(() {
      _changingReception = true;
      _receiveError = null;
    });
    try {
      var status = await widget.state.core.call('camera.status');
      if (!_canStart || live.active) return;
      if (!_hasSession(status)) {
        setState(() => _needsConnection = true);
        final connect = widget.onConnect;
        if (!interactive || connect == null || !await connect()) return;
        if (!_canStart || live.active) return;
        status = await widget.state.core.call('camera.status');
        if (!_canStart || live.active || !_hasSession(status)) return;
      }
      setState(() {
        _needsConnection = false;
        _cameraModel = status['model'] as String? ?? '';
        _cameraTransport = status['transport'] as String? ?? '';
      });
      await live.startForWorkbench(widget.projectId, _projectName);
    } catch (failure) {
      if (_current) setState(() => _receiveError = '$failure');
    } finally {
      if (_current) setState(() => _changingReception = false);
    }
  }

  @override
  void dispose() {
    widget.live.removeListener(_received);
    widget.state.removeListener(_libraryChanged);
    super.dispose();
  }

  (int, String?)? get _receipt => _matchingReception
      ? (widget.live.completed, widget.live.latestPhoto?.path)
      : null;

  void _received() {
    if (!_current) return;
    final receipt = _receipt;
    if (receipt == null || _lastReceipt == receipt) return;
    _lastReceipt = receipt;
    unawaited(_refresh());
  }

  void _libraryChanged() {
    if (_invalid) return;
    if (!_current) {
      setState(() {
        _invalid = true;
        _photos = [];
        _visiblePhotos = [];
        _thumbnails.clear();
        _selected = null;
        _autoPreset = null;
      });
      return;
    }
    final photosChanged = !identical(_library, widget.state.photos);
    if (!photosChanged && identical(_stars, widget.state.starredPhotos)) return;
    setState(() {
      _stars = widget.state.starredPhotos;
      _library = widget.state.photos;
      if (photosChanged) _indexPhotos();
    });
  }

  void _indexPhotos() {
    final previousNewest = _visiblePhotos.lastOrNull?.path;
    final library = {for (final photo in _library) photo.path: photo};
    _photos = [for (final path in _paths) ?library[path]];
    if (_photos.isNotEmpty) {
      _selectedFormat ??= _photos.any(_WorkbenchFormat.jpeg.matches)
          ? _WorkbenchFormat.jpeg
          : _WorkbenchFormat.raw;
    }
    _filterPhotos();
    if (_follow &&
        _visiblePhotos.isNotEmpty &&
        _visiblePhotos.last.path != previousNewest) {
      _revealNewest++;
    }
    if (_selected case final selected?) {
      _selected = _paths.contains(selected.path)
          ? library[selected.path]
          : null;
    }
    _selected ??= _visiblePhotos.lastOrNull;
  }

  void _filterPhotos() {
    _visiblePhotos = _photos.where(_format.matches).toList();
  }

  Future<void> _selectFormat(_WorkbenchFormat format) async {
    if (!_current || _switching || _selectedFormat == format) return;
    setState(() => _switching = true);
    try {
      if (!await _editor.beforeSwitch() || !_current) return;
      setState(() {
        _selectedFormat = format;
        _filterPhotos();
        _selected = _visiblePhotos.lastOrNull;
        _revealNewest++;
      });
    } finally {
      if (_current) setState(() => _switching = false);
    }
  }

  Future<ImageProvider?> _thumbnail(Photo photo) {
    final existing = _thumbnails.remove(photo.path);
    final result = existing ?? _loadThumbnail(photo);
    _thumbnails[photo.path] = result;
    // Keep recently visible and selected images without retaining an entire shoot.
    if (_thumbnails.length > 32) _thumbnails.remove(_thumbnails.keys.first);
    return result;
  }

  Future<ImageProvider?> _loadThumbnail(Photo photo) async {
    try {
      var path = photo.path;
      if (_WorkbenchFormat.raw.matches(photo)) {
        final live = widget.live;
        final ready = _matchingReception && live.latestPhoto?.path == path
            ? live.latestPreviewPath
            : null;
        final preview =
            ready ??
            await loadCatalogRawThumbnail(
              widget.state.core,
              path,
              isCurrent: () => _current,
            );
        if (preview == null || !_current) return null;
        path = preview;
      }
      return ResizeImage.resizeIfNeeded(256, null, FileImage(File(path)));
    } catch (_) {
      return null;
    }
  }

  Future<void> _refresh() async {
    if (!_current) return;
    if (_reading) {
      _reload = true;
      return;
    }
    setState(() {
      _reading = true;
      _readError = null;
    });
    try {
      do {
        _reload = false;
        final preset = _autoPreset;
        final result = await widget.state.core.call('project.open', {
          'owner': _owner,
          'projectId': widget.projectId,
        });
        if (!_current) return;
        // Project storage returns newest first. The filmstrip appends on the right.
        final paths = <String>{
          for (final row in (result['photos'] as List).reversed.map(object))
            if (row['path'] case final String path) path,
        }.toList();
        final capturePlan = await activeCapturePlan(widget.state);
        if (!_current) return;
        if (_loaded && preset != null && capturePlan == null) {
          final byPath = {
            for (final photo in widget.state.photos) photo.path: photo,
          };
          for (final path in paths.where(
            (path) => !_seenPaths.contains(path),
          )) {
            if (!_current) return;
            if (!identical(_autoPreset, preset)) break;
            final photo = byPath[path];
            if (photo == null) continue;
            try {
              await applyCameraWorkbenchPreset(
                widget.state,
                _owner,
                photo,
                preset,
                isCurrent: () => _current && identical(_autoPreset, preset),
              );
            } catch (_) {
              if (_current && identical(_autoPreset, preset)) {
                _presetError = '「${photo.name}」未能自动套用预设，可手动应用。';
              }
            }
          }
        }
        if (!_current) return;
        setState(() {
          _seenPaths.addAll(paths);
          _paths = paths;
          final name = (result['name'] as String?)?.trim();
          if (name != null && name.isNotEmpty) _projectName = name;
          _library = widget.state.photos;
          _indexPhotos();
          _loaded = true;
        });
        if (_visiblePhotos.lastOrNull case final newest? when _follow) {
          await _select(newest, manual: false);
        }
      } while (_reload && _current);
    } catch (_) {
      if (_current) {
        setState(() => _readError = '暂时无法读取拍摄记录。');
      }
    } finally {
      if (_current) setState(() => _reading = false);
    }
  }

  Future<void> _select(Photo photo, {required bool manual}) async {
    if (!_current ||
        _switching ||
        !_visiblePhotos.any((item) => item.path == photo.path)) {
      return;
    }
    if (manual) {
      _filmstripPosition.remember();
      _holdCurrent();
    }
    if (_selected?.path == photo.path) return;
    setState(() => _switching = true);
    try {
      if (!await _editor.beforeSwitch() || !_current || !manual && !_follow) {
        return;
      }
      final selected = _visiblePhotos
          .where((item) => item.path == photo.path)
          .firstOrNull;
      if (selected != null) setState(() => _selected = selected);
    } finally {
      if (_current) setState(() => _switching = false);
    }
  }

  void _holdCurrent() {
    if (_current && _follow) setState(() => _follow = false);
  }

  void _setFollow(bool follow) {
    setState(() {
      _follow = follow;
      if (follow) _revealNewest++;
    });
    final newest = _visiblePhotos.lastOrNull;
    if (follow && newest != null) unawaited(_select(newest, manual: false));
  }

  Widget _presetSwitch(Photo photo, Recipe recipe) {
    final id = recipe.data['presetId'] as String? ?? '';
    final name = recipe.data['presetName'] as String? ?? '';
    final strength = (recipe.data['strength'] as num?)?.toInt() ?? 0;
    final automatic = _autoPreset;
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
          child: Material(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
            child: SwitchListTile(
              key: const Key('workbench-auto-preset'),
              value: automatic != null,
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10),
              title: const Text('新照片自动套用'),
              subtitle: Text(
                automatic != null
                    ? '${automatic.name} · ${automatic.strength}%'
                    : id.isEmpty || strength <= 0
                    ? '先给当前照片选择一个预设'
                    : '后续照片使用「${name.isEmpty ? '当前预设' : name}」',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onChanged: automatic == null && (id.isEmpty || strength <= 0)
                  ? null
                  : (enabled) => setState(() {
                      _autoPreset = enabled
                          ? CameraWorkbenchPreset(
                              sourcePath: photo.path,
                              id: id,
                              name: name.isEmpty ? '当前预设' : name,
                              strength: strength,
                            )
                          : null;
                      _presetError = null;
                    }),
            ),
          ),
        );
      },
    );
  }

  WorkbenchColors get _colors => WorkbenchColors(Theme.of(context).brightness);

  Widget _status() => AnimatedBuilder(
    animation: widget.live,
    builder: (context, _) {
      final live = widget.live;
      final ours = _matchingReception;
      final transferring =
          ours && live.active && live.phase == CameraLivePhase.receiving;
      final fraction = transferring && live.total > 0
          ? (live.received / live.total).clamp(0.0, 1.0)
          : null;
      final blocked =
          ours && live.active && live.phase == CameraLivePhase.blocked;
      final busy =
          _changingReception ||
          live.phase == CameraLivePhase.stopping ||
          live.phase == CameraLivePhase.starting;
      final message = _receiveError ?? (ours ? live.error : null);
      final connect = _needsConnection || (ours && live.transportRetired);
      final String status, label;
      VoidCallback? action;
      if (live.active && !ours) {
        status = '其他项目接收中';
        label = '开始接收';
      } else if (busy) {
        status = live.phase == CameraLivePhase.stopping ? '正在停止' : '正在准备';
        label = status;
      } else if (blocked) {
        status = '接收需确认';
        label = '重新核对';
        action = live.retry;
      } else if (live.active) {
        status = switch (live.phase) {
          CameraLivePhase.receiving =>
            fraction == null ? '正在接收' : '接收 ${(fraction * 100).floor()}%',
          CameraLivePhase.importing => '正在保存',
          CameraLivePhase.processing => '正在套用',
          CameraLivePhase.paused => '接收已暂停',
          _ => '正在接收',
        };
        label = '停止接收';
        action = () => live.stop();
      } else {
        status = connect ? '未连接' : '未接收';
        label = connect
            ? '连接相机'
            : message == null
            ? '开始接收'
            : '重试接收';
        if (!connect || widget.onConnect != null) {
          action = () => _startReceiving(interactive: true);
        }
      }

      final colors = _colors;
      final tint = live.active && ours && !blocked
          ? colors.ready
          : colors.muted;
      return Semantics(
        container: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (MediaQuery.sizeOf(context).width >= 650 &&
                _cameraModel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    [
                      _cameraModel,
                      if (_cameraTransport == 'usb') 'USB',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.muted, fontSize: 11),
                  ),
                ),
              ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 105),
              child: Semantics(
                liveRegion: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.circle, color: tint, size: 6),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: tint, fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                    if (ours && (live.completed > 0 || transferring))
                      Text(
                        '已收 ${live.completed} 个文件',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.muted, fontSize: 10),
                      ),
                    if (transferring)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: SizedBox(
                          width: 64,
                          child: LinearProgressIndicator(
                            key: const Key('workbench-receive-progress'),
                            value: fraction,
                            minHeight: 2,
                            color: colors.accent,
                            backgroundColor: colors.line,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              key: const Key('workbench-receive-action'),
              onPressed: _loaded ? action : null,
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.ink,
                side: BorderSide(color: colors.line),
                minimumSize: const Size(42, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                textStyle: const TextStyle(fontSize: 11),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: Text(label, maxLines: 1),
            ),
            if ((message != null || blocked) && !busy)
              IconButton(
                tooltip: '接收详情',
                visualDensity: VisualDensity.compact,
                onPressed: () => _receptionDetails(message, blocked),
                icon: Icon(
                  Icons.info_outline_rounded,
                  color: colors.accent,
                  size: 18,
                ),
              ),
          ],
        ),
      );
    },
  );

  Future<void> _receptionDetails(String? message, bool blocked) =>
      showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('接收详情'),
          content: Text(message ?? widget.live.title),
          actions: [
            if (blocked)
              TextButton(
                onPressed: () {
                  Navigator.pop(dialog);
                  unawaited(widget.live.stop());
                },
                child: const Text('停止接收'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭'),
            ),
          ],
        ),
      );

  Widget _filmstrip() => _WorkbenchFilmstrip(
    colors: _colors,
    position: _filmstripPosition,
    revealNewest: _revealNewest,
    photos: _visiblePhotos,
    format: _format,
    selected: _selected?.path,
    starred: widget.state.starredPhotos,
    switching: _switching,
    readError: _readError,
    presetError: _presetError,
    thumbnail: _thumbnail,
    onSelect: (photo) => unawaited(_select(photo, manual: true)),
    onFormat: (format) => unawaited(_selectFormat(format)),
    onReload: _reading ? null : () => unawaited(_refresh()),
    onDismissError: () => setState(() => _presetError = null),
  );

  String get _photoPosition {
    final index = _visiblePhotos.indexWhere(
      (item) => item.path == _selected?.path,
    );
    if (index < 0) return '';
    return '${(index + 1).toString().padLeft(2, '0')} / '
        '${_visiblePhotos.length.toString().padLeft(2, '0')}';
  }

  Future<void> _exportStarred() async {
    if (!_current) return;
    final marked = _photos
        .where((photo) => widget.state.starredPhotos.contains(photo.starKey))
        .toList();
    if (marked.isEmpty) {
      report(context, '这个项目还没有加星照片。');
      return;
    }
    await hueRootPage<void>(
      context,
      MaterialPageRoute(
        builder: (_) => BatchExportPage(
          state: widget.state,
          rows: [
            for (final photo in marked)
              {
                'id': photo.path,
                'name': photo.name,
                'raw': photo.info['raw'] == true,
              },
          ],
          phone: false,
          currentEffects: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => WorkbenchImmersive(child: _body());

  Widget _emptyProject() => ListenableBuilder(
    listenable: widget.live,
    builder: (context, _) {
      if (_reading) return const CircularProgressIndicator();
      final error = _readError;
      final receiving = _matchingReception && widget.live.active;
      final missingOriginals = _paths.isNotEmpty;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            error ??
                (missingOriginals
                    ? _photos.isEmpty
                          ? '应用相册中找不到这个项目的原片'
                          : '还没有 ${_format.label} 照片'
                    : receiving
                    ? '相机拍摄后，照片会自动出现在这里。'
                    : '这个项目还没有照片'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: workbenchMonitorText, fontSize: 15),
          ),
          if (error == null && !receiving) ...[
            const SizedBox(height: 8),
            Text(
              missingOriginals && _photos.isNotEmpty
                  ? '可在胶卷中切换照片格式。'
                  : missingOriginals
                  ? '连接相机后，可继续在此项目接收新照片。'
                  : widget.live.active
                  ? '另一个拍摄项目正在接收照片。'
                  : '连接相机并开始接收后，新拍照片会出现在这里。',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: workbenchMonitorMuted,
                fontSize: 13,
              ),
            ),
          ],
        ],
      );
    },
  );

  Widget _body() {
    if (_selected case final photo?) {
      return EditorPage(
        key: ValueKey(photo.path),
        state: widget.state,
        photo: photo,
        workbench: EditorWorkbenchChrome(
          projectName: _projectName,
          filmstrip: _filmstrip(),
          controller: _editor,
          onEditing: _holdCurrent,
          initialPreview: _thumbnail(photo),
          autoPresetControl: (recipe) => _presetSwitch(photo, recipe),
          reception: _status(),
          follow: _follow,
          onFollow: _switching ? null : () => _setFollow(!_follow),
          position: _photoPosition,
          onStarredExport:
              _photos.any(
                (image) => widget.state.starredPhotos.contains(image.starKey),
              )
              ? _exportStarred
              : null,
        ),
      );
    }
    final colors = _colors;
    return Scaffold(
      backgroundColor: colors.surface,
      body: CameraWorkbenchLayout(
        colors: colors,
        header: WorkbenchProjectHeader(
          colors: colors,
          projectName: _current ? _projectName : '',
          reception: _current ? _status() : null,
          onBack: () => Navigator.maybePop(context),
        ),
        viewer: ColoredBox(
          key: const Key('workbench-viewer'),
          color: workbenchMonitor,
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: _current
                  ? _emptyProject()
                  : const Text(
                      '账号已改变，请重新打开拍摄项目。',
                      style: TextStyle(color: workbenchMonitorText),
                    ),
            ),
          ),
        ),
        filmstrip: _current ? _filmstrip() : const SizedBox.shrink(),
        footer: WorkbenchDock(colors: colors, follow: _follow),
      ),
    );
  }
}

// The editor is keyed by photo. Each filmstrip has its own controller but
// remembers the scroll position of each orientation in the parent route.
class _FilmstripPosition {
  ScrollController? active;
  final offsets = <Axis, double>{};
  int revealedNewest = 0;

  void remember() {
    if (active case final controller? when controller.hasClients) {
      final position = controller.position;
      if (position.hasPixels) offsets[position.axis] = position.pixels;
    }
  }
}

class _WorkbenchFilmstrip extends StatefulWidget {
  const _WorkbenchFilmstrip({
    required this.colors,
    required this.position,
    required this.revealNewest,
    required this.photos,
    required this.format,
    required this.selected,
    required this.starred,
    required this.switching,
    required this.readError,
    required this.presetError,
    required this.thumbnail,
    required this.onSelect,
    required this.onFormat,
    required this.onReload,
    required this.onDismissError,
  });

  final WorkbenchColors colors;
  final _FilmstripPosition position;
  final int revealNewest;
  final List<Photo> photos;
  final _WorkbenchFormat format;
  final Set<String> starred;
  final String? selected, readError, presetError;
  final bool switching;
  final Future<ImageProvider?> Function(Photo) thumbnail;
  final ValueChanged<Photo> onSelect;
  final ValueChanged<_WorkbenchFormat> onFormat;
  final VoidCallback? onReload;
  final VoidCallback onDismissError;

  @override
  State<_WorkbenchFilmstrip> createState() => _WorkbenchFilmstripState();
}

class _WorkbenchFilmstripState extends State<_WorkbenchFilmstrip> {
  static const _wideExtent = 71.0, _portraitExtent = 80.0;
  ScrollController? _scroll;
  Axis? _axis;
  bool _revealPending = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final axis = MediaQuery.orientationOf(context) == Orientation.landscape
        ? Axis.vertical
        : Axis.horizontal;
    if (axis == _axis) return;
    final old = _scroll;
    _axis = axis;
    final position = widget.position;
    position.remember();
    final next = ScrollController(
      initialScrollOffset: position.offsets[axis] ?? 0,
      keepScrollOffset: false,
    );
    next.addListener(() {
      if (next.hasClients && identical(position.active, next)) {
        position.offsets[axis] = next.position.pixels;
      }
    });
    position.active = _scroll = next;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _revealSelected();
  }

  @override
  void didUpdateWidget(_WorkbenchFilmstrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revealNewest != oldWidget.revealNewest ||
        widget.selected != oldWidget.selected) {
      _revealSelected();
    }
  }

  void _revealSelected() {
    if (_revealPending) return;
    _revealPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealPending = false;
      final scroll = _scroll;
      if (!mounted ||
          scroll == null ||
          !scroll.hasClients ||
          !identical(widget.position.active, scroll) ||
          !scroll.position.hasContentDimensions) {
        return;
      }
      final index = widget.photos.indexWhere(
        (photo) => photo.path == widget.selected,
      );
      if (index < 0) return;
      final position = scroll.position;
      final newest = widget.position.revealedNewest != widget.revealNewest;
      widget.position.revealedNewest = widget.revealNewest;
      final extent = _axis == Axis.vertical ? _wideExtent : _portraitExtent;
      final start = index * extent;
      final end = start + extent + 8;
      final target = newest && index == widget.photos.length - 1
          ? position.maxScrollExtent
          : start < position.pixels
          ? start
          : end > position.pixels + position.viewportDimension
          ? end - position.viewportDimension
          : position.pixels;
      final offset = target.clamp(0.0, position.maxScrollExtent).toDouble();
      if ((offset - position.pixels).abs() >= .5) scroll.jumpTo(offset);
    });
  }

  @override
  void dispose() {
    final scroll = _scroll;
    if (identical(widget.position.active, scroll)) {
      widget.position.remember();
      widget.position.active = null;
    }
    scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final side = _axis == Axis.vertical;
    final colors = widget.colors;
    final format = Row(
      mainAxisSize: side ? MainAxisSize.max : MainAxisSize.min,
      children: [
        for (final format in _WorkbenchFormat.values)
          if (side)
            Expanded(child: _formatButton(format, colors))
          else
            _formatButton(format, colors),
      ],
    );
    final count = Text(
      '胶卷 · ${widget.photos.length} 张',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: colors.muted, fontSize: 11),
    );
    final error = widget.readError ?? widget.presetError;
    return Material(
      color: colors.film,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: side
              ? Border(right: BorderSide(color: colors.line))
              : Border(top: BorderSide(color: colors.line)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              child: side
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(2, 6, 0, 0),
                          child: count,
                        ),
                        format,
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: count),
                        if (error != null) _errorAction(error, colors),
                        format,
                      ],
                    ),
            ),
            if (side && error != null) _errorAction(error, colors),
            Expanded(
              child: ListView.builder(
                key: const Key('workbench-filmstrip'),
                controller: _scroll,
                padding: side
                    ? const EdgeInsets.fromLTRB(5, 3, 5, 3)
                    : const EdgeInsets.fromLTRB(5, 0, 5, 3),
                itemExtent: side ? _wideExtent : _portraitExtent,
                scrollDirection: side ? Axis.vertical : Axis.horizontal,
                itemCount: widget.photos.length,
                itemBuilder: (_, index) =>
                    _thumbnail(widget.photos[index], colors, side),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _formatButton(_WorkbenchFormat format, WorkbenchColors colors) {
    final selected = widget.format == format;
    return Semantics(
      selected: selected,
      child: TextButton(
        key: ValueKey('workbench-format-${format.name}'),
        onPressed: widget.switching ? null : () => widget.onFormat(format),
        style: TextButton.styleFrom(
          foregroundColor: selected ? colors.accent : colors.muted,
          backgroundColor: selected ? colors.selection : Colors.transparent,
          textStyle: const TextStyle(fontSize: 10),
          minimumSize: const Size(32, 24),
          padding: const EdgeInsets.symmetric(horizontal: 1),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          visualDensity: VisualDensity.compact,
        ),
        child: Text(format.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _thumbnail(Photo photo, WorkbenchColors colors, bool side) {
    final selected = widget.selected == photo.path;
    final starred = widget.starred.contains(photo.starKey);
    final filename = photo.name;
    final dot = filename.lastIndexOf('.');
    final stem = dot <= 0 ? filename : filename.substring(0, dot);
    final caption = stem.startsWith('DSC_') ? stem.substring(4) : stem;
    return Padding(
      padding: EdgeInsets.only(right: side ? 0 : 5, bottom: side ? 4 : 0),
      child: Semantics(
        key: ValueKey('workbench-shot-${photo.path}'),
        button: true,
        selected: selected,
        label: starred ? '$filename，已加星' : filename,
        child: InkWell(
          onTap: widget.switching ? null : () => widget.onSelect(photo),
          borderRadius: BorderRadius.circular(6),
          child: Ink(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: selected ? colors.selection : colors.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: selected ? colors.accent : colors.line,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Column(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: FutureBuilder<ImageProvider?>(
                      future: widget.thumbnail(photo),
                      builder: (context, snapshot) {
                        final placeholder = Center(
                          child: Icon(
                            Icons.photo_outlined,
                            color: colors.muted,
                            size: 17,
                          ),
                        );
                        return snapshot.data == null
                            ? placeholder
                            : Image(
                                image: snapshot.data!,
                                width: double.infinity,
                                fit: BoxFit.cover,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) => placeholder,
                              );
                      },
                    ),
                  ),
                ),
                ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            caption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.ink,
                              fontSize: 10,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                        if (starred)
                          Icon(
                            Icons.star_rounded,
                            size: 12,
                            color: colors.accent,
                          ),
                      ],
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

  Widget _errorAction(String error, WorkbenchColors colors) => IconButton(
    visualDensity: VisualDensity.compact,
    tooltip: error,
    onPressed: widget.readError != null
        ? widget.onReload
        : widget.onDismissError,
    icon: Icon(
      widget.readError != null ? Icons.refresh : Icons.info_outline,
      size: 16,
      color: colors.accent,
    ),
  );
}
