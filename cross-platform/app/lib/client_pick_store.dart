import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'domain.dart' show AppFailure;

enum ClientMark { picked, pending }

/// Keys are Photo.starKey values. Confirmation is a snapshot, so editing the
/// current picks never changes the last list handed back to the photographer.
class ClientPickRecord {
  const ClientPickRecord({
    this.marks = const {},
    this.confirmed,
    this.confirmedAt,
  });

  final Map<String, ClientMark> marks;
  final Set<String>? confirmed;
  final DateTime? confirmedAt;
}

/// One private file per account and shoot. No source paths or camera files
/// are copied into the record, and photographer stars are never written.
class ClientPickStore {
  ClientPickStore({
    required this._root,
    required String owner,
    required String projectId,
    this.isCurrent,
  }) : _scope = sha256
           .convert(utf8.encode(jsonEncode([owner, projectId])))
           .toString(),
       _hasProject = projectId.trim().isNotEmpty;

  final String _scope, _root;
  final bool _hasProject;
  final bool Function()? isCurrent;
  late final _file = File(p.join(_root, 'client-picks', '$_scope.json'));
  static final _queues = <String, Future<void>>{};
  static final _key = RegExp(r'^f:[a-f0-9]{64}$');
  static const _limit = 16 * 1024 * 1024;
  static const _invalid = AppFailure('本地选片记录损坏或版本不受支持，原记录已保留。');

  void _check() {
    if (_root.isEmpty || !_hasProject || isCurrent?.call() == false) {
      throw const AppFailure('请重新打开当前账号的拍摄项目。');
    }
  }

  // Serialize across page instances too. A failed write must not poison a
  // later retry, and a reopened project must wait for outstanding writes.
  Future<T> _serial<T>(Future<T> Function() action) {
    final path = _file.path;
    final next = (_queues[path] ?? Future<void>.value()).then((_) async {
      _check();
      return action();
    });
    final tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _queues[path] = tail;
    tail.whenComplete(() {
      if (identical(_queues[path], tail)) _queues.remove(path);
    });
    return next;
  }

  Future<ClientPickRecord> read() => _serial(() async {
    try {
      final size = await _file.length();
      if (size > _limit) throw _invalid;
      final data = jsonDecode(await _file.readAsString());
      _check();
      if (data is! Map<String, dynamic> ||
          data['schema'] != 1 ||
          data['scope'] != _scope ||
          data['marks'] is! Map<String, dynamic>) {
        throw _invalid;
      }
      final marks = <String, ClientMark>{};
      for (final entry in (data['marks'] as Map<String, dynamic>).entries) {
        if (!_key.hasMatch(entry.key)) throw _invalid;
        marks[entry.key] = switch (entry.value) {
          'picked' => ClientMark.picked,
          'pending' => ClientMark.pending,
          _ => throw _invalid,
        };
      }
      final photos = data['confirmed'], stamp = data['confirmedAt'];
      if (photos == null && stamp == null) {
        return ClientPickRecord(marks: Map.unmodifiable(marks));
      }
      if (photos is! List || stamp is! String) throw _invalid;
      final confirmed = <String>{};
      for (final id in photos) {
        if (id is! String || !_key.hasMatch(id) || !confirmed.add(id)) {
          throw _invalid;
        }
      }
      final at = DateTime.tryParse(stamp);
      if (at == null || at.toUtc().toIso8601String() != stamp) throw _invalid;
      return ClientPickRecord(
        marks: Map.unmodifiable(marks),
        confirmed: Set.unmodifiable(confirmed),
        confirmedAt: at.toLocal(),
      );
    } on PathNotFoundException {
      _check();
      return const ClientPickRecord();
    } on FormatException {
      throw _invalid;
    } on FileSystemException {
      throw const AppFailure('无法读取平板上的选片记录，请稍后重试。');
    }
  });

  Future<void> write(ClientPickRecord data) async {
    _check();
    // Capture the complete snapshot before yielding to any queued operation.
    if ((data.confirmed == null) != (data.confirmedAt == null) ||
        !data.marks.keys.every(_key.hasMatch) ||
        !(data.confirmed?.every(_key.hasMatch) ?? true)) {
      throw const AppFailure('选片信息不完整，请重新选择。');
    }
    final bytes = utf8.encode(
      jsonEncode({
        'schema': 1,
        'scope': _scope,
        'marks': data.marks.map((key, value) => MapEntry(key, value.name)),
        'confirmed': data.confirmed?.toList(),
        'confirmedAt': data.confirmedAt?.toUtc().toIso8601String(),
      }),
    );
    if (bytes.length > _limit) throw const AppFailure('本项目的选片记录过大，无法保存。');
    await _serial(() async {
      final temp = File('${_file.path}.part');
      try {
        await _file.parent.create(recursive: true);
        await temp.writeAsBytes(bytes, flush: true);
        _check();
        await temp.rename(_file.path);
      } on FileSystemException {
        throw const AppFailure('选片保存失败，请检查本机剩余空间后重试。');
      } finally {
        try {
          if (await temp.exists()) await temp.delete();
        } on FileSystemException {
          // A stale partial file is ignored on read and replaced on retry.
        }
      }
    });
  }
}
