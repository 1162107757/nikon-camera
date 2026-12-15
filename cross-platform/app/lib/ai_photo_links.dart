part of 'domain.dart';

// Working images remain available for Undo and pending exports. Only a
// separate, explicit album import can make the same bytes a public entry.
const _aiSourceKey = 'aiOriginalV1';

String _aiOwner(String owner) => sha256.convert(utf8.encode(owner)).toString();

class AiPhotoSource {
  AiPhotoSource(this.original, String owner, this.sourceSha)
    : _owner = _aiOwner(owner);

  final Photo original;
  final String sourceSha, _owner;

  Json get link => {
    'id': original.id,
    'sha': sourceSha,
    'owner': _owner,
    'active': true,
  };

  bool matches(Photo photo) {
    final ref = photo.info[_aiSourceKey];
    return ref is Map &&
        ref['id'] == original.id &&
        ref['sha'] == sourceSha &&
        ref['owner'] == _owner;
  }

  bool active(Photo photo) =>
      matches(photo) && photo.info[_aiSourceKey]['active'] == true;

  static bool linked(Photo photo) => photo.info.containsKey(_aiSourceKey);
  static bool hidden(Photo photo) =>
      linked(photo) && photo.info['aiAlbumCopy'] != true;

  // Opening the selected result from the album should offer the same Undo as
  // opening its original. Keep older, unselected results independently editable.
  static Photo albumEntry(Photo photo, AppState state) {
    if (!hidden(photo) || state.session['logoutPending'] == true) return photo;
    final owner = state.session['user']?['id'] as String? ?? '';
    try {
      final current = state._photoIndex
          .where((item) => item.path == photo.path)
          .firstOrNull;
      if (current == null) return photo;
      final source = resolve(current, state, owner);
      if (source.active(current) && File(source.original.path).existsSync()) {
        return source.original;
      }
    } on AppFailure {
      // The generated file is still viewable without an accessible original.
    }
    return photo;
  }

  static AiPhotoSource resolve(Photo photo, AppState state, String owner) {
    final ref = photo.info[_aiSourceKey];
    if (ref is Map && ref['owner'] == _aiOwner(owner) && ref['sha'] is String) {
      final original = state.photos
          .where((item) => item.id == ref['id'])
          .firstOrNull;
      if (original != null && !linked(original)) {
        return AiPhotoSource(original, owner, ref['sha'] as String);
      }
    }
    throw const AppFailure('找不到当前账号下生成前的原片，请重新打开原片。未发送照片。');
  }
}

Photo _deselectAiPhoto(Photo photo) => Photo(photo.path, photo.name, {
  ...photo.info,
  _aiSourceKey: {...object(photo.info[_aiSourceKey]), 'active': false},
});

extension AiAlbumExport on AppState {
  /// The system album already accepted this version. A local indexing error
  /// must never trigger a second publication.
  Future<bool> recordAiAlbumExport(
    Photo input,
    Json version,
    Json receipt,
    String owner,
  ) async {
    if (!AiPhotoSource.linked(input)) return true;
    final path = version['path'];
    bool current() =>
        session['logoutPending'] != true &&
        (session['user']?['id'] ?? '') == owner;
    if (!current() ||
        receipt['published'] != true ||
        path is! String ||
        !p.isWithin(p.join(core.root, 'photo-versions'), path)) {
      return false;
    }
    try {
      if (await FileSystemEntity.isLink(path)) return false;
      final name = receipt['filename'];
      await importPhoto(
        XFile(path),
        displayName: name is String && name.isNotEmpty ? name : input.name,
        isCurrent: current,
        preserveExistingName: true,
      );
      return true;
    } catch (_) {
      return false;
    }
  }
}
