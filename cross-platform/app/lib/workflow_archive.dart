import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'creative_workflows.dart';
import 'domain.dart';

String workflowId() => List.generate(
  16,
  (_) => Random.secure().nextInt(256),
).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

/// Separate receipts keep large portable presets out of the settings document.
class WorkflowArchive {
  WorkflowArchive(this.store, this.kind) {
    if (!RegExp(r'^[a-z]+$').hasMatch(kind)) throw ArgumentError('kind');
  }
  final CreativeStore store;
  final String kind;
  static final _writes = <String, Future<void>>{};
  Directory get directory => Directory(
    p.join(
      store.file.parent.path,
      p.basenameWithoutExtension(store.file.path),
      kind,
    ),
  );
  File file(String id) {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const AppFailure('记录编号无效。');
    }
    return File(p.join(directory.path, '$id.json'));
  }

  Future<Json> _read(String id) async {
    store.check();
    final source = file(id);
    if (!await source.exists()) throw const AppFailure('记录已不存在。');
    if (await source.length() > 16 * 1024 * 1024) {
      throw const AppFailure('记录过大，无法读取。');
    }
    final data = object(jsonDecode(await source.readAsString()));
    store.check();
    if (data['schema'] != 1 || data['id'] != id) {
      throw const AppFailure('记录损坏，无法读取。');
    }
    return data;
  }

  Future<Json> read(String id) async {
    await _writes[directory.path];
    return _read(id);
  }

  Future<void> write(String id, Json data) => _serial(() async {
    final encoded = jsonEncode({...data, 'schema': 1, 'id': id});
    if (utf8.encode(encoded).length > 16 * 1024 * 1024) {
      throw const AppFailure('记录过大，请减少一次处理的照片数量。');
    }
    await directory.create(recursive: true);
    final temp = File('${file(id).path}.part');
    await temp.writeAsString(encoded, flush: true);
    store.check();
    await temp.rename(file(id).path);
  });
  Future<void> remove(String id) => _serial(() async {
    final source = file(id);
    if (await source.exists()) await source.delete();
  });
  Future<void> _serial(Future<void> Function() action) {
    final next = (_writes[directory.path] ?? Future<void>.value()).then((
      _,
    ) async {
      store.check();
      await action();
    });
    _writes[directory.path] = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return next;
  }

  Future<List<Json>> list() async {
    await _writes[directory.path];
    store.check();
    if (!await directory.exists()) return [];
    final result = <Json>[];
    await for (final entity in directory.list(followLinks: false)) {
      final id = p.basenameWithoutExtension(entity.path);
      if (entity is! File ||
          !RegExp(r'^[a-f0-9]{32}\.json$').hasMatch(p.basename(entity.path))) {
        continue;
      }
      try {
        result.add(await _read(id));
      } on AppFailure {
        /* Keep damaged receipts untouched. */
      } on FormatException {
        /* Keep damaged receipts untouched. */
      }
    }
    result.sort(
      (a, b) =>
          ((b['created'] as num?) ?? 0).compareTo((a['created'] as num?) ?? 0),
    );
    store.check();
    return result;
  }
}

bool workflowEqual(Object? a, Object? b) {
  Object? sorted(Object? value) {
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: sorted(value[key])};
    }
    if (value is List) return value.map(sorted).toList();
    return value;
  }

  return jsonEncode(sorted(a)) == jsonEncode(sorted(b));
}

class MatchHistory {
  MatchHistory(AppState state)
    : archive = WorkflowArchive(CreativeStore(state), 'matches');
  final WorkflowArchive archive;
  Future<int> undo(String id) async {
    final data = await archive.read(id);
    final photos = (data['photos'] as List? ?? []).map(object).toList();
    data['photos'] = photos;
    var count = 0;
    for (final row in photos) {
      if (row['undone'] == true) continue;
      archive.store.check();
      final state = archive.store.state;
      if (!state.photos.any((x) => x.path == row['path'])) continue;
      final args = {'owner': archive.store.owner, 'path': row['path']};
      final latest = await state.core.call('draft.load', args);
      archive.store.check();
      if (row['restoring'] is Map &&
          latest['sourceSha'] == row['sourceSha'] &&
          workflowEqual(latest['recipe'], row['restoring'])) {
        row['undone'] = true;
        row.remove('restoring');
        await archive.write(id, data);
        continue;
      }
      // Later edits and replaced originals are never overwritten by an old receipt.
      if (latest['sourceSha'] != row['sourceSha'] ||
          !workflowEqual(latest['recipe'], row['after'])) {
        continue;
      }
      var before = object(row['before']);
      if (row['bundle'] is Map) {
        final unpacked = await state.core.call('recipe.unpack', {
          ...args,
          'bundle': row['bundle'],
          'recipe': before,
        });
        archive.store.check();
        before = matchedDraft(unpacked, before);
      }
      row['restoring'] = before;
      await archive.write(id, data);
      await state.core.call('draft.save', {...args, 'recipe': before});
      archive.store.check();
      row['undone'] = true;
      row.remove('restoring');
      await archive.write(id, data);
      count++;
    }
    return count;
  }
}
