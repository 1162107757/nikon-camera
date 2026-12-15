import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/export_save.dart';
import 'package:huevia/export_settings_model.dart';
import 'package:path/path.dart' as p;

const _source = [1, 2, 3], _working = [4, 5, 6], _finished = [7, 8, 9];

// Only the native codec and system gallery are simulated. Files, content
// hashes, index commits, app restarts and export retries use the real code.
class _AlbumCore extends HueviaCore {
  _AlbumCore(String directory) {
    root = directory;
  }

  final exports = <Json>[], publications = <Json>[];
  List<int> output = _finished;
  bool failPublish = false, failInfo = false;

  @override
  Future<void> initialize() async {}

  @override
  Future<Json> gallerySavePermission() async => {'granted': true};

  @override
  Future<Json> call(String op, [Json data = const {}, String? jobId]) async {
    switch (op) {
      case 'ui.preferences.get':
      case 'account.current':
        return {};
      case 'library.list':
        return {'items': []};
      case 'media.info':
        if (failInfo) throw const AppFailure('无法登记成品');
        return {'width': 300, 'height': 200};
      case 'media.export':
        exports.add(data);
        final id = sha256.convert(output).toString();
        final file = File(p.join(root, 'photo-versions', '$id.jpg'));
        await file.parent.create(recursive: true);
        await file.writeAsBytes(output);
        return {'id': id, 'path': file.path};
      case 'gallery.publish':
        publications.add(data);
        if (failPublish) throw const AppFailure('相册空间不足');
        return {
          'published': true,
          'uri': 'content://media/external/images/media/1',
          'filename': '导出成片.jpg',
        };
      case 'files.publishExport':
        return {
          'published': true,
          'verified': true,
          'targetId': data['targetId'],
          'uri': 'content://documents/1',
          'filename': '导出成片.jpg',
        };
      default:
        throw StateError(op);
    }
  }
}

void main() {
  late _AlbumCore core;
  late AppState app;
  late Photo original, working;
  late AiPhotoSource source;
  late XFile originalFile;

  XFile input(String name, List<int> bytes) {
    final file = File(p.join(core.root, name))..writeAsBytesSync(bytes);
    return XFile(file.path);
  }

  Future<AppState> reopen() async {
    final state = AppState(core);
    addTearDown(state.dispose);
    await state.initialize();
    expect(state.failure, isNull);
    return state;
  }

  ExportSave save({String? targetId}) {
    final item = ExportItem(
      'current',
      '当前编辑',
      working,
      (Recipe()..setValue(3, 12)).data,
      {'sourceSha': sha256.convert(_working).toString()},
      {'quality': 85},
    );
    final queue = ExportSave(app, '', [item], targetId: targetId);
    addTearDown(queue.dispose);
    return queue;
  }

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('ai-album-');
    addTearDown(() => directory.delete(recursive: true));
    core = _AlbumCore(directory.path);
    app = await reopen();
    originalFile = input('原片.jpg', _source);
    original = await app.importPhoto(originalFile);
    source = AiPhotoSource(original, '', sha256.convert(_source).toString());
    working = await app.importPhoto(
      input('工作图.jpg', _working),
      aiSource: source,
    );
    expect(app.photos.single.path, original.path);
    expect(app.activeAiResult(original, '')?.path, working.path);
  });

  test(
    'ordinary imports and updates preserve hidden AI edits until undo',
    () async {
      final latest = await app.importPhoto(
        input('新配方.jpg', [20]),
        aiSource: source,
      );
      expect(app.photos.single.path, original.path);
      final other = input('风景.jpg', [21]);
      final landscape = await app.importPhoto(other);
      final path = await core.importFile(input('街拍.jpg', [22]), preset: false);
      final street = await app.registerPhoto(path, '街拍.jpg', {});
      await app.importPhoto(other, displayName: '山景.jpg');
      await app.updatePhoto(street, {'rating': 5});
      await app.savePhotos();

      final paths = [street.path, landscape.path, original.path];
      final restored = await reopen();
      expect(restored.photos.map((p) => p.path), paths);
      expect(restored.photos.first.info['rating'], 5);
      expect(restored.photos[1].name, '山景.jpg');
      expect(restored.activeAiResult(original, '')?.path, latest.path);
      expect(
        restored.activeAiResult(original, '', sourceSha: '0' * 64),
        isNull,
      );
      await restored.undoAiReplacement(working, source, isCurrent: () => true);
      expect(restored.activeAiResult(original, '')?.path, latest.path);
      await restored.undoAiReplacement(latest, source, isCurrent: () => true);
      final afterUndo = await reopen();
      expect(afterUndo.activeAiResult(original, ''), isNull);
      expect(afterUndo.photos.map((p) => p.path), paths);
      expect(File(original.path).readAsBytesSync(), _source);
    },
  );

  test(
    'removing and reimporting an original does not revive a hidden edit',
    () async {
      await app.removePhotos(
        {original.path},
        deleteOriginals: () async {
          await File(original.path).delete();
        },
      );
      expect(app.photos, isEmpty);
      final restored = await reopen();
      expect(restored.photos, isEmpty);
      final imported = await restored.importPhoto(originalFile);
      expect(imported.path, original.path);
      expect(restored.photos.single.path, original.path);
      expect(restored.activeAiResult(imported, ''), isNull);
    },
  );

  test(
    'only a confirmed retry adds the frozen final JPEG to the album',
    () async {
      final queue = save();
      core.failPublish = true;
      await queue.run();
      expect(queue.done, isFalse);
      expect(queue.items.single.receipt, isNull);
      expect(app.photos.single.path, original.path);
      expect((await reopen()).photos.single.path, original.path);
      final version = queue.items.single.version!['id'];
      expect(version, sha256.convert(_finished).toString());

      core.failPublish = false;
      core.output = [99];
      await queue.run();
      await queue.run();
      expect(queue.done, isTrue);
      expect(core.exports.single['path'], working.path);
      expect(core.publications, hasLength(2));
      expect(core.publications.last, core.publications.first);
      expect(core.publications.last['id'], version);
      expect(app.photos, hasLength(2));
      final exported = app.photos.first;
      expect(exported.name, '导出成片.jpg');
      expect(exported.path, isNot(working.path));
      expect(File(exported.path).readAsBytesSync(), _finished);
      expect(File(working.path).readAsBytesSync(), _working);
      final restored = await reopen();
      expect(restored.photos.map((p) => p.path), [
        exported.path,
        original.path,
      ]);
      expect(restored.activeAiResult(original, '')?.path, working.path);
    },
  );

  test(
    'exporting the working bytes twice exposes a single album entry',
    () async {
      core.output = _working;
      for (var i = 0; i < 2; i++) {
        final queue = save();
        await queue.run();
        expect(queue.done, isTrue);
        expect(app.photos.map((p) => p.path), [working.path, original.path]);
      }
      expect(core.publications, hasLength(2));
      final exported = app.photos.first;
      expect(AiPhotoSource.albumEntry(exported, app).path, working.path);
      expect(app.activeAiResult(original, '')?.path, working.path);
      await app.undoAiReplacement(working, source, isCurrent: () => true);
      final restored = await reopen();
      expect(restored.activeAiResult(original, ''), isNull);
      expect(restored.photos.map((p) => p.path), [working.path, original.path]);
    },
  );

  test(
    'local indexing failure never republishes a confirmed gallery save',
    () async {
      core.failInfo = true;
      final queue = save();
      await queue.run();
      expect(queue.done, isTrue);
      expect(queue.items.single.receipt?['published'], isTrue);
      expect(queue.items.single.receipt?['appAlbumUpdated'], isFalse);
      expect(app.photos.single.path, original.path);
      core.failInfo = false;
      await queue.run();
      expect(core.exports, hasLength(1));
      expect(core.publications, hasLength(1));
      final restored = await reopen();
      expect(restored.photos.single.path, original.path);
      expect(restored.activeAiResult(original, '')?.path, working.path);
    },
  );

  test('folder export leaves the AI working image out of the album', () async {
    final queue = save(targetId: 'b' * 32);
    await queue.run();
    expect(queue.done, isTrue);
    expect(core.publications, isEmpty);
    expect(app.photos.single.path, original.path);
    expect((await reopen()).photos.single.path, original.path);
  });
}
