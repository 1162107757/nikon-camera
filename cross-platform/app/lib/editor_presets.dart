import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';
import 'preset_thumbnail_queue.dart';

/// Online recipes stay in the native photo history, separate from My Presets.
class EditorPresets extends ChangeNotifier {
  EditorPresets(this.state, this.photo)
    : owner = state.session['user']?['id'] as String? ?? '';
  final AppState state;
  final Photo photo;
  final String owner;
  List<Preset> online = [];
  List<Preset> popular = [];
  bool loadingPopular = false, popularFeatured = false;
  String? popularError;
  bool loading = false, alive = true;
  String? error;
  String notice = '';
  final Map<String, Future<String>> _prepared = {};
  late final PresetThumbnailQueue _thumbnails = PresetThumbnailQueue(
    valid: () => valid,
    render: _renderThumbnail,
    cancel: state.core.cancel,
    remove: _remove,
  );
  bool get valid =>
      alive &&
      (state.session['user']?['id'] as String? ?? '') == owner &&
      state.session['logoutPending'] != true;
  void check() {
    if (!valid) throw const AppFailure('账号已改变，请重新打开照片。');
  }

  String identity(Preset preset) =>
      preset.online ? preset.data['sha256'] as String : preset.id;

  Future<void> load() async {
    if (loading || !valid) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final value = await state.core.call('editor.catalog');
      check();
      if (!['ok', 'cached'].contains(value['status'])) {
        throw AppFailure(value['message'] as String? ?? '在线滤镜加载失败，请重试。');
      }
      final distinct = <String, Preset>{};
      for (final item in value['items'] as List) {
        final preset = Preset(object(item), online: true);
        distinct.putIfAbsent(identity(preset), () => preset);
      }
      online = distinct.values.toList();
      notice = value['status'] == 'cached' ? '正在显示离线缓存' : '';
    } catch (failure) {
      if (valid) error = '$failure';
    } finally {
      loading = false;
      if (valid) notifyListeners();
    }
  }

  Future<void> loadPopular({bool refresh = false}) async {
    if (loadingPopular || !valid) return;
    loadingPopular = true;
    popularError = null;
    notifyListeners();
    try {
      final value = await state.loadPopularPresets(refresh: refresh);
      check();
      popular = value.items;
      popularFeatured = value.featured;
    } catch (_) {
      if (valid) popularError = '热门预设暂不可用，轻点重试。';
    } finally {
      loadingPopular = false;
      if (valid) notifyListeners();
    }
  }

  Future<String> prepare(Preset preset) async {
    check();
    final id = identity(preset);
    if (!preset.online) return id;
    final previous = _prepared[id];
    if (previous != null) return previous;
    final pending = () async {
      final result = await state.core.call('editor.prepare', {
        'path': photo.path,
        'owner': owner,
        'preset': preset.data,
      });
      check();
      if (result['id'] != id) throw const AppFailure('滤镜身份已变化，请刷新后重试。');
      return id;
    }();
    _prepared[id] = pending;
    try {
      return await pending;
    } catch (_) {
      _prepared.remove(id);
      rethrow;
    }
  }

  Future<String> thumbnail(Preset? preset, Json recipe) {
    final lease = requestThumbnail(preset, recipe);
    return lease.future.whenComplete(lease.release);
  }

  PresetThumbnailLease requestThumbnail(Preset? preset, Json recipe) {
    check();
    return _thumbnails.acquire(preset, recipe);
  }

  Future<String> _renderThumbnail(
    Preset? preset,
    Json frozen,
    String job,
    bool Function() current,
  ) async {
    check();
    if (!current()) throw const PresetThumbnailRetired();
    if (preset != null) await prepare(preset);
    check();
    if (!current()) throw const PresetThumbnailRetired();
    final result = await state.core.call('media.reviewPreview', {
      'path': photo.path,
      'owner': owner,
      'recipe': frozen,
      'maxEdge': 160,
    }, job);
    final path = result['path'];
    if (path is! String ||
        !p.isWithin(p.join(state.core.root, 'previews'), path)) {
      throw const AppFailure('滤镜预览记录无效。');
    }
    return path;
  }

  void retryThumbnails() {
    _thumbnails.retry();
  }

  Future<void> _remove(String path) async {
    try {
      await FileImage(File(path)).evict();
      await ResizeImage.resizeIfNeeded(
        160,
        null,
        FileImage(File(path)),
      ).evict();
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      /* Private thumbnails can be reclaimed on next launch. */
    }
  }

  @override
  void dispose() {
    alive = false;
    _thumbnails.dispose();
    _prepared.clear();
    super.dispose();
  }
}

class EditorPresetThumbnail extends StatefulWidget {
  const EditorPresetThumbnail({
    super.key,
    required this.catalog,
    required this.preset,
    required this.recipe,
  });
  final EditorPresets catalog;
  final Preset? preset;
  final Json recipe;
  @override
  State<EditorPresetThumbnail> createState() => _EditorPresetThumbnailState();
}

class _EditorPresetThumbnailState extends State<EditorPresetThumbnail> {
  Future<String>? image;
  PresetThumbnailLease? lease;
  ScrollPosition? position;
  late String signature = PresetThumbnailQueue.key(
    widget.preset,
    widget.recipe,
  );
  bool visible = false, scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.sizeOf(context);
    final next = Scrollable.maybeOf(context)?.position;
    if (next != position) {
      position?.removeListener(scheduleVisibility);
      position = next;
      position?.addListener(scheduleVisibility);
    }
    scheduleVisibility();
  }

  void scheduleVisibility() {
    if (scheduled || !mounted) return;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted) return;
      var next =
          TickerMode.valuesOf(context).enabled &&
          (ModalRoute.isCurrentOf(context) ?? true);
      final box = context.findRenderObject();
      final viewport = box == null ? null : RenderAbstractViewport.maybeOf(box);
      if (next) {
        if (box is! RenderBox || !box.hasSize) {
          next = false;
        } else if (viewport != null) {
          final bounds = MatrixUtils.transformRect(
            box.getTransformTo(viewport),
            Offset.zero & box.size,
          );
          next =
              bounds.isFinite &&
              !bounds.isEmpty &&
              bounds.overlaps(viewport.paintBounds.inflate(32));
        }
      }
      if (next != visible || next && lease == null) {
        setState(() {
          visible = next;
          lease?.release();
          lease = null;
          if (visible && widget.catalog.valid) start();
        });
      }
    });
  }

  void start() {
    lease = widget.catalog.requestThumbnail(widget.preset, widget.recipe);
    image = lease!.future;
  }

  @override
  void didUpdateWidget(EditorPresetThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = PresetThumbnailQueue.key(widget.preset, widget.recipe);
    if (oldWidget.catalog != widget.catalog || signature != next) {
      signature = next;
      lease?.release();
      lease = null;
      if (visible && widget.catalog.valid) start();
    }
    scheduleVisibility();
  }

  @override
  void dispose() {
    position?.removeListener(scheduleVisibility);
    lease?.release();
    super.dispose();
  }

  Widget retry() => IconButton(
    tooltip: '重试滤镜预览',
    icon: const Icon(Icons.refresh, color: Colors.white54),
    onPressed: !widget.catalog.valid
        ? null
        : () => setState(() {
            lease?.release();
            lease = null;
            widget.catalog.retryThumbnails();
            if (visible) start();
          }),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: image,
    builder: (context, result) {
      if (result.hasData) {
        return Image.file(
          File(result.data!),
          width: 68,
          fit: BoxFit.cover,
          cacheWidth: 160,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => retry(),
        );
      }
      if (!visible || !widget.catalog.valid) return const SizedBox.expand();
      return Center(
        child: result.hasError && result.error is! PresetThumbnailRetired
            ? retry()
            : const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              ),
      );
    },
  );
}
