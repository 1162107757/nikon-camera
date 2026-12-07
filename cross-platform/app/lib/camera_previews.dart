import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';
import 'theme.dart';

class CameraPreview {
  const CameraPreview({this.path, this.error, this.unavailable = false});
  final String? path;
  final String? error;
  final bool unavailable;
}

class CameraPreviewWatch {
  CameraPreviewWatch(this.future, [this._release]);
  final Future<CameraPreview> future;
  VoidCallback? _release;

  void dispose() {
    final release = _release;
    _release = null;
    release?.call();
  }
}

class _PreviewRequest {
  _PreviewRequest(
    this.key,
    this.session,
    this.handle,
    this.generation,
    this.refresh,
    this.catalogOnly,
    this.gridPreview,
  );
  final String key, session;
  final int handle, generation;
  final bool catalogOnly, gridPreview;
  bool refresh;
  bool started = false, retained = false;
  int watchers = 0;
  final result = Completer<CameraPreview>();
}

/// One camera read at a time, including across visible rows. Scrolling never
/// cancels an in-flight PTP operation, which would close the Wi-Fi session.
class CameraPreviews extends ChangeNotifier {
  CameraPreviews(this.core, {this.onTransportLost});
  final HueviaCore core;
  final VoidCallback? onTransportLost;
  String _session = '';
  int _generation = 0, _sequence = 0;
  bool _running = false, _disposed = false, _paused = false;
  bool _catalogUnavailable = false;
  final _pending = <_PreviewRequest>[];
  final _requests = <String, _PreviewRequest>{};
  final _recent = <String, (Future<CameraPreview>, CameraPreview)>{};
  String get session => _session;
  int get generation => _generation;
  bool get disposed => _disposed;
  bool get catalogUnavailable => _catalogUnavailable;

  void reset(String session) {
    if (_session != session) _catalogUnavailable = false;
    _session = session;
    _generation++;
    _requests.clear();
    _recent.clear();
    for (final request in _pending) {
      request.result.complete(const CameraPreview());
    }
    _pending.clear();
    if (!_disposed) notifyListeners();
  }

  void setSession(String session) {
    if (_session != session) reset(session);
  }

  void pause() => _paused = true;
  void resume() {
    _paused = false;
    if (!_disposed) unawaited(_drain());
  }

  Future<CameraPreview> load(
    Json photo, {
    bool refresh = false,
    bool priority = false,
    bool detail = false,
  }) => _watch(
    photo,
    refresh: refresh,
    retain: true,
    priority: priority,
    detail: detail,
  ).future;

  CameraPreviewWatch watch(Json photo, {bool refresh = false}) =>
      _watch(photo, refresh: refresh);

  CameraPreviewWatch _watch(
    Json photo, {
    required bool refresh,
    bool retain = false,
    bool priority = false,
    bool detail = false,
  }) {
    final handle = photo['handle'];
    if (_disposed || _session.isEmpty || handle is! int || handle < 1) {
      return CameraPreviewWatch(Future.value(const CameraPreview()));
    }
    final catalogOnly = photo['catalogOnly'] == true;
    final gridPreview = catalogOnly && !detail;
    final key = jsonEncode([
      _session,
      handle,
      photo['name'],
      photo['bytes'],
      photo['capturedAt'],
      gridPreview,
    ]);
    final previous = _recent.remove(key);
    if (!refresh && previous != null) {
      final path = previous.$2.path;
      // Native previews have their own size and file limits. A retained future
      // can outlive its on-disk JPEG after the user browses more photos.
      if (path == null
          ? !catalogOnly || !_catalogUnavailable
          : File(path).existsSync()) {
        _recent[key] = previous;
        return CameraPreviewWatch(previous.$1);
      }
    }
    if (catalogOnly && _catalogUnavailable) {
      return CameraPreviewWatch(
        Future.value(const CameraPreview(unavailable: true)),
      );
    }
    final request = _requests.putIfAbsent(key, () {
      final created = _PreviewRequest(
        key,
        _session,
        handle,
        _generation,
        refresh,
        catalogOnly,
        gridPreview,
      );
      _pending.add(created);
      return created;
    });
    if (!request.started) {
      if (refresh) request.refresh = true;
      if (priority) {
        _pending.remove(request);
        _pending.insert(0, request);
      }
    }
    if (retain) {
      request.retained = true;
    } else {
      request.watchers++;
    }
    unawaited(_drain());
    return CameraPreviewWatch(
      request.result.future,
      retain ? null : () => _release(request),
    );
  }

  void _release(_PreviewRequest request) {
    request.watchers--;
    if (request.watchers != 0 || request.retained || request.started) return;
    if (_pending.remove(request)) {
      _requests.remove(request.key);
      request.result.complete(const CameraPreview());
    }
  }

  void _complete(_PreviewRequest request, CameraPreview preview) {
    final current = !_disposed && request.generation == _generation;
    if (current && identical(_requests[request.key], request)) {
      _requests.remove(request.key);
      _recent[request.key] = (request.result.future, preview);
      if (_recent.length > 256) _recent.remove(_recent.keys.first);
    }
    request.result.complete(current ? preview : const CameraPreview());
  }

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (!_disposed && !_paused && _pending.isNotEmpty) {
        final request = _pending.removeAt(0);
        request.started = true;
        if (request.catalogOnly && _catalogUnavailable) {
          _complete(request, const CameraPreview(unavailable: true));
          continue;
        }
        CameraPreview preview;
        try {
          final result = await core.call(
            'camera.thumbnail',
            {
              'session': request.session,
              'handle': request.handle,
              'refresh': request.refresh,
              if (request.gridPreview) 'gridPreview': true,
            },
            'camera-thumbnail-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}',
          );
          final path = result['path'];
          if (result['session'] != request.session ||
              result['handle'] != request.handle) {
            throw const AppFailure('缩略图已失效，请重新读取。');
          }
          if (request.catalogOnly &&
              result['catalogPreviewUnavailable'] == true) {
            final transportLost = result['catalogPreviewTransportLost'] == true;
            final sessionUnavailable =
                transportLost ||
                result['catalogPreviewSessionUnavailable'] == true;
            // A camera can refuse one object's preview and still serve the next.
            if (sessionUnavailable &&
                !_disposed &&
                request.session == _session &&
                (transportLost || request.generation == _generation) &&
                !_catalogUnavailable) {
              _catalogUnavailable = true;
              notifyListeners();
              if (transportLost) onTransportLost?.call();
            }
            preview = const CameraPreview(unavailable: true);
          } else if (path is! String ||
              core.root.isEmpty ||
              !p.isWithin(p.join(core.root, 'camera-previews'), path)) {
            throw const AppFailure('缩略图已失效，请重新读取。');
          } else {
            preview = CameraPreview(path: path);
          }
        } catch (failure) {
          preview = CameraPreview(error: '$failure');
        }
        _complete(request, preview);
      }
    } finally {
      _running = false;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    reset('');
    _disposed = true;
    super.dispose();
  }
}

class CameraThumbnail extends StatefulWidget {
  const CameraThumbnail({
    super.key,
    required this.previews,
    required this.photo,
    this.size = 64,
  });
  final CameraPreviews previews;
  final Json photo;
  final double size;
  @override
  State<CameraThumbnail> createState() => _CameraThumbnailState();
}

class _CameraThumbnailState extends State<CameraThumbnail> {
  late CameraPreviewWatch _watch;
  bool _reloadedMissingFile = false;
  @override
  void initState() {
    super.initState();
    _watch = widget.previews.watch(widget.photo);
  }

  @override
  void didUpdateWidget(CameraThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.previews != widget.previews ||
        oldWidget.photo != widget.photo) {
      _reloadedMissingFile = false;
      _read();
    }
  }

  void _read({bool refresh = false}) {
    final previous = _watch;
    _watch = widget.previews.watch(widget.photo, refresh: refresh);
    previous.dispose();
  }

  void _retryMissingFile(String path) {
    if (_reloadedMissingFile || File(path).existsSync()) return;
    _reloadedMissingFile = true;
    final failed = _watch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_watch, failed)) setState(_read);
    });
  }

  void retry() => setState(() {
    _reloadedMissingFile = false;
    _read(refresh: true);
  });

  @override
  void dispose() {
    _watch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(10),
    child: SizedBox.square(
      dimension: widget.size,
      child: ColoredBox(
        color: HuePalette.of(context).container,
        child: FutureBuilder<CameraPreview>(
          key: ObjectKey(_watch.future),
          future: _watch.future,
          builder: (context, snapshot) {
            final path = snapshot.data?.path;
            if (path != null) {
              return Image(
                image: ResizeImage(
                  FileImage(File(path)),
                  width: 256,
                  height: 256,
                  policy: ResizeImagePolicy.fit,
                ),
                fit: BoxFit.cover,
                semanticLabel: '${widget.photo['name']} 缩略图',
                errorBuilder: (_, _, _) {
                  _retryMissingFile(path);
                  return _retry('缩略图无法显示，轻点重试');
                },
              );
            }
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              );
            }
            if (snapshot.data?.unavailable == true) {
              if (!widget.previews.catalogUnavailable) {
                return Center(
                  child: IconButton(
                    onPressed: retry,
                    tooltip: '重新读取这张照片的缩略图',
                    icon: const Icon(Icons.refresh),
                  ),
                );
              }
              return const Center(
                child: Icon(
                  Icons.image_not_supported_outlined,
                  semanticLabel: '相机未开放缩略图',
                ),
              );
            }
            return _retry(snapshot.data?.error ?? '轻点读取缩略图');
          },
        ),
      ),
    ),
  );

  Widget _retry(String message) => Tooltip(
    message: message,
    child: InkWell(
      onTap: retry,
      child: Semantics(
        button: true,
        label: '${widget.photo['name']} 缩略图读取失败，轻点重试',
        child: const Center(child: Icon(Icons.image_not_supported_outlined)),
      ),
    ),
  );
}
