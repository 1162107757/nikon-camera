import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';

const _maxBytes = 16 * 1024 * 1024;
final _digest = RegExp(r'^[0-9a-f]{64}$');

Future<void> _discard(File file) async {
  try {
    await file.delete();
  } on FileSystemException {
    // The app's preview cache can also be reclaimed while a session closes.
  }
}

/// One validated, metadata-free upload per open source editor. Never holds
/// provider responses, prompts or keys. The source is rechecked on every hit.
class AiReferenceCache {
  static const _limit = 4 * 1024 * 1024;
  ({AiRetouchPhoto source, int edge, int width, int height, Uint8List jpeg})?
  _entry;
  int _generation = 0;
  void clear() {
    _generation++;
    _entry = null;
  }
}

/// Immutable source and manual adjustments. AI instructions are sent
/// separately, so changing only the instruction can reuse the same input.
class AiRetouchPhoto {
  AiRetouchPhoto({
    required this.core,
    required this.photo,
    required this.owner,
    required this.sourceSha,
    required Json recipe,
    this.references,
  }) : _snapshot = jsonEncode(recipe);

  final HueviaCore core;
  final Photo photo;
  final String owner, sourceSha;
  final String _snapshot;
  Json get _recipe => object(jsonDecode(_snapshot));
  final AiReferenceCache? references;

  bool _matches(AiRetouchPhoto other) =>
      identical(core, other.core) &&
      owner == other.owner &&
      photo.path == other.photo.path &&
      sourceSha == other.sourceSha &&
      _snapshot == other._snapshot;

  Json _input(String token) => {
    'path': photo.path,
    'owner': owner,
    'expectedSourceSha': sourceSha,
    'token': token,
  };

  /// Whole-image generation must not redraw a previous portrait generation.
  /// Keep the editor's actual draft intact for undo and all non-AI renders.
  Future<AiRetouchPhoto> withoutPortraitZones({String? job}) async {
    final recipe = _recipe;
    final local = recipe['localData'];
    if (local == null || local == '') return this;
    final result = await core.call('media.retouchChange', {
      'path': photo.path,
      'owner': owner,
      'expectedSourceSha': sourceSha,
      'action': 'beforeZones',
      'localData': local,
    }, job);
    final clean = result['localData'];
    if (clean is! String) {
      throw const AppFailure('无法还原精修前的照片，未发送照片。');
    }
    if (clean == local) return this;
    recipe['localData'] = clean;
    return AiRetouchPhoto(
      core: core,
      photo: photo,
      owner: owner,
      sourceSha: sourceSha,
      recipe: recipe,
      references: references,
    );
  }

  Future<Uint8List> render({
    required int maxEdge,
    String? job,
    int? maxAspectRatio,
    void Function(int width, int height)? onDimensions,
    void Function()? onReuse,
  }) async {
    if (maxEdge != 1280 && maxEdge != 2048) {
      throw const AppFailure('不支持的 AI 预览尺寸。');
    }
    void checkAspect(int width, int height) {
      if (maxAspectRatio != null &&
          max(width, height) > maxAspectRatio * min(width, height)) {
        throw AppFailure('参考图长宽比超过 $maxAspectRatio:1，请先裁切后再试。未发送照片。');
      }
    }

    final cache = references;
    final hit = cache?._entry;
    if (hit != null && hit.edge == maxEdge && _matches(hit.source)) {
      checkAspect(hit.width, hit.height);
      // This read-only native check hashes the original, including when the
      // file has been replaced without changing its name or size.
      Json? verified;
      try {
        verified = await core.call('source.inspect', {
          'path': photo.path,
          'owner': owner,
          'expectedSourceSha': sourceSha,
        }, job);
      } on AppFailure {
        // Non-library sources may not support inspection. Never reuse their
        // bytes without verification; render with the normal native guards.
        if (p.basenameWithoutExtension(photo.path) == sourceSha) rethrow;
      }
      if (verified != null) {
        if (verified['sourceSha'] != sourceSha ||
            verified['path'] != photo.path ||
            !identical(cache?._entry, hit)) {
          throw const AppFailure('原片已变化，请重新打开原片。未发送照片。');
        }
        onDimensions?.call(hit.width, hit.height);
        onReuse?.call();
        return hit.jpeg;
      }
    }
    cache?.clear();
    final generation = cache?._generation;
    final rendered = await _convert(maxEdge: maxEdge, job: job);
    try {
      checkAspect(rendered.width, rendered.height);
      final bytes = await rendered.readVerifiedJpeg();
      onDimensions?.call(rendered.width, rendered.height);
      if (cache != null &&
          cache._generation == generation &&
          bytes.length <= AiReferenceCache._limit) {
        final jpeg = bytes.asUnmodifiableView();
        cache._entry = (
          source: this,
          edge: maxEdge,
          width: rendered.width,
          height: rendered.height,
          jpeg: jpeg,
        );
        return jpeg;
      }
      return bytes;
    } finally {
      await _discard(File(rendered.path));
    }
  }

  /// Untrusted provider bytes are decoded and re-encoded before preview.
  Future<AiPreparedPhoto> prepare(Uint8List bytes, {String? job}) async {
    if (bytes.length < 12 || bytes.length > _maxBytes) {
      throw const AppFailure('AI 图像无效或超过 16 MB。');
    }
    return _convert(received: bytes, maxEdge: 8192, job: job);
  }

  Future<AiPreparedPhoto> _convert({
    required int maxEdge,
    required String? job,
    Uint8List? received,
  }) async {
    if (!_digest.hasMatch(sourceSha) ||
        !p.isAbsolute(core.root) ||
        !p.isWithin(core.root, photo.path)) {
      throw const AppFailure('原图身份无效，请重新打开照片。');
    }
    final previews = Directory(p.join(core.root, 'previews'));
    await previews.create(recursive: true);
    if (await FileSystemEntity.isLink(previews.path)) {
      throw const AppFailure('照片预览目录不可用。');
    }
    final random = Random.secure();
    final token = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final base = p.join(previews.path, 'ai-$token');
    final output = File('$base.jpg');
    File? input;
    var complete = false;
    try {
      if (received != null) {
        input = await File('$base.input').create(exclusive: true);
        await input.writeAsBytes(received);
      }
      final result = await core.call(
        received == null ? 'media.aiRender' : 'media.aiPrepare',
        {
          ..._input(token),
          if (received == null) ...{'recipe': _recipe, 'maxEdge': maxEdge},
        },
        job,
      );
      final sha = result['sha256'],
          width = result['width'],
          height = result['height'],
          bytes = result['bytes'];
      if (result['sourceSha'] != sourceSha ||
          result['path'] != output.path ||
          await FileSystemEntity.isLink(output.path) ||
          sha is! String ||
          !_digest.hasMatch(sha) ||
          width is! int ||
          width < 1 ||
          width > maxEdge ||
          height is! int ||
          height < 1 ||
          height > maxEdge ||
          width * height > 16777216 ||
          bytes is! int ||
          bytes < 12 ||
          bytes > _maxBytes ||
          !await output.exists() ||
          await output.length() != bytes) {
        throw const AppFailure('AI 照片校验失败，请重试。');
      }
      complete = true;
      return AiPreparedPhoto._(this, token, output.path, sha, width, height);
    } finally {
      if (input != null) await _discard(input);
      if (!complete) await _discard(output);
    }
  }

  Future<Photo> importReplacement(
    AiPreparedPhoto prepared,
    AppState state, {
    required bool Function() isCurrent,
  }) async {
    if (!identical(prepared._source, this) ||
        prepared._disposed ||
        !isCurrent() ||
        !identical(state.core, core)) {
      throw const AppFailure('预览已失效，请重新生成。');
    }
    final file = File(prepared.path);
    if (await FileSystemEntity.isLink(file.path) ||
        await file.length() > _maxBytes ||
        (await sha256.bind(file.openRead()).first).toString() !=
            prepared._sha) {
      throw const AppFailure('新图校验失败，已保留当前照片。');
    }
    final imported = await state.importPhoto(
      XFile(file.path),
      displayName: 'AI-${prepared._sha.substring(0, 10)}.jpg',
      isCurrent: isCurrent,
      preserveExistingName: true,
      aiSource: AiPhotoSource(photo, owner, sourceSha),
    );
    return imported;
  }

  Future<Json> save(AiPreparedPhoto prepared, {String? job}) async {
    if (!identical(prepared._source, this) || prepared._disposed) {
      throw const AppFailure('预览已失效，请重新生成。');
    }
    final result = await core.call('media.aiSave', {
      ..._input(prepared._token),
      'recipe': _recipe,
      'generatedSha': prepared._sha,
    }, job);
    if (result['sourceSha'] != sourceSha ||
        result['sha256'] != prepared._sha ||
        result['generated'] != true ||
        result['width'] != prepared.width ||
        result['height'] != prepared.height ||
        result['id'] is! String ||
        !_digest.hasMatch(result['id'] as String)) {
      throw const AppFailure('保存结果未能确认，请在照片版本中核对。');
    }
    return result;
  }
}

class AiPreparedPhoto {
  AiPreparedPhoto._(
    this._source,
    this._token,
    this.path,
    this._sha,
    this.width,
    this.height,
  );

  final AiRetouchPhoto _source;
  final String _token, _sha, path;
  final int width, height;
  bool _disposed = false;
  final _previewWidths = <int>{};

  /// Only use bytes from this specific native render or sanitized conversion.
  /// Applies the upload metadata policy to local AI crops as well as full renders.
  Future<Uint8List> readVerifiedJpeg({bool forUpload = true}) async {
    final failure = forUpload
        ? const AppFailure('发送用照片校验失败，未发送。')
        : const AppFailure('生成结果校验失败，已保留原来的效果。');
    final file = File(path);
    if (_disposed ||
        await FileSystemEntity.isLink(path) ||
        await file.length() > _maxBytes) {
      throw failure;
    }
    final bytes = await file.readAsBytes();
    if (_disposed ||
        bytes.length > _maxBytes ||
        sha256.convert(bytes).toString() != _sha ||
        !_cleanJpeg(bytes)) {
      throw failure;
    }
    return bytes;
  }

  // Decode close to the displayed pixel size until the first zoom. Keep the
  // full, validated file for zoom, replacement and export.
  int? previewWidth(Size viewport, double density) {
    if (viewport.isEmpty || !viewport.isFinite || _disposed) return null;
    final ratio =
        min(viewport.width / width, viewport.height / height) * density;
    if (ratio >= .8) return null;
    final target = max(1, (width * ratio).ceil());
    _previewWidths.add(target);
    return target;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final file = File(path);
    try {
      for (final width in _previewWidths) {
        await ResizeImage(FileImage(file), width: width).evict();
      }
      await FileImage(file).evict();
    } finally {
      await _discard(file);
    }
  }
}

// JPEGs from Bitmap.compress need no EXIF, XMP, IPTC or comment segments.
// Check before handing bytes to a provider, even if a future renderer changes.
bool _cleanJpeg(Uint8List data) {
  if (data.length < 12 ||
      data[0] != 0xff ||
      data[1] != 0xd8 ||
      data[data.length - 2] != 0xff ||
      data.last != 0xd9) {
    return false;
  }
  int pos = 2;
  while (pos + 3 < data.length) {
    if (data[pos++] != 0xff) return false;
    final marker = data[pos++];
    if (marker == 0xe1 || marker == 0xed || marker == 0xfe) return false;
    final size = data[pos] * 256 + data[pos + 1];
    if (size < 2 || pos + size > data.length - 2) return false;
    if (marker == 0xda) return true;
    pos += size;
  }
  return false;
}
