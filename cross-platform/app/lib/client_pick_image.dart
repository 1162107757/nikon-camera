import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'adjusted_photo_thumbnail.dart';
import 'camera_workbench_layout.dart';
import 'creative_workflows.dart';
import 'domain.dart';
import 'photo_grid.dart' show loadCatalogRawThumbnail;

/// The capture worker writes a separate finished JPEG for a shooting plan.
/// Read its local index only once per revision, including in four-up mode.
class _Deliveries {
  static final _cache = Expando<_Deliveries>();
  final (String, String, int) key;
  final Future<Map<String, String>> paths;

  _Deliveries(this.key, this.paths);

  static Future<Map<String, String>> forProject(
    CreativeStore store,
    String project,
  ) {
    final key = (store.owner, project, store.captureChanges.value);
    final hit = _cache[store.state];
    if (hit != null && hit.key == key) return hit.paths;
    final result = _read(store, project);
    _cache[store.state] = _Deliveries(key, result);
    return result;
  }

  static Future<Map<String, String>> _read(
    CreativeStore store,
    String project,
  ) async {
    final index = <String, String>{};
    final data = await store.read();
    final jobs = data['captureJobs'];
    if (jobs is! Map) return index;
    for (final job in jobs.values.whereType<Map>()) {
      if (job['projectId'] != project || job['phase'] != 'complete') continue;
      final photo = job['photo'], output = job['output'];
      if (photo is! Map || output is! String) continue;
      final path = photo['path'];
      if (path is String &&
          path != output &&
          p.isWithin(p.join(store.state.core.root, 'originals'), output)) {
        index[path] = output;
      }
    }
    return index;
  }
}

/// Customer previews are read only. Never import, export, change a draft or
/// resolve an online preset while browsing or comparing photos.
class ClientPickImage extends StatefulWidget {
  const ClientPickImage({
    super.key,
    required this.state,
    required this.photo,
    required this.thumbnail,
    this.projectId = '',
  });

  final AppState state;
  final Photo photo;
  final bool thumbnail;
  final String projectId;

  @override
  State<ClientPickImage> createState() => _ClientPickImageState();
}

class _ClientPickImageState extends State<ClientPickImage> {
  late final _store = CreativeStore(widget.state);
  late final _changes = Listenable.merge([_store.state, _store.captureChanges]);

  BoxFit get _fit => widget.thumbnail ? BoxFit.cover : BoxFit.contain;

  Widget _file(String path, {Widget? fallback}) {
    final bound = widget.thumbnail ? 384 : 2560;
    return Image(
      key: ValueKey(path),
      image: ResizeImage(
        FileImage(File(path)),
        width: bound,
        height: bound,
        policy: ResizeImagePolicy.fit,
      ),
      fit: _fit,
      errorBuilder: (_, _, _) => fallback ?? _unavailable,
    );
  }

  static const _unavailable = Center(
    child: Icon(Icons.broken_image_outlined, color: workbenchMonitorMuted),
  );

  Widget _draft() {
    final photo = widget.photo;
    return AdjustedPhotoThumbnail(
      state: widget.state,
      row: {'id': photo.path},
      phone: false,
      owner: _store.owner,
      edge: widget.thumbnail ? 320 : 1280,
      fit: _fit,
      useSourceDraft: true,
      original: photo.info['raw'] == true
          ? _CatalogRaw(
              source: photo.path,
              store: _store,
              builder: (path) => path == null ? _unavailable : _file(path),
            )
          : _file(photo.path),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _changes,
    builder: (context, _) {
      if (_store.state != widget.state ||
          !_store.current ||
          !widget.state.core.businessEnabled ||
          !widget.state.photos.any((p) => p.path == widget.photo.path)) {
        return const SizedBox.shrink();
      }
      return KeyedSubtree(
        key: ValueKey((widget.projectId, widget.photo.path, widget.thumbnail)),
        child: widget.projectId.isEmpty
            ? _draft()
            : FutureBuilder<Map<String, String>>(
                future: _Deliveries.forProject(_store, widget.projectId),
                builder: (context, snapshot) {
                  if (snapshot.data == null && !snapshot.hasError) {
                    return const SizedBox.shrink();
                  }
                  final path = snapshot.data?[widget.photo.path];
                  if (path != null &&
                      widget.state.photos.any(
                        (photo) =>
                            photo.path == path &&
                            photo.info['captureSource'] == widget.photo.path,
                      )) {
                    return _file(path, fallback: _draft());
                  }
                  return _draft();
                },
              ),
      );
    },
  );
}

class _CatalogRaw extends StatefulWidget {
  const _CatalogRaw({
    required this.store,
    required this.source,
    required this.builder,
  });

  final CreativeStore store;
  final String source;
  final Widget Function(String?) builder;

  @override
  State<_CatalogRaw> createState() => _CatalogRawState();
}

class _CatalogRawState extends State<_CatalogRaw> {
  late final _path = loadCatalogRawThumbnail(
    widget.store.state.core,
    widget.source,
    isCurrent: () => mounted && widget.store.current,
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _path,
    builder: (context, snapshot) =>
        snapshot.connectionState == ConnectionState.done
        ? widget.builder(snapshot.data)
        : const SizedBox.shrink(),
  );
}
