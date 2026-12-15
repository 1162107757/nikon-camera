import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'creative_workflows.dart';
import 'domain.dart';

final _sha256 = RegExp(r'^[a-f0-9]{64}$');
final _slot = RegExp(r'^C[1-9]$');
final _operationId = RegExp(r'^[a-zA-Z0-9:_-]{1,128}$');
final _jpeg = RegExp(r'^[a-f0-9]{64}\.jpg$');
final _stamp = RegExp(
  r'^(\d{4})[-:]?(\d{2})[-:]?(\d{2})[T ](\d{2}):?(\d{2}):?(\d{2})'
  r'(\.\d+)?\s*(Z|[+-]\d{2}:?\d{2})?$',
);

/// The source file is identified by its bytes, including for a public preset
/// whose catalog identifier is independent of the file revision.
String cameraTrialPresetSha(Preset preset) {
  final file = preset.data['file'];
  for (final value in [
    preset.data['sha256'],
    if (file is Map) file['sha256'],
    preset.data['id'],
  ]) {
    if (value is String && _sha256.hasMatch(value)) return value;
  }
  return '';
}

class CameraTrialWrite {
  CameraTrialWrite({
    required this.id,
    required this.presetSha,
    required this.presetName,
    required this.format,
    required this.cameraId,
    required this.model,
    required this.slot,
    required this.writtenAt,
    List<String> photoCameraIds = const [],
    Json conversion = const {},
    this.supersededAt,
  }) : photoCameraIds = List.unmodifiable(photoCameraIds),
       conversion = Map.unmodifiable(workflowCopy(conversion));

  final String id, presetSha, presetName, format, cameraId, model, slot;
  final DateTime writtenAt;
  final List<String> photoCameraIds;
  final Json conversion;
  final DateTime? supersededAt;

  Json _json() => {
    'id': id,
    'presetSha': presetSha,
    'presetName': presetName,
    'format': format,
    'cameraId': cameraId,
    'model': model,
    'slot': slot,
    'writtenAt': writtenAt.millisecondsSinceEpoch,
    'photoCameraIds': photoCameraIds,
    'conversion': conversion,
  };

  factory CameraTrialWrite._read(Json data, {DateTime? supersededAt}) =>
      CameraTrialWrite(
        id: data['id'] as String,
        presetSha: data['presetSha'] as String,
        presetName: data['presetName'] as String,
        format: data['format'] as String,
        cameraId: data['cameraId'] as String,
        model: data['model'] as String,
        slot: data['slot'] as String,
        writtenAt: DateTime.fromMillisecondsSinceEpoch(
          data['writtenAt'] as int,
        ),
        photoCameraIds: List<String>.from(data['photoCameraIds'] as List),
        conversion: object(data['conversion']),
        supersededAt: supersededAt,
      );
}

class CameraTrialSample {
  const CameraTrialSample({
    required this.write,
    required this.filename,
    required this.sha,
    required this.capturedAt,
    required this.savedAt,
  });

  final CameraTrialWrite write;
  final String filename, sha;
  final DateTime? capturedAt;
  final DateTime savedAt;
  String get id => '${write.id}:$sha';

  Json _json() => {
    'write': write._json(),
    'filename': filename,
    'sha': sha,
    'capturedAt': capturedAt?.millisecondsSinceEpoch,
    'savedAt': savedAt.millisecondsSinceEpoch,
  };

  factory CameraTrialSample._read(Json data) => CameraTrialSample(
    write: CameraTrialWrite._read(object(data['write'])),
    filename: data['filename'] as String,
    sha: data['sha'] as String,
    capturedAt: _epoch(data['capturedAt']),
    savedAt: DateTime.fromMillisecondsSinceEpoch(data['savedAt'] as int),
  );
}

class CameraTrialCollection {
  const CameraTrialCollection({this.pending, this.samples = const []});
  final CameraTrialWrite? pending;
  final List<CameraTrialSample> samples;
}

DateTime? _epoch(Object? value) => value is int && value > 0
    ? DateTime.fromMillisecondsSinceEpoch(value)
    : null;

DateTime? _cameraStamp(Object? value, {required bool requireOffset}) {
  if (value is! String) return null;
  final parts = _stamp.firstMatch(value.trim());
  if (parts == null || (requireOffset && parts[8] == null)) return null;
  final year = int.parse(parts[1]!);
  final month = int.parse(parts[2]!);
  final day = int.parse(parts[3]!);
  final hour = int.parse(parts[4]!);
  final minute = int.parse(parts[5]!);
  final second = int.parse(parts[6]!);
  if (year == 0 ||
      hour > 23 ||
      minute > 59 ||
      second > 59 ||
      DateTime.utc(year, month, day).month != month ||
      DateTime.utc(year, month, day).day != day) {
    return null;
  }
  return DateTime.tryParse(
    '${parts[1]}-${parts[2]}-${parts[3]}T${parts[4]}:${parts[5]}:${parts[6]}'
    '${parts[7] ?? ''}${parts[8] ?? ''}',
  )?.toLocal();
}

DateTime? cameraTrialCaptureTime(Photo photo) =>
    _cameraStamp(
      _photoCameraSource(photo)?['capturedAt'],
      requireOffset: false,
    ) ??
    _cameraStamp(photo.info['capturedAt'], requireOffset: false);

Map? _photoCameraSource(Photo photo) {
  final source = photo.info['cameraSource'];
  return source is Map ? source : null;
}

bool cameraTrialAccepts(Photo photo, CameraTrialWrite write) {
  final source = _photoCameraSource(photo);
  if (source == null) return false;
  final cameraId = source['cameraId'];
  if (source['trusted'] != true ||
      cameraId is! String ||
      !_sha256.hasMatch(cameraId) ||
      (write.cameraId != cameraId &&
          !write.photoCameraIds.contains(cameraId)) ||
      photo.info['raw'] == true ||
      !_jpeg.hasMatch(p.basename(photo.path))) {
    return false;
  }
  final received =
      _epoch(source['receivedAt']) ?? _epoch(photo.info['addedAt']);
  if (received != null && received.isBefore(write.writtenAt)) return false;
  final replaced = write.supersededAt;
  if (replaced == null || (received != null && received.isBefore(replaced))) {
    return true;
  }
  // EXIF timestamps without a UTC offset are useful for display only. For a
  // superseded slot, later downloads require an offset-bearing camera receipt.
  final captured = _cameraStamp(source['capturedAt'], requireOffset: true);
  return captured != null &&
      !captured.isBefore(write.writtenAt) &&
      captured.isBefore(replaced);
}

class _TrialMutation {
  const _TrialMutation(
    this.id,
    this.cameraId,
    this.slot,
    this.verifiedAt,
    this.write,
  );

  final String id, cameraId, slot;
  final DateTime verifiedAt;
  final Json? write;

  Json _json() => {
    'id': id,
    'cameraId': cameraId,
    'slot': slot,
    'verifiedAt': verifiedAt.millisecondsSinceEpoch,
    if (write != null) 'write': write,
  };

  factory _TrialMutation._read(Json row) => _TrialMutation(
    row['id'] as String,
    row['cameraId'] as String,
    row['slot'] as String,
    DateTime.fromMillisecondsSinceEpoch(row['verifiedAt'] as int),
    row['write'] == null ? null : object(row['write']),
  );
}

class _TrialRecords {
  _TrialRecords(this.mutations, this.samples);
  final List<_TrialMutation> mutations;
  final List<CameraTrialSample> samples;

  CameraTrialWrite writeAt(int index) {
    final mutation = mutations[index];
    // The next verified change in the same slot bounds an older trial,
    // including overwrites from a file and successful deletions.
    final later = mutations
        .skip(index + 1)
        .where(
          (row) =>
              row.cameraId == mutation.cameraId && row.slot == mutation.slot,
        );
    return CameraTrialWrite._read(
      mutation.write!,
      supersededAt: later.firstOrNull?.verifiedAt,
    );
  }

  Json _json() => {
    'schema': 1,
    'mutations': mutations.map((row) => row._json()).toList(),
    'samples': samples.map((row) => row._json()).toList(),
  };
}

/// Private account-scoped trial records and content-addressed image copies.
class CameraTrialStore {
  CameraTrialStore(AppState state) : _scope = CreativeStore(state);
  final CreativeStore _scope;
  static final changes = ValueNotifier<int>(0);
  static final _writes = <String, Future<void>>{};
  static const _metadataLimit = 4 * 1024 * 1024;
  bool get current => _scope.current && _scope.state.core.root.isNotEmpty;

  Directory get _directory => Directory(
    p.join(
      _scope.file.parent.path,
      p.basenameWithoutExtension(_scope.file.path),
      'camera-trials',
    ),
  );
  File get _recordFile => File(p.join(_directory.path, 'records.json'));

  File fileFor(CameraTrialSample sample) {
    _check();
    if (!_sha256.hasMatch(sample.sha)) {
      throw const AppFailure('试拍照片标识无效。');
    }
    return File(p.join(_directory.path, '${sample.sha}.jpg'));
  }

  void _check() {
    _scope.check();
    if (_scope.state.core.root.isEmpty) {
      throw const AppFailure('应用尚未准备好。');
    }
  }

  Future<_TrialRecords> _read() async {
    _check();
    final file = _recordFile;
    if (!await file.exists()) return _TrialRecords([], []);
    if (await file.length() > _metadataLimit) {
      throw const AppFailure('试拍记录过大，无法读取。');
    }
    try {
      final data = object(jsonDecode(await file.readAsString()));
      _check();
      if (data['schema'] != 1) throw const FormatException();
      return _TrialRecords(
        (data['mutations'] as List)
            .map((row) => _TrialMutation._read(object(row)))
            .toList(),
        (data['samples'] as List)
            .map((row) => CameraTrialSample._read(object(row)))
            .toList(),
      );
    } on FormatException {
      throw const AppFailure('试拍记录无法读取。');
    } on TypeError {
      throw const AppFailure('试拍记录无法读取。');
    }
  }

  Future<void> _commit(_TrialRecords records) async {
    final encoded = utf8.encode(jsonEncode(records._json()));
    if (encoded.length > _metadataLimit) {
      throw const AppFailure('试拍记录已达到容量上限。');
    }
    final target = _recordFile;
    await target.parent.create(recursive: true);
    final temporary = File('${target.path}.part');
    try {
      await temporary.writeAsBytes(encoded, flush: true);
      _check();
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    changes.value++;
  }

  Future<T> _serial<T>(Future<T> Function() operation) {
    _check();
    final path = _recordFile.path;
    final previous = _writes[path] ?? Future<void>.value();
    final next = previous.then((_) async {
      _check();
      return operation();
    });
    final tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _writes[path] = tail;
    tail.whenComplete(() {
      if (identical(_writes[path], tail)) _writes.remove(path);
    });
    return next;
  }

  Future<void> recordSlot({
    required String operationId,
    required String cameraId,
    required String slot,
    required DateTime verifiedAt,
    CameraTrialWrite? write,
  }) => _serial(() async {
    if (!_operationId.hasMatch(operationId) ||
        !_sha256.hasMatch(cameraId) ||
        !_slot.hasMatch(slot) ||
        (write != null &&
            (write.id != operationId ||
                write.cameraId != cameraId ||
                write.slot != slot ||
                !_sha256.hasMatch(write.presetSha) ||
                write.photoCameraIds.any((id) => !_sha256.hasMatch(id))))) {
      throw const AppFailure('机身试拍的写入记录无效。');
    }
    final records = await _read();
    if (records.mutations.any((row) => row.id == operationId)) return;
    final index = records.mutations.indexWhere(
      (row) => row.verifiedAt.isAfter(verifiedAt),
    );
    final mutation = _TrialMutation(
      operationId,
      cameraId,
      slot,
      verifiedAt,
      write?._json(),
    );
    records.mutations.insert(
      index < 0 ? records.mutations.length : index,
      mutation,
    );
    await _commit(records);
  });

  Future<CameraTrialCollection> read(String presetSha) async {
    if (!_sha256.hasMatch(presetSha)) return const CameraTrialCollection();
    await _writes[_recordFile.path];
    final records = await _read();
    _check();
    final samples = records.samples.reversed
        .where((sample) => sample.write.presetSha == presetSha)
        .toList(growable: false);
    final index = records.mutations.lastIndexWhere(
      (row) => row.write?['presetSha'] == presetSha,
    );
    final pending =
        index < 0 ||
            samples.any(
              (sample) => sample.write.id == records.mutations[index].id,
            )
        ? null
        : records.writeAt(index);
    return CameraTrialCollection(pending: pending, samples: samples);
  }

  Future<CameraTrialWrite?> findWrite(String id) async {
    await _writes[_recordFile.path];
    final records = await _read();
    _check();
    final index = records.mutations.indexWhere((row) => row.id == id);
    if (index < 0 || records.mutations[index].write == null) return null;
    return records.writeAt(index);
  }

  Future<CameraTrialSample> save(
    CameraTrialWrite write,
    Photo photo,
  ) => _serial(() async {
    final records = await _read();
    final index = records.mutations.indexWhere(
      (row) => row.id == write.id && row.write?['presetSha'] == write.presetSha,
    );
    if (index < 0) throw const AppFailure('试拍记录已不存在。');
    final active = records.writeAt(index);
    final digest = p.basenameWithoutExtension(photo.path);
    final previous = records.samples
        .where((sample) => sample.write.id == active.id && sample.sha == digest)
        .firstOrNull;
    if (previous != null && await fileFor(previous).exists()) return previous;
    if (!cameraTrialAccepts(photo, active)) {
      throw const AppFailure('请选择可核对为本次试拍的原始 JPEG。');
    }
    final originals = p.join(_scope.state.core.root, 'originals');
    final source = File(photo.path);
    if (!p.isWithin(originals, source.path) || !await source.exists()) {
      throw const AppFailure('原始 JPEG 已不可用，请刷新后重新选择。');
    }
    final sample =
        previous ??
        CameraTrialSample(
          write: active,
          filename: photo.name,
          sha: digest,
          capturedAt: cameraTrialCaptureTime(photo),
          savedAt: DateTime.now(),
        );
    final target = fileFor(sample);
    final created = !await target.exists();
    if (created) await _copy(source, target, digest);
    try {
      if (previous == null) {
        records.samples.add(sample);
        await _commit(records);
      } else {
        changes.value++;
      }
      return sample;
    } catch (_) {
      if (created && await target.exists()) await target.delete();
      rethrow;
    }
  });

  Future<void> _copy(File source, File target, String digest) async {
    await target.parent.create(recursive: true);
    final temporary = File('${target.path}.part');
    try {
      final signature = await source
          .openRead(0, 3)
          .expand((bytes) => bytes)
          .toList();
      if (!listEquals(signature, const [0xff, 0xd8, 0xff])) {
        throw const AppFailure('试拍只能保存原始 JPEG。');
      }
      await source.copy(temporary.path);
      if ((await sha256.bind(temporary.openRead()).first).toString() !=
          digest) {
        throw const AppFailure('原始 JPEG 已变化，请刷新后重新选择。');
      }
      _check();
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}
