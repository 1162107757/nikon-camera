import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';

import 'domain.dart';
import 'export_save.dart';
import 'export_album.dart';
import 'raw_reference.dart';
import 'raw_appearance.dart';

class BatchPhoto {
  BatchPhoto(this.row)
    : operation = List.generate(
        16,
        (_) => Random.secure().nextInt(256),
      ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final Json row;
  Photo? photo;
  // Keep the list entry for editing and naming. Only the frozen export may
  // read pixels and adjustments from its private AI result.
  Photo? aiResult;
  String? sourceSha;
  Json? recipe;
  String? output, error;
  String operation;
  Json? version, receipt;
  String phase = '等待处理';
}

/// A bounded, sequential queue. Each recipe is frozen before any export starts;
/// retries keep that recipe and never export a completed item twice.
class BatchExport extends ChangeNotifier {
  BatchExport(
    this.state,
    List<Json> rows, {
    required this.phone,
    this.currentEffects = false,
    this.presetBatch = false,
    this.journalScope,
  }) : owner = state.session['user']?['id'] as String? ?? '',
       items = rows.map(BatchPhoto.new).toList() {
    if (rows.isEmpty ||
        rows.length > 100 ||
        rows.map((row) => row['id']).toSet().length != rows.length) {
      throw const AppFailure('请选择 1–100 张不同的照片。');
    }
    state.addListener(accountChanged);
    restore();
  }
  final AppState state;
  final bool phone;
  final bool currentEffects;
  final bool presetBatch;
  final String? journalScope;
  final String owner;
  final List<BatchPhoto> items;
  bool busy = false, locked = false, stopped = false, accountInvalid = false;
  bool _alive = true;
  String? job, preset;
  Json? editorPreset;
  String? recoveryError;
  String size = 'full';
  int strength = 100;
  int _recipeBytes = 0;
  bool saveToGallery = false;
  bool _orderedFilename = true;
  String? targetId, targetName;
  String? albumPath;
  bool get publishesExternally => saveToGallery || targetId != null;
  Future<void> _writes = Future.value();
  File get journal => File(
    p.join(
      state.core.root,
      'batch-operations',
      '${sha256.convert(utf8.encode(jsonEncode([owner, phone, items.map((i) => i.row['id']).toList(), if (currentEffects) 'current-effects-v1', if (presetBatch) 'unified-preset-v1', if (journalScope != null) journalScope])))}.json',
    ),
  );
  int get published => items.where((item) => item.receipt != null).length;
  bool get done =>
      completed == items.length &&
      (!publishesExternally || published == items.length);
  void restore() {
    if (!p.isAbsolute(state.core.root)) return;
    try {
      final file = journal;
      if (!file.existsSync() || file.lengthSync() > 6 * 1024 * 1024) return;
      final value = object(jsonDecode(file.readAsStringSync()));
      if (value['owner'] != owner ||
          value['phone'] != phone ||
          value['schema'] != 1) {
        return;
      }
      final savedTargetId = value['targetId'] as String?;
      final savedAlbum = value['albumPath'] as String?;
      if (!validExportTarget(savedTargetId)) {
        throw const FormatException('无效的文件夹授权。');
      }
      if (!validExportAlbum(savedAlbum) ||
          savedAlbum != null &&
              (savedTargetId != null || value['saveToGallery'] != true)) {
        throw const FormatException('无效的手机相册位置。');
      }
      final rows = value['items'] as List;
      if (rows.length != items.length) return;
      for (var i = 0; i < rows.length; i++) {
        final row = object(rows[i]), item = items[i];
        if (row['id'] != item.row['id'] ||
            !RegExp(r'^[0-9a-f]{32}$')
                .hasMatch(row['operation'] as String? ?? '')) {
          return;
        }
        item.operation = row['operation'] as String;
        if (row['photo'] != null) {
          final photo = Photo.fromJson(object(row['photo']));
          if (p.isWithin(p.join(state.core.root, 'originals'), photo.path) &&
              File(photo.path).existsSync()) {
            item.photo = photo;
          }
        }
        if (row['recipe'] != null) item.recipe = object(row['recipe']);
        if (row['aiResult'] != null) {
          final result = Photo.fromJson(object(row['aiResult']));
          final sha = row['sourceSha'] as String?;
          if (!currentEffects ||
              item.recipe == null ||
              !p.isWithin(p.join(state.core.root, 'originals'), result.path) ||
              sha == null ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
            throw const FormatException('AI 编辑记录无效。');
          }
          item.aiResult = result;
          item.sourceSha = sha;
        }
        if (row['version'] != null) {
          final version = object(row['version']), output = version['path'];
          if (output is String &&
              p.isWithin(p.join(state.core.root, 'photo-versions'), output) &&
              File(output).existsSync()) {
            item.version = version;
            item.output = output;
          }
        }
        if (item.output != null && row['receipt'] != null) {
          final receipt = object(row['receipt']);
          if (savedAlbum == null ||
              receipt['albumPath'] == savedAlbum &&
                  receipt['verified'] == true) {
            item.receipt = receipt;
          }
        }
        item.phase = item.receipt != null
            ? (savedTargetId == null ? '已保存到系统相册' : '已保存到文件夹')
            : item.output != null
            ? '已保存成品'
            : '等待继续';
      }
      preset = value['preset'] as String?;
      editorPreset = value['editorPreset'] == null
          ? null
          : object(value['editorPreset']);
      strength = value['strength'] as int? ?? 100;
      size = value['size'] as String? ?? 'full';
      targetId = savedTargetId;
      targetName = savedTargetId == null
          ? null
          : value['targetName'] as String?;
      saveToGallery = targetId == null && value['saveToGallery'] == true;
      albumPath = savedAlbum;
      _orderedFilename = targetId != null || value['orderedFilename'] == true;
      locked = value['locked'] == true;
      _recipeBytes = items
          .where((i) => i.recipe != null)
          .fold(0, (v, i) => v + utf8.encode(jsonEncode(i.recipe)).length);
      if ((currentEffects || presetBatch) &&
          (done || value['completed'] == true)) {
        // A new export gesture snapshots today's edits. Completed earlier copies
        // remain immutable, while an unfinished task still resumes its frozen recipe.
        for (final item in items) {
          item.operation = BatchPhoto(item.row).operation;
          item.aiResult = null;
          item.sourceSha = null;
          item.recipe = item.version = item.receipt = null;
          item.output = item.error = null;
          item.phase = '等待处理';
        }
        _recipeBytes = 0;
        preset = null;
        editorPreset = null;
        locked = false;
        targetId = targetName = albumPath = null;
        saveToGallery = false;
      }
    } catch (_) {
      recoveryError = '上次批量任务记录无法完整读取，请核对保存位置后新建任务。';
      locked = true;
    }
  }

  Future<void> persist() {
    if (!p.isAbsolute(state.core.root)) {
      return Future.error(const AppFailure('应用存储尚未准备好。'));
    }
    final value = jsonEncode({
      'schema': 1,
      'owner': owner,
      'phone': phone,
      'preset': preset,
      if (editorPreset != null) 'editorPreset': editorPreset,
      'strength': strength,
      'size': size,
      'saveToGallery': saveToGallery,
      'orderedFilename': _orderedFilename,
      'targetId': ?targetId,
      'targetName': ?targetName,
      'albumPath': ?albumPath,
      'locked': locked,
      'completed': done,
      'items': [
        for (final i in items)
          {
            'id': i.row['id'],
            'operation': i.operation,
            'photo': i.photo?.toJson(),
            if (i.aiResult != null) ...{
              'aiResult': i.aiResult!.toJson(),
              'sourceSha': i.sourceSha,
            },
            'recipe': i.recipe,
            'version': i.version,
            'receipt': i.receipt,
          },
      ],
    });
    final file = journal;
    final next = _writes.then((_) async {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.part');
      await temp.writeAsString(value, flush: true);
      await temp.rename(file.path);
    });
    _writes = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  void invalidateRecipe(BatchPhoto item) {
    if (locked) return;
    if (item.recipe != null) {
      _recipeBytes -= utf8.encode(jsonEncode(item.recipe)).length;
    }
    item.recipe = null;
    item.aiResult = null;
    item.sourceSha = null;
    changed();
  }

  Future<void> newTask() async {
    if (busy || accountInvalid) return;
    for (final item in items) {
      item.operation = List.generate(
        16,
        (_) => Random.secure().nextInt(256),
      ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      item.aiResult = null;
      item.sourceSha = null;
      item.recipe = item.version = item.receipt = null;
      item.output = item.error = null;
      item.phase = '等待处理';
    }
    _recipeBytes = 0;
    targetId = targetName = null;
    albumPath = null;
    _orderedFilename = true;
    recoveryError = null;
    editorPreset = null;
    locked = false;
    stopped = false;
    await persist();
    changed();
  }

  int get completed => items.where((item) => item.output != null).length;
  int get failed => items.where((item) => item.error != null).length;
  void changed() {
    if (_alive) notifyListeners();
  }

  void accountChanged() {
    if (state.session['logoutPending'] == true ||
        (state.session['user']?['id'] as String? ?? '') != owner) {
      accountInvalid = true;
      unawaited(cancel());
    }
  }

  void check() {
    if (!_alive || stopped) throw const AppFailure('批量处理已停止。');
    if (accountInvalid ||
        state.session['logoutPending'] == true ||
        (state.session['user']?['id'] as String? ?? '') != owner) {
      throw const AppFailure('账号已改变，请重新选择照片。');
    }
  }

  Future<Json> call(String operation, Json payload) async {
    check();
    final identity = 'batch-${DateTime.now().microsecondsSinceEpoch}';
    job = identity;
    try {
      return await state.core.call(operation, payload, identity);
    } finally {
      if (job == identity) job = null;
    }
  }

  Future<void> cancel() async {
    stopped = true;
    final identity = job;
    changed();
    if (identity != null) {
      try {
        await state.core.cancel(identity);
      } catch (_) {
        /* The next boundary also checks the stopped flag. */
      }
    }
  }

  Future<void> prepare(BatchPhoto item) async {
    if (item.photo == null) {
      if (phone) {
        item.phase = '导入原图';
        changed();
        final result = await call('gallery.import', {
          'id': item.row['id'],
          'batchSelection': true,
        });
        check();
        final info = await call('media.info', {'path': result['path']});
        check();
        item.photo = await state.registerPhoto(
          result['path'] as String,
          result['name'] as String,
          info,
        );
        item.photo = await state.linkPhonePhoto(item.photo!, item.row);
      } else {
        item.photo = state.photos.firstWhere(
          (photo) => photo.path == item.row['id'],
          orElse: () => throw const AppFailure('照片已不在应用相册中。'),
        );
      }
    }
    if (item.photo!.info['raw'] == true) {
      final working = state.workingPhotoFor(item.photo!);
      if (working != null && await File(working.path).exists()) {
        item.photo = working;
      }
    }
    if (item.photo!.info['raw'] == true) {
      final raw = item.photo!;
      item.phase =
          isCameraOriginalSettings(
            rawAppearanceSettings(raw.info['lastDevelopment']),
          )
          ? '读取机内效果'
          : '显影 RAW';
      changed();
      final reference = RawJpegReference.restore(raw.info, state.core.root);
      String? temporary;
      try {
        final result = await call('media.rawDevelop', {
          'path': raw.path,
          'owner': owner,
          if (reference != null) 'reference': reference.payload,
          'settings': rawAppearanceSettings(raw.info['lastDevelopment']),
        });
        temporary = result['path'] as String;
        check();
        final working = await state.importPhoto(
          XFile(temporary),
          displayName: '${p.basenameWithoutExtension(raw.name)}.jpg',
        );
        check();
        item.photo = await state.updatePhoto(working, {
          'rawSource': raw.path,
          'rawSourceSha': result['sourceSha'],
          'development': result['settings'],
          'rawColorStatus': result['rawColorStatus'],
          if (result['editingBase'] != null)
            'editingBase': result['editingBase'],
          if (result['cameraJpegSha'] != null)
            'cameraJpegSha': result['cameraJpegSha'],
        });
        await state.updatePhoto(raw, {'lastDevelopment': result['settings']});
      } finally {
        if (temporary != null &&
            p.isWithin(p.join(state.core.root, 'raw-editor'), temporary)) {
          try {
            await File(temporary).delete();
          } on FileSystemException {
            /* disposable */
          }
        }
      }
    }
    if (item.recipe == null) {
      if (editorPreset != null) {
        final prepared = await call('editor.prepare', {
          'path': item.photo!.path,
          'owner': owner,
          'preset': editorPreset,
        });
        check();
        if (prepared['id'] != preset) throw const AppFailure('预设身份已变化，请重新选择。');
      }
      item.phase = '读取编辑';
      changed();
      final original = item.photo!;
      if (currentEffects) {
        await state.core.waitForClosingDraft(original.path, owner);
      }
      var saved = await call('draft.load', {
        'path': original.path,
        'owner': owner,
      });
      check();
      Photo? ai;
      if (currentEffects && state.activeAiResult(original, owner) != null) {
        final sha = saved['sourceSha'] as String?;
        ai = sha == null
            ? null
            : state.activeAiResult(original, owner, sourceSha: sha);
        if (ai == null) {
          throw const AppFailure('原片已变化，请重新确认 AI 编辑结果。');
        }
        await state.core.waitForClosingDraft(ai.path, owner);
        saved = await call('draft.load', {'path': ai.path, 'owner': owner});
        check();
        if (!RegExp(r'^[0-9a-f]{64}$')
            .hasMatch(saved['sourceSha'] as String? ?? '')) {
          throw const AppFailure('AI 编辑结果无法校验，请重新打开照片。');
        }
      }
      item.sourceSha = saved['sourceSha'] as String?;
      final recipe = saved['recipe'] == null
          ? Recipe().data
          : object(saved['recipe']);
      final encoded = jsonEncode({
        ...recipe,
        if (preset != null) 'presetId': preset,
        if (preset != null) 'strength': strength,
      });
      final bytes = utf8.encode(encoded).length;
      if (bytes > 1024 * 1024 || _recipeBytes + bytes > 4 * 1024 * 1024) {
        throw const AppFailure('本批次编辑数据较多，请返回并减少选择的照片数量。');
      }
      item.recipe = object(jsonDecode(encoded));
      item.aiResult = ai;
      _recipeBytes += bytes;
    }
  }

  Future<void> run({
    String? presetId,
    Json? onlinePreset,
    int amount = 100,
    String exportSize = 'full',
    bool systemAlbum = false,
    String? targetId,
    String? targetName,
    String? albumPath,
  }) async {
    if (busy || accountInvalid || done) return;
    if (recoveryError != null) throw AppFailure(recoveryError!);
    if (!locked) {
      if (currentEffects && presetId != null) {
        throw const AppFailure('当前效果导出会保留各张照片的编辑。');
      }
      if (presetBatch && (presetId == null || presetId.isEmpty)) {
        throw const AppFailure('请先选择要套用的预设。');
      }
      if (onlinePreset != null &&
          (onlinePreset['sha256'] != presetId ||
              jsonEncode(onlinePreset).length > 64 * 1024)) {
        throw const AppFailure('在线预设记录无效，请刷新后重试。');
      }
      if (amount < 0 ||
          amount > 100 ||
          !['full', 'share'].contains(exportSize)) {
        throw const AppFailure('批量导出设置无效。');
      }
      if (!validExportTarget(targetId)) {
        throw const AppFailure('文件夹授权记录无效，请重新选择。');
      }
      if (!validExportAlbum(albumPath) ||
          albumPath != null && (targetId != null || !systemAlbum)) {
        throw const AppFailure('手机相册位置无效，请重新选择。');
      }
      preset = presetId;
      editorPreset = onlinePreset == null
          ? null
          : object(jsonDecode(jsonEncode(onlinePreset)));
      strength = amount;
      size = exportSize;
      saveToGallery = targetId == null && systemAlbum;
      this.targetId = targetId;
      this.targetName = targetId == null ? null : targetName;
      this.albumPath = albumPath;
      _orderedFilename = true;
      locked = true;
    }
    stopped = false;
    busy = true;
    changed();
    try {
      if (saveToGallery) {
        final access = await state.core.gallerySavePermission();
        check();
        if (access['granted'] != true) {
          throw const AppFailure('请允许保存照片到系统相册后重试。');
        }
      }
      // Snapshot all recipes first, so edits made during a long export cannot
      // silently change the later members of this batch.
      for (final item in items.where((item) => item.output == null)) {
        check();
        item.error = null;
        try {
          await prepare(item);
        } catch (failure) {
          if (stopped || accountInvalid || !_alive) break;
          item.error = '$failure';
          item.phase = '未完成';
          changed();
        }
      }
      await persist();
      for (final item in items.where(
        (item) => item.output == null && item.error == null,
      )) {
        check();
        item.phase = '导出 JPEG';
        changed();
        try {
          final input = item.aiResult ?? item.photo!;
          if (item.aiResult != null && !await File(input.path).exists()) {
            throw const AppFailure('本次导出的 AI 编辑结果已不可用，请新建任务。');
          }
          final result = await call('media.export', {
            'path': input.path,
            ...exportLocationArguments(input),
            if (item.aiResult != null) ...{
              'snapshot': true,
              'expectedSourceSha': item.sourceSha,
            },
            'recipe': item.recipe!,
            'owner': owner,
            'size': size,
          });
          item.output = result['path'] as String;
          item.version = object(result);
          item.phase = '已保存成品';
          await persist();
          changed();
        } catch (failure) {
          if (stopped || accountInvalid || !_alive) break;
          item.error = '$failure';
          item.phase = '未完成';
          changed();
        }
      }
      if (publishesExternally) {
        for (final item in items.where(
          (i) => i.version != null && i.receipt == null,
        )) {
          check();
          item.error = null;
          item.phase = this.targetId == null ? '保存到系统相册' : '保存到文件夹';
          changed();
          try {
            await persist();
            final receipt = await publishExport(
              call,
              owner: owner,
              version: item.version!['id'],
              originalName: item.photo!.name,
              operation: item.operation,
              targetId: this.targetId,
              albumPath: this.albumPath,
              orderedFilename: _orderedFilename,
            );
            check();
            item.receipt = receipt;
            item.phase = this.targetId == null ? '已保存到系统相册' : '已保存到文件夹';
            if (currentEffects && this.targetId == null) {
              // A confirmed gallery write must never be retried because the
              // secondary, local album index could not be updated.
              var indexed = false;
              try {
                indexed = await state.recordAiAlbumExport(
                  item.aiResult ?? item.photo!,
                  item.version!,
                  receipt,
                  owner,
                );
              } catch (_) {
                // The saved photo is still available in the phone gallery.
              }
              if (!indexed) {
                receipt['appAlbumUpdated'] = false;
                item.phase = '已保存到手机相册，应用相册未更新';
              }
            }
            await persist();
            changed();
          } catch (failure) {
            if (stopped || accountInvalid || !_alive) break;
            item.error = '$failure';
            item.phase = this.targetId == null ? '相册保存未完成' : '文件夹保存未完成';
            changed();
            break;
          }
        }
      }
      if (presetBatch && done && strength > 0) {
        state.reportPresetActivity(preset, 'use');
      }
    } on AppFailure {
      if (!stopped && !accountInvalid && _alive) rethrow;
    } finally {
      busy = false;
      changed();
    }
  }

  @override
  void dispose() {
    _alive = false;
    state.removeListener(accountChanged);
    unawaited(cancel());
    super.dispose();
  }
}
