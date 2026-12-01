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

class _PreviewRequest {
  _PreviewRequest(
    this.session,
    this.handle,
    this.generation,
    this.refresh,
    this.catalogOnly,
  );
  final String session;
  final int handle, generation;
  final bool refresh, catalogOnly;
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
  final _futures = <String, Future<CameraPreview>>{};
  String get session => _session;
  int get generation => _generation;
  bool get disposed => _disposed;
  bool get catalogUnavailable => _catalogUnavailable;

  void reset(String session) {
    if (_session != session) _catalogUnavailable = false;
    _session = session;
    _generation++;
    _futures.clear();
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

  Future<CameraPreview> load(Json photo, {bool refresh = false}) {
    final handle = photo['handle'];
    if (_disposed || _session.isEmpty || handle is! int || handle < 1) {
      return Future.value(const CameraPreview());
    }
    final catalogOnly = photo['catalogOnly'] == true;
    final key = jsonEncode([
      _session,
      handle,
      photo['name'],
      photo['bytes'],
      photo['capturedAt'],
    ]);
    if (!refresh && _futures.containsKey(key)) return _futures[key]!;
    if (catalogOnly && _catalogUnavailable) {
      return Future.value(const CameraPreview(unavailable: true));
    }
    final request = _PreviewRequest(
      _session,
      handle,
      _generation,
      refresh,
      catalogOnly,
    );
    _pending.add(request);
    _futures[key] = request.result.future;
    if (_futures.length > 128) _futures.remove(_futures.keys.first);
    unawaited(_drain());
    return request.result.future;
  }

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (!_disposed && !_paused && _pending.isNotEmpty) {
        final request = _pending.removeAt(0);
        if (request.catalogOnly && _catalogUnavailable) {
          request.result.complete(const CameraPreview(unavailable: true));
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
            if (!_disposed &&
                request.session == _session &&
                !_catalogUnavailable) {
              _catalogUnavailable = true;
              notifyListeners();
              if (result['catalogPreviewTransportLost'] == true) {
                onTransportLost?.call();
              }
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
        request.result.complete(
          !_disposed && request.generation == _generation
              ? preview
              : const CameraPreview(),
        );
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
  late Future<CameraPreview> future;
  @override
  void initState() {
    super.initState();
    future = widget.previews.load(widget.photo);
  }

  @override
  void didUpdateWidget(CameraThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.previews != widget.previews ||
        oldWidget.photo != widget.photo) {
      future = widget.previews.load(widget.photo);
    }
  }

  void retry() => setState(() {
    future = widget.previews.load(widget.photo, refresh: true);
  });

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(10),
    child: SizedBox.square(
      dimension: widget.size,
      child: ColoredBox(
        color: HuePalette.of(context).container,
        child: FutureBuilder<CameraPreview>(
          future: future,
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
                errorBuilder: (_, _, _) => _retry('缩略图无法显示，轻点重试'),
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
