import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'activation_access.dart';
import 'camera.dart';
import 'camera_trial_store.dart';
import 'domain.dart';
import 'theme.dart';
import 'widgets.dart';

Future<bool> openCameraTrialPicker(
  BuildContext context,
  AppState state,
  CameraTrialWrite write, {
  Future<void> Function()? openSync,
}) async {
  if (!requireActiveAccess(context, state)) return false;
  final route = MaterialPageRoute<bool>(
    builder: (_) =>
        _CameraTrialPicker(state: state, write: write, openSync: openSync),
  );
  final saved = await hueRootPage<bool>(context, route);
  await route.completed;
  return saved == true;
}

String cameraTrialDateText(DateTime date) {
  final value = date.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}.${two(value.month)}.${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}';
}

bool cameraTrialSplit(BoxConstraints viewport) =>
    viewport.maxWidth >= 480 && viewport.maxWidth > viewport.maxHeight * 1.2;

class _CameraTrialPicker extends StatefulWidget {
  const _CameraTrialPicker({
    required this.state,
    required this.write,
    this.openSync,
  });

  final AppState state;
  final CameraTrialWrite write;
  final Future<void> Function()? openSync;

  @override
  State<_CameraTrialPicker> createState() => _CameraTrialPickerState();
}

class _CameraTrialPickerState extends State<_CameraTrialPicker> {
  late final _store = CameraTrialStore(widget.state);
  final _inlinePreview = GlobalKey();
  late CameraTrialWrite _write = widget.write;
  List<Photo> _photos = const [];
  Photo? _selected;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  bool _openingSync = false;
  bool _writeAvailable = true;
  bool _readFailed = false;

  bool get _current =>
      mounted && widget.state.core.businessEnabled && _store.current;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (!_current || _saving) return;
    setState(() {
      _loading = true;
      _error = null;
      _readFailed = false;
    });
    try {
      final current = await _store.findWrite(widget.write.id);
      if (!_current) return;
      final originals = current == null
          ? const <Photo>[]
          : widget.state.photos
                .where((photo) => cameraTrialAccepts(photo, current))
                .take(60)
                .toList(growable: false);
      final available = await Future.wait(
        originals.map((photo) async {
          try {
            return await File(photo.path).exists() ? photo : null;
          } on FileSystemException {
            return null;
          }
        }),
      );
      if (!_current) return;
      setState(() {
        _writeAvailable = current != null;
        if (current != null) _write = current;
        _photos = available.whereType<Photo>().toList(growable: false);
        _selected = _photos
            .where((photo) => photo.path == _selected?.path)
            .firstOrNull;
        _loading = false;
      });
    } catch (failure) {
      if (_current) {
        setState(() {
          _error = failure is AppFailure ? failure.message : '暂时无法读取试拍照片，请刷新。';
          _readFailed = true;
          _loading = false;
        });
      }
    }
  }

  Future<void> _sync() async {
    if (!_current || _openingSync || _saving || _loading || !_writeAvailable) {
      return;
    }
    setState(() => _openingSync = true);
    try {
      final open = widget.openSync;
      if (open != null) {
        await open();
      } else {
        final route = MaterialPageRoute<void>(
          builder: (_) => CameraPage(state: widget.state, trialSync: true),
        );
        await hueRootPage<void>(context, route);
        await route.completed;
      }
      if (_current) await _refresh();
    } catch (failure) {
      if (_current) {
        setState(() {
          _error = failure is AppFailure ? failure.message : '同步暂时无法打开，请重试。';
        });
      }
    } finally {
      if (mounted) setState(() => _openingSync = false);
    }
  }

  Future<void> _save() async {
    final selected = _selected;
    if (!_current || selected == null || _loading || _saving || _readFailed) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _store.save(_write, selected);
      if (mounted && _current) Navigator.of(context).pop(true);
    } catch (failure) {
      if (_current) {
        setState(() {
          _error = failure is AppFailure ? failure.message : '试拍未保存，请重试。';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _image(Photo photo, {required bool preview}) => Image.file(
    File(photo.path),
    cacheWidth: preview ? 1200 : 200,
    fit: preview ? BoxFit.contain : BoxFit.cover,
    excludeFromSemantics: true,
    errorBuilder: (_, _, _) => const Center(
      child: Icon(Icons.broken_image_outlined, semanticLabel: '照片暂不可预览'),
    ),
  );

  Widget _photoTile(Photo photo, HuePalette palette) {
    final selected = _selected?.path == photo.path;
    return Semantics(
      button: true,
      selected: selected,
      label: photo.name,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('camera-trial-photo-${photo.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: _saving || _loading ? null : () => _select(photo),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.container,
            border: Border.all(
              width: 2,
              color: selected ? palette.primary : Colors.transparent,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Stack(
                    children: [
                      SizedBox(
                        height: 66,
                        width: double.infinity,
                        child: _image(photo, preview: false),
                      ),
                      if (selected)
                        PositionedDirectional(
                          top: 4,
                          end: 4,
                          child: CircleAvatar(
                            radius: 10,
                            backgroundColor: palette.primary,
                            foregroundColor: palette.onPrimary,
                            child: const Icon(Icons.check, size: 14),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  photo.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.ink, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _select(Photo photo) {
    setState(() {
      _selected = photo;
      _error = null;
    });
    final preview = _inlinePreview.currentContext;
    if (preview != null) {
      Scrollable.ensureVisible(
        preview,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    }
  }

  Widget _preview(HuePalette palette) => ClipRRect(
    borderRadius: BorderRadius.circular(16),
    child: ColoredBox(
      color: _selected == null ? palette.container : Colors.black,
      child: _selected == null
          ? const Center(child: Text('点选照片预览'))
          : _image(_selected!, preview: true),
    ),
  );

  Widget _photoList(HuePalette palette, {required bool split}) {
    final photo = _selected;
    final capture = photo == null ? null : cameraTrialCaptureTime(photo);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!split) ...[
          AspectRatio(
            key: _inlinePreview,
            aspectRatio: 1.8,
            child: _preview(palette),
          ),
          const SizedBox(height: 9),
        ],
        LayoutBuilder(
          builder: (context, bounds) {
            final tileWidth = ((bounds.maxWidth - 16) / 3).clamp(95.0, 150.0);
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final candidate in _photos)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 7),
                      child: SizedBox(
                        width: tileWidth.toDouble(),
                        child: _photoTile(candidate, palette),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
        if (photo != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 5),
            child: Wrap(
              spacing: 12,
              runSpacing: 5,
              children: [
                Text(
                  photo.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  capture == null ? '拍摄时间未知' : cameraTrialDateText(capture),
                  style: TextStyle(color: palette.secondary),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _details(HuePalette palette) => DecoratedBox(
    decoration: BoxDecoration(
      color: palette.container,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: palette.primary,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                _write.slot,
                style: TextStyle(
                  color: palette.onPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _write.presetName,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  '${_write.model} · ${cameraTrialDateText(_write.writtenAt)} 写入',
                  style: TextStyle(color: palette.secondary, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _content(HuePalette palette, {required bool split}) {
    if (!_current) return const Center(child: Text('请返回后重新打开试拍。'));
    final instructions = [
      _details(palette),
      const SizedBox(height: 10),
      Text(
        '请选择用 ${_write.slot} 拍摄的原始 JPEG。',
        style: TextStyle(color: palette.secondary),
      ),
      const SizedBox(height: 8),
    ];
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(18, split ? 0 : 14, 18, 22),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!split) ...instructions,
              if (_write.supersededAt != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '此槽位已更新，请确认照片是在上一次设置下拍摄的。',
                    style: TextStyle(color: palette.secondary),
                  ),
                ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(28),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (!_writeAvailable)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Text('这次试拍记录已不可用。请返回预设详情。'),
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        split
                            ? '${_write.slot} · ${_photos.length} 张'
                            : _photos.isEmpty
                            ? '相机照片'
                            : '这台相机的照片 · ${_photos.length} 张',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (split)
                      IconButton(
                        tooltip: '刷新照片',
                        onPressed: _saving || _openingSync ? null : _refresh,
                        icon: const Icon(Icons.refresh),
                      )
                    else
                      TextButton(
                        onPressed: _saving || _openingSync ? null : _refresh,
                        child: const Text('刷新照片'),
                      ),
                  ],
                ),
                if (_photos.isEmpty && !_readFailed)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 30,
                      horizontal: 18,
                    ),
                    decoration: BoxDecoration(
                      color: palette.container,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.photo_camera_outlined,
                          color: palette.secondary,
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          '还没收到试拍照片',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          _write.supersededAt == null
                              ? '在相机上选择 ${_write.slot} 拍一张 JPEG，然后将原图接收到应用相册。'
                              : '可以接收这个槽位改写前拍摄的原始 JPEG。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: palette.secondary),
                        ),
                      ],
                    ),
                  )
                else if (_photos.isNotEmpty) ...[
                  _photoList(palette, split: split),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: _saving || _openingSync ? null : _sync,
                      child: const Text('去同步接收'),
                    ),
                  ),
                ],
              ],
              if (split) ...instructions,
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.state,
    builder: (context, _) {
      final palette = HuePalette.of(context);
      final busy = _saving || _openingSync;
      return PopScope(
        canPop: !busy,
        child: Scaffold(
          appBar: const HueHeader(title: '选择试拍照片', back: true),
          body: SafeArea(
            top: false,
            bottom: false,
            child: LayoutBuilder(
              builder: (context, viewport) {
                if (!cameraTrialSplit(viewport) ||
                    !_current ||
                    _loading ||
                    !_writeAvailable ||
                    _photos.isEmpty) {
                  return _content(palette, split: false);
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 0, 8),
                        child: _preview(palette),
                      ),
                    ),
                    Expanded(child: _content(palette, split: true)),
                  ],
                );
              },
            ),
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(18, 8, 18, 4),
            child: LayoutBuilder(
              builder: (context, viewport) {
                final back = TextButton(
                  onPressed: busy ? null : () => Navigator.maybePop(context),
                  child: const Text('返回预设'),
                );
                if (!_current || !_writeAvailable || _readFailed) return back;
                final action = _photos.isEmpty && !_loading
                    ? FilledButton(
                        onPressed: busy ? null : _sync,
                        child: const Text('去同步接收'),
                      )
                    : FilledButton(
                        onPressed: busy || _selected == null || _loading
                            ? null
                            : _save,
                        child: Text(_saving ? '正在保存…' : '保存试拍'),
                      );
                if (viewport.maxWidth >= 420 &&
                    MediaQuery.sizeOf(context).height < 500) {
                  return Row(
                    children: [
                      back,
                      const SizedBox(width: 12),
                      Expanded(child: action),
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [action, back],
                );
              },
            ),
          ),
        ),
      );
    },
  );
}
