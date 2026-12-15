import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'album_batch.dart';
import 'activation_access.dart';
import 'camera_live.dart';
import 'camera_workbench_layout.dart';
import 'camera_workbench_preset.dart';
import 'client_pick_guard.dart';
import 'client_pick_lock.dart';
import 'client_pick_store.dart';
import 'client_pick_workspace.dart';
import 'domain.dart';
import 'editor.dart';
import 'photo_grid.dart';
import 'widgets.dart';
import 'workbench_immersive.dart';
import 'capture_plans.dart';
import 'capture_first_look.dart';
import 'capture_workbench_delivery.dart';

enum _WorkbenchFormat {
  jpeg('JPEG'),
  raw('RAW');

  const _WorkbenchFormat(this.label);
  final String label;

  bool matches(Photo photo) => (photo.info['raw'] == true) == (this == raw);
}

enum _WorkbenchScope {
  all('全部', Icons.grid_view_rounded),
  starred('星标', Icons.star_rounded),
  confirmed('客户已确认', Icons.check_circle_outline_rounded),
  picked('客户已选', Icons.favorite_outline_rounded),
  pending('客户待定', Icons.bookmark_outline_rounded);

  const _WorkbenchScope(this.label, this.icon);
  final String label;
  final IconData icon;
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
  final _counts = <_WorkbenchScope, int>{};
  late final _pickStore = ClientPickStore(
    root: widget.state.core.root,
    owner: _owner,
    projectId: widget.projectId,
    isCurrent: () => _current,
  );
  ClientPickRecord _picks = const ClientPickRecord();
  ClientPickLock? _clientLock;
  ClientPickGuard? _clientGuard;
  DialogRoute<ClientPickLock>? _setup;
  Future<bool>? _pickLoad;
  _WorkbenchFormat? _selectedFormat;
  _WorkbenchFormat get _format => _selectedFormat ?? _WorkbenchFormat.jpeg;
  _WorkbenchScope _scope = _WorkbenchScope.all;
  Photo? _selected;
  (int, String?)? _lastReceipt;
  CameraWorkbenchPreset? _autoPreset;
  late String _projectName = widget.initialProjectName.trim();
  String? _readError, _presetError, _receiveError;
  bool _changingReception = false, _needsConnection = false;
  bool _follow = true, _reading = false, _reload = false, _switching = false;
  bool _reconcileAfterSwitch = false;
  String _cameraModel = '', _cameraTransport = '';
  Json _cameraStatus = const {};
  CameraLiveFormat? _receiveFormat;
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
    _pickLoad = _loadPicks();
    unawaited(_openProject());
  }

  Future<bool> _loadPicks() async {
    try {
      final data = await _pickStore.read();
      if (!_current) return false;
      setState(() {
        _picks = data;
        _filterPhotos();
      });
      return true;
    } catch (_) {
      // A read failure must not turn an existing project into a blank ballot.
      return false;
    }
  }

  Future<void> _handoff() async {
    if (!_current ||
        _switching ||
        _changingReception ||
        !_loaded ||
        _clientLock != null ||
        !requireActiveAccess(context, widget.state)) {
      return;
    }
    setState(() => _switching = true);
    try {
      if (!await _pickLoad! && _current) {
        _pickLoad = _loadPicks();
        if (!await _pickLoad!) {
          if (mounted && _current) report(context, '无法读取本地选片记录，请稍后重试。');
          return;
        }
      }
      if (!mounted || !_canStart || _changingReception) return;
      final confirmed = _picks.confirmed;
      final colors = _colors;
      final route = DialogRoute<ClientPickLock>(
        context: context,
        builder: (dialog) => ClientPickKeypad(
          colors: colors,
          projectName: _projectName,
          savedCount: _photos
              .where(
                (p) =>
                    confirmed?.contains(p.starKey) ??
                    _picks.marks[p.starKey] == ClientMark.picked,
              )
              .length,
          hasConfirmed: confirmed != null,
          onCancel: () => Navigator.pop(dialog),
          onSuccess: (lock) => Navigator.pop(dialog, lock),
        ),
      );
      _clientGuard = ClientPickGuard.of(widget.state)..enter();
      _setup = route;
      final lock = await Navigator.of(context).push(route);
      _setup = null;
      if (lock == null || !_current) return;
      await route.completed;
      if (!mounted || !_canStart || !widget.state.core.businessEnabled) return;
      if (!await _editor.beforeSwitch()) {
        if (mounted && _current) report(context, '请先完成当前编辑，再进入客户选片。');
        return;
      }
      if (!_canStart || !widget.state.core.businessEnabled) return;
      _filmstripPosition.remember();
      setState(() {
        _follow = false;
        _clientLock = lock;
      });
    } finally {
      if (_clientLock == null) _releaseGuard();
      _finishSwitch();
    }
  }

  void _releaseGuard() {
    final guard = _clientGuard;
    _clientGuard = null;
    guard?.leave();
  }

  void _handBack(ClientPickRecord data) {
    if (!_current) return;
    setState(() {
      _clientLock = null;
      _picks = data;
      _scope = _WorkbenchScope.all;
      for (final scope in [
        _WorkbenchScope.confirmed,
        _WorkbenchScope.picked,
        _WorkbenchScope.pending,
      ]) {
        final matches = _photos.where((p) => _inScope(p, scope));
        if (matches.isEmpty) continue;
        _scope = scope;
        if (!matches.any(_format.matches)) {
          _selectedFormat = _WorkbenchFormat.jpeg.matches(matches.first)
              ? _WorkbenchFormat.jpeg
              : _WorkbenchFormat.raw;
        }
        break;
      }
      _filterPhotos();
      if (_selected == null || _selectedOutsideScope) {
        _selected = _visiblePhotos.lastOrNull;
      }
    });
    _releaseGuard();
    if (_scope == _WorkbenchScope.confirmed) {
      final confirmed = _photos.where((p) => _inScope(p, _scope)).toList();
      final raw = confirmed.where(_WorkbenchFormat.raw.matches).length;
      if (raw > 0 && raw < confirmed.length) {
        report(
          context,
          '客户已确认 ${confirmed.length} 张，JPEG ${confirmed.length - raw} 张、RAW $raw 张，可切换格式查看。',
        );
      }
    }
  }

  Future<void> _openProject() async {
    final live = widget.live;
    if (_matchingReception && live.receivingCameraQueue) {
      try {
        if (!await live.stopAfterCurrentFile(
          expectedOwner: _owner,
          expectedProjectId: widget.projectId,
        )) {
          return;
        }
      } catch (error) {
        if (!_current || !_matchingReception) return;
        await live.stop();
        if (_current) setState(() => _receiveError = '$error');
      }
    }
    if (!_current) return;
    final preference = await live.loadWorkbenchReceiveFormat();
    if (!_current) return;
    setState(() => _receiveFormat = preference);
    await _refresh();
    if (!_current) return;
    if (widget.autoStart && !live.active) {
      await _startReceiving(interactive: false);
    } else {
      try {
        final status = await widget.state.core.call('camera.status');
        if (_current) _updateCameraStatus(status);
      } catch (_) {
        // The project can still be browsed when the camera is unavailable.
      }
    }
  }

  bool get _canStart =>
      _current && _loaded && ModalRoute.of(context)?.isCurrent != false;

  bool _hasSession(Json status) =>
      status['connected'] == true &&
      status['session'] is String &&
      (status['session'] as String).trim().isNotEmpty;

  void _updateCameraStatus(Json status) => setState(() {
    _cameraStatus = status;
    _cameraModel = status['model'] as String? ?? '';
    _cameraTransport = status['transport'] as String? ?? '';
    _needsConnection = !_hasSession(status);
  });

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
        _updateCameraStatus(status);
        final connect = widget.onConnect;
        if (!interactive || connect == null || !await connect()) return;
        if (!_canStart || live.active) return;
        status = await widget.state.core.call('camera.status');
        if (!_canStart || live.active) return;
      }
      _updateCameraStatus(status);
      if (!_hasSession(status)) return;
      await live.startForWorkbench(
        widget.projectId,
        _projectName,
        receiveFormat: _receiveFormat,
      );
    } catch (failure) {
      if (_current) setState(() => _receiveError = '$failure');
    } finally {
      if (_current) setState(() => _changingReception = false);
    }
  }

  Future<void> _restoreNewPhotoReception(CameraLiveQueueIssue issue) async {
    final live = widget.live;
    if (!_canStart || !_matchingReception || _changingReception) return;
    setState(() => _changingReception = true);
    var restart = false;
    try {
      if (!await live.stopForCameraQueue(issue) || !mounted || !_current) {
        return;
      }
      final storageNeedsChecking =
          issue.reason == CameraLiveQueueBlock.unknownStorage;
      restart =
          await hueDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('继续接收新照片'),
              scrollable: true,
              content: Text(
                '${storageNeedsChecking ? '请先确认机身能读取存储卡。' : '相机会先发送之前标记的照片。'}'
                '请在机身打开「设定菜单 → 连接到PC → 选项」，选「取消全部选择？」，并确认「自动发送」已开启。照片会保留在存储卡里。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('稍后'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('已处理，继续接收'),
                ),
              ],
            ),
          ) ??
          false;
    } catch (error) {
      if (_current) setState(() => _receiveError = '$error');
    } finally {
      if (_current) setState(() => _changingReception = false);
    }
    if (restart && _canStart) await _startReceiving(interactive: true);
  }

  @override
  void dispose() {
    _releaseGuard();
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
      _releaseGuard();
      final route = _setup;
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
      setState(() {
        _invalid = true;
        _clientLock = null;
        _picks = const ClientPickRecord();
        _photos = [];
        _visiblePhotos = [];
        _thumbnails.clear();
        _selected = null;
        _autoPreset = null;
      });
      return;
    }
    final photosChanged = !identical(_library, widget.state.photos);
    final starsChanged = !identical(_stars, widget.state.starredPhotos);
    if (!photosChanged && !starsChanged) return;
    setState(() {
      _stars = widget.state.starredPhotos;
      _library = widget.state.photos;
      if (photosChanged) {
        _indexPhotos();
      } else {
        _filterPhotos();
        _selected ??= _visiblePhotos.lastOrNull;
      }
    });
    _reconcileStarSelection();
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
    final visible = <Photo>[];
    _counts.clear();
    for (final photo in _photos.where(_format.matches)) {
      final id = photo.starKey;
      for (final scope in _WorkbenchScope.values) {
        if (!_idInScope(id, scope)) continue;
        _counts[scope] = (_counts[scope] ?? 0) + 1;
        if (scope == _scope) visible.add(photo);
      }
    }
    _visiblePhotos = visible;
  }

  bool _idInScope(String id, _WorkbenchScope scope) => switch (scope) {
    _WorkbenchScope.all => true,
    _WorkbenchScope.starred => _stars.contains(id),
    _WorkbenchScope.confirmed => _picks.confirmed?.contains(id) ?? false,
    _WorkbenchScope.picked => _picks.marks[id] == ClientMark.picked,
    _WorkbenchScope.pending => _picks.marks[id] == ClientMark.pending,
  };

  bool _inScope(Photo photo, _WorkbenchScope scope) =>
      _idInScope(photo.starKey, scope);
  bool _matchesScope(Photo photo, _WorkbenchScope scope) =>
      _format.matches(photo) && _inScope(photo, scope);

  bool get _selectedOutsideScope =>
      _selected != null && !_matchesScope(_selected!, _scope);

  void _reconcileStarSelection() {
    if (_scope == _WorkbenchScope.all || !_selectedOutsideScope) return;
    if (_switching) {
      _reconcileAfterSwitch = true;
    } else {
      unawaited(_selectScope(_scope));
    }
  }

  void _finishSwitch() {
    if (!_current) return;
    setState(() => _switching = false);
    if (_reconcileAfterSwitch) {
      _reconcileAfterSwitch = false;
      _reconcileStarSelection();
    }
  }

  Future<void> _selectScope(_WorkbenchScope scope) async {
    if (!_current || _switching || scope == _scope && !_selectedOutsideScope) {
      return;
    }
    _filmstripPosition.remember();
    void applyScope() {
      _scope = scope;
      _filterPhotos();
      if (_selected == null || _selectedOutsideScope) {
        _selected = _visiblePhotos.lastOrNull;
      }
    }

    if (_selected == null || _matchesScope(_selected!, scope)) {
      setState(applyScope);
      return;
    }
    setState(() => _switching = true);
    try {
      if (await _editor.beforeSwitch() && _current) setState(applyScope);
    } finally {
      _finishSwitch();
    }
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
      _finishSwitch();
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
        if (_loaded &&
            preset != null &&
            await activeCapturePlan(
                  widget.state,
                  projectId: widget.projectId,
                ) ==
                null &&
            _current) {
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
      _finishSwitch();
    }
  }

  void _holdCurrent() {
    if (_current && _follow) setState(() => _follow = false);
  }

  Future<void> _firstLook(Photo photo) async {
    if (!_current || _selected?.path != photo.path) return;
    _holdCurrent();
    if (!requireActiveAccess(context, widget.state)) return;
    await openCaptureFirstLook(
      context,
      widget.state,
      photo,
      projectId: widget.projectId,
    );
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

  String _receiveFormatLabel(CameraLiveFormat format) => switch (format) {
    CameraLiveFormat.jpeg => '仅 JPEG',
    CameraLiveFormat.raw => '仅 RAW',
    CameraLiveFormat.mixed => 'JPEG + RAW',
  };

  Future<void> _selectReceiveFormat(CameraLiveFormat format) async {
    final live = widget.live;
    if (!_canStart ||
        _changingReception ||
        live.active ||
        live.working ||
        !live.workbenchReceiveFormats(_cameraStatus).contains(format)) {
      return;
    }
    setState(() => _changingReception = true);
    try {
      await live.saveWorkbenchReceiveFormat(format);
      if (_current) {
        setState(() {
          _receiveFormat = format;
          _receiveError = null;
        });
      }
    } catch (_) {
      if (mounted && _current) report(context, '接收格式未能保存，请重试。');
    } finally {
      if (_current) setState(() => _changingReception = false);
    }
  }

  Widget? _receiveFormatControl(WorkbenchColors colors, {required bool busy}) {
    final live = widget.live;
    if (!_loaded || live.active && !_matchingReception) return null;
    final compact = MediaQuery.sizeOf(context).width < 460;
    final followsCamera =
        _hasSession(_cameraStatus) && _cameraStatus['nikonSendQueue'] == true;
    final choices = live.workbenchReceiveFormats(_cameraStatus);
    if (!followsCamera && choices.isEmpty) return null;
    final format = live.active
        ? live.receptionFormat
        : _receiveFormat ?? live.selectedFormat;
    final formatName = _receiveFormatLabel(format);
    final canChoose =
        !followsCamera &&
        (choices.length > 1 || !choices.contains(format)) &&
        !busy &&
        !live.active &&
        !live.working;
    final compactLabel = followsCamera
        ? '机身'
        : switch (format) {
            CameraLiveFormat.jpeg => 'JPEG',
            CameraLiveFormat.raw => 'RAW',
            CameraLiveFormat.mixed => 'RAW+JPG',
          };
    final caption = followsCamera ? '按机身发送' : '接收 ${format.label}';
    final chip = Container(
      height: 32,
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 7),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.film,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: compact ? 64 : 128),
            child: Text(
              compact ? compactLabel : caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.ink, fontSize: compact ? 9 : 11),
            ),
          ),
          if (canChoose)
            Icon(Icons.expand_more_rounded, color: colors.muted, size: 14),
        ],
      ),
    );
    if (followsCamera) {
      return Tooltip(
        key: const Key('workbench-receive-format-camera'),
        message: '按机身发送',
        child: chip,
      );
    }
    return PopupMenuButton<CameraLiveFormat>(
      key: const Key('workbench-receive-format'),
      tooltip: live.active && !canChoose ? '接收 $formatName，停止接收后可更改' : caption,
      enabled: canChoose,
      initialValue: format,
      color: colors.surface,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colors.line),
      ),
      onSelected: (value) => unawaited(_selectReceiveFormat(value)),
      itemBuilder: (_) => [
        for (final choice in choices)
          CheckedPopupMenuItem(
            key: ValueKey('workbench-receive-format-${choice.name}'),
            value: choice,
            checked: format == choice,
            child: Text(_receiveFormatLabel(choice)),
          ),
      ],
      child: chip,
    );
  }

  Widget _status() => MediaQuery.withClampedTextScaling(
    maxScaleFactor: MediaQuery.sizeOf(context).width < 460 ? 1.3 : 1.6,
    child: AnimatedBuilder(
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
        final issue = blocked ? live.cameraQueueIssue : null;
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
        } else if (issue != null) {
          status = issue.reason == CameraLiveQueueBlock.oldPhoto
              ? '旧发送标记待清除'
              : '存储卡待确认';
          label = '恢复接收';
          if (!live.working) {
            action = () => unawaited(_restoreNewPhotoReception(issue));
          }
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
        final formatControl = _receiveFormatControl(colors, busy: busy);
        final width = MediaQuery.sizeOf(context).width;
        final tint = live.active && ours && !blocked
            ? colors.ready
            : colors.muted;
        return Semantics(
          container: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: '客户选片',
                child: TextButton(
                  key: const Key('workbench-client-picks'),
                  onPressed: _loaded && !_switching && !_changingReception
                      ? _handoff
                      : null,
                  style: TextButton.styleFrom(
                    foregroundColor: colors.accent,
                    minimumSize: const Size(36, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.favorite_border_rounded, size: 18),
                      if (width >= 680)
                        const Text(' 客户选片', style: TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
              ),
              if (width >= 650 && _cameraModel.isNotEmpty)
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
                constraints: BoxConstraints(maxWidth: width < 400 ? 61 : 105),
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
              if (formatControl != null) ...[
                formatControl,
                const SizedBox(width: 4),
              ],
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
              if (issue == null && (message != null || blocked) && !busy)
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
    ),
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
    scope: _scope,
    counts: Map.of(_counts),
    hasPicks: _picks.marks.isNotEmpty || _picks.confirmed != null,
    selected: _selected?.path,
    starred: _stars,
    switching: _switching,
    readError: _readError,
    presetError: _presetError,
    thumbnail: _thumbnail,
    onSelect: (photo) => unawaited(_select(photo, manual: true)),
    onFormat: (format) => unawaited(_selectFormat(format)),
    onScope: (scope) => unawaited(_selectScope(scope)),
    onReload: _reading ? null : () => unawaited(_refresh()),
    onDismissError: () => setState(() => _presetError = null),
  );

  String get _photoPosition {
    final index = _visiblePhotos.indexWhere(
      (item) => item.path == _selected?.path,
    );
    if (index < 0) return '';
    return '${index + 1} / ${_visiblePhotos.length}';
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
      final filtered = _scope != _WorkbenchScope.all;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            error ??
                (filtered
                    ? '还没有${_scope.label}照片'
                    : missingOriginals
                    ? _photos.isEmpty
                          ? '应用相册中找不到这个项目的原片'
                          : '还没有 ${_format.label} 照片'
                    : receiving
                    ? '相机拍摄后，照片会自动出现在这里。'
                    : '这个项目还没有照片'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: workbenchMonitorText, fontSize: 15),
          ),
          if (error == null && filtered) ...[
            const SizedBox(height: 8),
            const Text(
              '点胶卷的「筛选」可查看全部照片。',
              textAlign: TextAlign.center,
              style: TextStyle(color: workbenchMonitorMuted, fontSize: 13),
            ),
          ] else if (error == null && !receiving) ...[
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
          if (error == null && _paths.isEmpty)
            TextButton.icon(
              onPressed: () {
                if (!_current || !requireActiveAccess(context, widget.state)) {
                  return;
                }
                Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CapturePlansPage(state: widget.state),
                  ),
                );
              },
              icon: const Icon(Icons.tune_rounded, size: 16),
              label: const Text('设置拍摄方案'),
              style: TextButton.styleFrom(
                foregroundColor: workbenchMonitorText,
              ),
            ),
        ],
      );
    },
  );

  Widget _body() {
    if (_current && _clientLock != null) {
      return ClientPickWorkspace(
        state: widget.state,
        live: widget.live,
        projectId: widget.projectId,
        name: _projectName,
        camera: [
          _cameraModel,
          if (_cameraTransport == 'usb') 'USB',
        ].where((s) => s.isNotEmpty).join(' · '),
        photos: _photos,
        lock: _clientLock!,
        initial: _picks,
        store: _pickStore,
        readError: _readError,
        retry: _refresh,
        onLeave: _handBack,
      );
    }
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
          onFirstLook: _WorkbenchFormat.jpeg.matches(photo)
              ? () => _firstLook(photo)
              : null,
          delivery: CaptureWorkbenchDelivery(
            state: widget.state,
            photo: photo,
            projectId: widget.projectId,
            onHold: _holdCurrent,
            isCurrent: () => _current && _selected?.path == photo.path,
          ),
          follow: _follow,
          onFollow: _switching ? null : () => _setFollow(!_follow),
          position: _photoPosition,
          portraitBatchPhotos: () => List.of(_photos),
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
  _WorkbenchScope activeScope = _WorkbenchScope.all;
  final offsets = <(Axis, _WorkbenchScope), double>{};
  int revealedNewest = 0;

  void remember() {
    if (active case final controller? when controller.hasClients) {
      final position = controller.position;
      if (position.hasPixels) {
        offsets[(position.axis, activeScope)] = position.pixels;
      }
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
    required this.scope,
    required this.counts,
    required this.hasPicks,
    required this.selected,
    required this.starred,
    required this.switching,
    required this.readError,
    required this.presetError,
    required this.thumbnail,
    required this.onSelect,
    required this.onFormat,
    required this.onScope,
    required this.onReload,
    required this.onDismissError,
  });

  final WorkbenchColors colors;
  final _FilmstripPosition position;
  final int revealNewest;
  final List<Photo> photos;
  final _WorkbenchFormat format;
  final _WorkbenchScope scope;
  final Map<_WorkbenchScope, int> counts;
  final bool hasPicks;
  final Set<String> starred;
  final String? selected, readError, presetError;
  final bool switching;
  final Future<ImageProvider?> Function(Photo) thumbnail;
  final ValueChanged<Photo> onSelect;
  final ValueChanged<_WorkbenchFormat> onFormat;
  final ValueChanged<_WorkbenchScope> onScope;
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
    if (axis != _axis) _configureScroll(axis);
  }

  void _configureScroll(Axis axis) {
    final old = _scroll;
    _axis = axis;
    final position = widget.position;
    position.remember();
    final key = (axis, widget.scope);
    final next = ScrollController(
      initialScrollOffset: position.offsets[key] ?? 0,
      keepScrollOffset: false,
    );
    next.addListener(() {
      if (next.hasClients && identical(position.active, next)) {
        position.offsets[key] = next.position.pixels;
      }
    });
    position.active = _scroll = next;
    position.activeScope = widget.scope;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _revealSelected();
  }

  @override
  void didUpdateWidget(_WorkbenchFilmstrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scope != oldWidget.scope && _axis != null) {
      _configureScroll(_axis!);
    } else if (widget.revealNewest != oldWidget.revealNewest ||
        widget.selected != oldWidget.selected ||
        widget.scope != _WorkbenchScope.all &&
            widget.photos.length != oldWidget.photos.length) {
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
    final size = MediaQuery.sizeOf(context);
    final filter = _filterButton(
      colors,
      compact:
          (side ? size.width * .15 < 96 : size.width < 350) ||
          MediaQuery.textScalerOf(context).scale(11) > 15,
    );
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
      '${widget.scope == _WorkbenchScope.all ? '胶卷' : widget.scope.label} · ${widget.photos.length} 张',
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
                        Row(
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(left: 2),
                                child: Text(
                                  widget.scope.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.ink,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),
                            filter,
                          ],
                        ),
                        format,
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: count),
                        if (error != null) _errorAction(error, colors),
                        format,
                        const SizedBox(width: 3),
                        filter,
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

  Widget _filterButton(WorkbenchColors colors, {required bool compact}) {
    final active = widget.scope != _WorkbenchScope.all;
    final tint = active ? colors.accent : colors.ink;
    return PopupMenuButton<_WorkbenchScope>(
      key: const Key('workbench-filmstrip-filter'),
      tooltip: '筛选',
      enabled: !widget.switching,
      initialValue: widget.scope,
      color: colors.surface,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colors.line),
      ),
      onSelected: widget.onScope,
      itemBuilder: (_) => [
        for (final scope in _WorkbenchScope.values)
          if (widget.hasPicks ||
              scope == _WorkbenchScope.all ||
              scope == _WorkbenchScope.starred)
            PopupMenuItem(
              key: ValueKey('workbench-filmstrip-filter-${scope.name}'),
              value: scope,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scope == widget.scope
                      ? colors.selection
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      Icon(scope.icon, size: 17, color: colors.accent),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          scope.label,
                          style: TextStyle(
                            color: scope == widget.scope
                                ? colors.accent
                                : colors.ink,
                          ),
                        ),
                      ),
                      Text(
                        '${widget.counts[scope] ?? 0} 张',
                        style: TextStyle(color: colors.muted, fontSize: 11),
                      ),
                      const SizedBox(width: 6),
                      if (scope == widget.scope)
                        Icon(
                          Icons.check_rounded,
                          color: colors.accent,
                          size: 16,
                        )
                      else
                        const SizedBox(width: 16),
                    ],
                  ),
                ),
              ),
            ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 28, minWidth: 32),
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 6),
        decoration: BoxDecoration(
          color: active ? colors.selection : colors.surface,
          border: Border.all(color: active ? colors.accent : colors.line),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.filter_alt_outlined, size: 14, color: tint),
            if (!compact) ...[
              const SizedBox(width: 3),
              Text('筛选', style: TextStyle(color: tint, fontSize: 11)),
            ],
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
