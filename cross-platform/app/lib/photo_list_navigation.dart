import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'domain.dart';
import 'editing_viewport.dart';
import 'editor.dart';
import 'raw_develop.dart';
import 'widgets.dart';

/// The editor keeps the gallery's order even if opening a RAW creates a new JPEG.
class PhotoListNavigation {
  PhotoListNavigation({
    required Iterable<String> ids,
    required this.resolve,
    this.loadMore,
  }) : _ids = ids.toSet().toList();

  final List<String> _ids;
  final Future<Photo> Function(String id) resolve;
  final Future<List<String>> Function()? loadMore;
  bool exhausted = false;

  Future<String?> adjacent(String current, int direction) async {
    final index = _ids.indexOf(current);
    if (index < 0) return null;
    final target = index + direction;
    if (target < 0) return null;
    if (target >= _ids.length && !exhausted && loadMore != null) {
      final more = await loadMore!();
      final known = _ids.toSet();
      _ids.addAll(more.where(known.add));
      exhausted = target >= _ids.length;
    }
    return target < _ids.length ? _ids[target] : null;
  }
}

class PhotoListLocation {
  const PhotoListLocation(this.list, this.id, [this.viewport]);
  final PhotoListNavigation list;
  final String id;
  final EditingViewportState? viewport;

  PhotoListLocation withViewport(EditingViewportState state) =>
      PhotoListLocation(list, id, state);
}

Future<void> openPhotoListEditor(
  BuildContext context,
  AppState state,
  Photo selected,
  PhotoListLocation location,
) => hueRootPage<void>(
  context,
  MaterialPageRoute(
    builder: (_) =>
        PhotoListEditor(state: state, photo: selected, location: location),
  ),
);

/// Keep the calling route and its completion alive across swipes and RAW development.
class PhotoListEditor extends StatefulWidget {
  const PhotoListEditor({
    super.key,
    required this.state,
    required this.photo,
    required this.location,
  });
  final AppState state;
  final Photo photo;
  final PhotoListLocation location;
  @override
  State<PhotoListEditor> createState() => _PhotoListEditorState();
}

class _PhotoListEditorState extends State<PhotoListEditor> {
  late Photo photo = AiPhotoSource.albumEntry(widget.photo, widget.state);
  late PhotoListLocation location = widget.location;
  final developedPaths = <String, String>{};
  bool loadingAdjacentRaw = false;

  Future<void> leaveFailedRaw(int direction) async {
    if (loadingAdjacentRaw) return;
    final source = location, owner = widget.state.session['user']?['id'];
    bool current() =>
        mounted &&
        identical(source, location) &&
        owner == widget.state.session['user']?['id'] &&
        widget.state.session['logoutPending'] != true &&
        (ModalRoute.of(context)?.isCurrent ?? false);
    loadingAdjacentRaw = true;
    try {
      final id = await source.list.adjacent(source.id, direction);
      if (id == null || !current()) return;
      final next = await source.list.resolve(id);
      if (current()) show(next, PhotoListLocation(source.list, id));
    } catch (failure) {
      if (mounted && current()) report(context, failure);
    } finally {
      loadingAdjacentRaw = false;
    }
  }

  void show(Photo next, PhotoListLocation destination) => setState(() {
    final path = developedPaths[next.path];
    photo = path == null
        ? AiPhotoSource.albumEntry(next, widget.state)
        : widget.state.photos.firstWhere(
            (item) => item.path == path,
            orElse: () => next,
          );
    location = destination;
  });

  @override
  Widget build(BuildContext context) {
    final key = ValueKey((location.id, photo.path));
    return photo.info['raw'] == true
        ? RawDevelopPage(
            key: key,
            state: widget.state,
            photo: photo,
            automaticallyEdit: true,
            viewportState: location.viewport,
            onDeveloped: (working, viewport) {
              developedPaths[photo.path] = working.path;
              show(working, location.withViewport(viewport));
            },
            onListStep: (direction) => unawaited(leaveFailedRaw(direction)),
          )
        : EditorPage(
            key: key,
            state: widget.state,
            photo: photo,
            viewportState: location.viewport,
            photoList: location,
            onListPhotoChanged: show,
          );
  }
}

Future<void> openPhotoList(
  BuildContext context,
  AppState state,
  List<Photo> photos,
  Photo selected,
) {
  final list = PhotoListNavigation(
    ids: photos.map((photo) => photo.path),
    resolve: (path) async => state.photos.firstWhere(
      (photo) => photo.path == path,
      orElse: () => throw const AppFailure('照片已移除。'),
    ),
  );
  if (GoRouter.maybeOf(context) == null) {
    return openPhotoListEditor(
      context,
      state,
      selected,
      PhotoListLocation(list, selected.path),
    );
  }
  return context.push<void>(
    selected.editorLocation,
    extra: PhotoListLocation(list, selected.path),
  );
}
