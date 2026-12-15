import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'batch_export.dart';
import 'domain.dart';
import 'workflow_analysis.dart';
import 'workflow_archive.dart';

Json workflowCopy(Json data) => object(jsonDecode(jsonEncode(data)));

/// Portable colour recipes exclude photo-bound edits. During a colour match,
/// keep the target's own masks and AI patches instead of the portable copy.
Json matchedDraft(Json unpacked, Json target) {
  final result = object(unpacked['recipe'])..remove('localData');
  if (target.containsKey('localData')) {
    result['localData'] = target['localData'];
  }
  return result;
}

/// Owner-scoped settings; serialized atomic writes never replace another owner's records.
class CreativeStore {
  CreativeStore(this.state) : owner = state.signedInOwner;
  final AppState state;
  final String owner;
  static final _writes = <String, Future<void>>{};
  static final _jobChanges = Expando<Map<String, ValueNotifier<int>>>();
  ValueNotifier<int> get captureChanges =>
      (_jobChanges[state] ??= {})[owner] ??= ValueNotifier(0);
  bool get current =>
      state.signedInOwner == owner && state.session['logoutPending'] != true;
  File get file => File(
    p.join(
      state.core.root,
      'creative-workflows',
      '${sha256.convert(utf8.encode(owner))}.json',
    ),
  );
  void check() {
    if (!current) throw const AppFailure('账号已改变，请重新打开此功能。');
  }

  Future<Json> read() async {
    check();
    await _writes[file.path];
    check();
    if (!await file.exists()) return {'schema': 1};
    if (await file.length() > 2 * 1024 * 1024) {
      throw const AppFailure('功能设置过大，请重新保存。');
    }
    final result = object(jsonDecode(await file.readAsString()));
    check();
    if (result['schema'] != 1) throw const AppFailure('功能设置版本不受支持。');
    return result;
  }

  Future<void> update(void Function(Json) mutation) {
    final path = file.path, previous = _writes[path] ?? Future<void>.value();
    final next = previous.then((_) async {
      check();
      Json data = {'schema': 1};
      if (await file.exists()) {
        if (await file.length() > 2 * 1024 * 1024) {
          throw const AppFailure('功能设置过大。');
        }
        data = object(jsonDecode(await file.readAsString()));
      }
      check();
      final previousJobs = data['captureJobs'];
      mutation(data);
      data['schema'] = 1;
      final encoded = jsonEncode(data);
      if (utf8.encode(encoded).length > 2 * 1024 * 1024) {
        throw const AppFailure('功能设置已达到容量上限。');
      }
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.part');
      await temp.writeAsString(encoded, flush: true);
      check();
      await temp.rename(file.path);
      if (!identical(previousJobs, data['captureJobs'])) {
        captureChanges.value++;
      }
    });
    _writes[path] = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return next;
  }
}

class WorkflowFrame {
  const WorkflowFrame(this.path, this.width, this.height);
  final String path;
  final int width, height;
}

Future<WorkflowAnalysis> analyzeWorkflowFrame(WorkflowFrame frame) async {
  final bytes = await File(frame.path).readAsBytes();
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.Codec? codec;
  ui.ImageDescriptor? descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final ratio =
        256 /
        (descriptor.width > descriptor.height
            ? descriptor.width
            : descriptor.height);
    codec = await descriptor.instantiateCodec(
      targetWidth: (descriptor.width * ratio.clamp(0, 1)).round().clamp(2, 256),
      targetHeight: (descriptor.height * ratio.clamp(0, 1)).round().clamp(
        2,
        256,
      ),
    );
    final decoded = await codec.getNextFrame();
    try {
      final pixels = await decoded.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (pixels == null) throw const AppFailure('无法读取照片分析数据。');
      return await compute(WorkflowAnalysis.fromPixels, (
        pixels.buffer.asUint8List(pixels.offsetInBytes, pixels.lengthInBytes),
        decoded.image.width,
        decoded.image.height,
      ));
    } finally {
      decoded.image.dispose();
    }
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

/// Shares the established phone import/16-bit RAW preparation path with batch export.
class CreativePhotoSession {
  CreativePhotoSession(this.state, List<Json> rows, {required bool phone})
    : batch = BatchExport(
        state,
        rows,
        phone: phone,
        journalScope: 'creative-v1',
      ),
      store = CreativeStore(state);
  final AppState state;
  final BatchExport batch;
  final CreativeStore store;
  String get owner => batch.owner;
  List<BatchPhoto> get items => batch.items;
  final Map<String, WorkflowAnalysis> _analyses = {};
  final Map<BatchPhoto, WorkflowFrame> thumbnails = {};
  final Map<String, WorkflowFrame> _frames = {};
  final Map<String, Json> _bundles = {};
  final Map<String, Json> _matchBases = {};
  final List<({Photo photo, Json before, Json after})> receipt = [];
  final List<String> matchOperations = [];
  bool closed = false;
  void check() {
    store.check();
    batch.check();
    if (closed) throw const AppFailure('此功能已关闭。');
  }

  Future<Photo> ensure(BatchPhoto item, {bool working = true}) async {
    check();
    if (item.photo == null && batch.phone) {
      final value = await batch.call('gallery.import', {
        'id': item.row['id'],
        'batchSelection': true,
      });
      check();
      final info = await batch.call('media.info', {'path': value['path']});
      check();
      var photo = await state.registerPhoto(
        value['path'] as String,
        value['name'] as String,
        info,
      );
      check();
      photo = await state.linkPhonePhoto(photo, item.row);
      item.photo = photo;
    }
    item.photo ??= state.photos.firstWhere(
      (photo) => photo.path == item.row['id'],
      orElse: () => throw const AppFailure('所选照片已不在相册中。'),
    );
    if (working) await batch.prepare(item);
    check();
    return item.photo!;
  }

  Future<Json> recipe(BatchPhoto item) async {
    await ensure(item);
    return workflowCopy(item.recipe!);
  }

  Future<Json> matchBase(BatchPhoto item) async {
    final photo = await ensure(item);
    return workflowCopy(_matchBases[photo.path] ?? await recipe(item));
  }

  Future<Json> matchedRecipe(int index, int reference, Json next) async {
    if ((next['presetId'] as String? ?? '').isEmpty) return next;
    final ref = await ensure(items[reference]),
        target = await ensure(items[index]);
    final refRecipe = items[reference].recipe!,
        key = jsonEncode([ref.path, refRecipe]);
    var bundle = _bundles[key];
    if (bundle == null) {
      final packed = await batch.call('recipe.pack', {
        'path': ref.path,
        'owner': owner,
        'recipe': refRecipe,
        'name': '整组同色',
      });
      check();
      bundle = object(packed['bundle']);
      _bundles[key] = bundle;
    }
    final result = await batch.call('recipe.unpack', {
      'path': target.path,
      'owner': owner,
      'recipe': next,
      'bundle': {...bundle, 'recipe': next},
    });
    check();
    return matchedDraft(result, next);
  }

  Future<WorkflowFrame> preview(
    BatchPhoto item,
    Json recipe, {
    int edge = 768,
  }) async {
    final photo = await ensure(item);
    final key = jsonEncode([photo.path, recipe, edge]);
    if (_frames[key] case final cached?) return cached;
    final value = await batch.call('media.reviewPreview', {
      'path': photo.path,
      'owner': owner,
      'recipe': recipe,
      'maxEdge': edge,
    });
    check();
    final frame = WorkflowFrame(
      value['path'] as String,
      value['width'] as int,
      value['height'] as int,
    );
    if (!p.isWithin(state.core.root, frame.path)) {
      throw const AppFailure('照片预览路径无效。');
    }
    if (_frames.length > 16) _frames.remove(_frames.keys.first);
    _frames[key] = frame;
    return frame;
  }

  Future<WorkflowAnalysis> analyze(
    BatchPhoto item, {
    bool forCulling = false,
  }) async {
    final photo = await ensure(item, working: !forCulling);
    final key = '${photo.path}:$forCulling';
    if (_analyses[key] case final analysis?) return analysis;
    WorkflowFrame frame;
    if (forCulling && photo.info['raw'] == true) {
      final result = await batch.call('media.rawThumbnail', {
        'path': photo.path,
        'owner': owner,
      });
      check();
      frame = WorkflowFrame(
        result['path'] as String,
        (result['width'] as num?)?.toInt() ?? 256,
        (result['height'] as num?)?.toInt() ?? 256,
      );
    } else {
      frame = await preview(item, Recipe().data, edge: 256);
    }
    final result = await analyzeWorkflowFrame(frame);
    check();
    thumbnails[item] = frame;
    _analyses[key] = result;
    return result;
  }

  Future<void> applyMatch(
    int reference,
    ToneMatchOptions options,
    void Function(int, int) progress,
  ) async {
    if (reference < 0 || reference >= items.length || items.length < 2) {
      throw const AppFailure('请选择至少两张照片。');
    }
    final refRecipe = await recipe(items[reference]),
        refStats = await analyze(items[reference]);
    final history = MatchHistory(state), operation = workflowId();
    final record = <String, dynamic>{
      'created': DateTime.now().millisecondsSinceEpoch,
      'reference': items[reference].row['name'],
      'photos': <Json>[],
    };
    await history.archive.write(operation, record);
    matchOperations.add(operation);
    var done = 0;
    for (var i = 0; i < items.length; i++) {
      check();
      if (i == reference) continue;
      final photo = await ensure(items[i]);
      final current = await batch.call('draft.load', {
        'path': photo.path,
        'owner': owner,
      });
      check();
      final currentRecipe = current['recipe'] is Map
          ? object(current['recipe'])
          : Recipe().data;
      final previous = receipt
          .where((entry) => entry.photo.path == photo.path)
          .firstOrNull;
      if (previous == null ||
          jsonEncode(currentRecipe) != jsonEncode(previous.after)) {
        _matchBases[photo.path] = workflowCopy(currentRecipe);
      }
      final before = workflowCopy(_matchBases[photo.path]!);
      final packedBefore = await batch.call('recipe.pack', {
        'path': photo.path,
        'owner': owner,
        'recipe': currentRecipe,
        'name': '同色前调色',
      });
      var next = toneMatchRecipe(
        before,
        refRecipe,
        refStats,
        await analyze(items[i]),
        options,
      );
      if (options.color && options.amount > 0) {
        next = await matchedRecipe(i, reference, next);
      }
      check();
      final undoRow = <String, dynamic>{
        'path': photo.path,
        'name': photo.name,
        'sourceSha': current['sourceSha'],
        'before': currentRecipe,
        'bundle': packedBefore['bundle'],
        'after': next,
      };
      (record['photos'] as List).add(undoRow);
      await history.archive.write(operation, record);
      final result = await batch.call('draft.save', {
        'path': photo.path,
        'owner': owner,
        'recipe': next,
      });
      check();
      final accepted = result['recipe'] is Map
          ? object(result['recipe'])
          : next;
      undoRow['after'] = accepted;
      await history.archive.write(operation, record);
      items[i].recipe = accepted;
      receipt.removeWhere((entry) => entry.photo.path == photo.path);
      receipt.add((photo: photo, before: before, after: accepted));
      progress(++done, items.length - 1);
    }
  }

  Future<int> undoMatch() async {
    if (matchOperations.isNotEmpty) {
      final history = MatchHistory(state);
      final paths = <String>{};
      for (final id in matchOperations.reversed) {
        check();
        final before = await history.archive.read(id);
        await history.undo(id);
        final after = await history.archive.read(id);
        final oldRows = (before['photos'] as List).map(object).toList();
        for (final row in (after['photos'] as List).map(object)) {
          if (row['undone'] == true &&
              !oldRows.any(
                (old) => old['path'] == row['path'] && old['undone'] == true,
              )) {
            paths.add(row['path'] as String);
          }
        }
      }
      for (final item in items) {
        if (item.photo != null) {
          final latest = await batch.call('draft.load', {
            'path': item.photo!.path,
            'owner': owner,
          });
          item.recipe = object(latest['recipe']);
        }
      }
      receipt.clear();
      _matchBases.clear();
      matchOperations.clear();
      return paths.length;
    }
    var restored = 0;
    for (final entry in receipt) {
      check();
      final current = await batch.call('draft.load', {
        'path': entry.photo.path,
        'owner': owner,
      });
      check();
      Json? latest = current['recipe'] is Map
          ? object(current['recipe'])
          : null;
      if (jsonEncode(latest) == jsonEncode(entry.after)) {
        final result = await batch.call('draft.save', {
          'path': entry.photo.path,
          'owner': owner,
          'recipe': entry.before,
        });
        check();
        latest = result['recipe'] is Map
            ? object(result['recipe'])
            : entry.before;
        restored++;
      }
      for (final item in items) {
        if (item.photo?.path == entry.photo.path) {
          item.recipe = latest ?? Recipe().data;
        }
      }
    }
    receipt.clear();
    _matchBases.clear();
    return restored;
  }

  Future<void> keepPhotos(Set<int> selected) async {
    final paths = <String>[];
    for (final i in selected) {
      final photo = await ensure(items[i], working: false);
      final result = await batch.call('photo.star', {
        'path': photo.path,
        'owner': owner,
        'starred': true,
      });
      check();
      state.acceptPhotoStars(owner, List<String>.from(result['keys'] as List));
      paths.add(photo.path);
    }
    final review = <String>[];
    for (var i = 0; i < items.length; i++) {
      if (!selected.contains(i) && items[i].photo != null) {
        review.add(items[i].photo!.path);
      }
    }
    await store.update((data) {
      final previous = data['review'] is Map
          ? object(data['review'])
          : <String, dynamic>{};
      for (final path in paths) {
        previous.remove(path);
      }
      for (final path in review) {
        previous[path] = 'pending';
      }
      while (previous.length > 2000) {
        previous.remove(previous.keys.first);
      }
      data['review'] = previous;
    });
  }

  Future<void> close() async {
    closed = true;
    await batch.cancel();
    batch.dispose();
  }
}

class CapturePlan {
  CapturePlan(Json data) : data = workflowCopy(data);
  final Json data;
  String get id => data['id'] as String;
  String get name => data['name'] as String;
  String get format => data['format'] as String? ?? 'jpeg';
  String get preset => data['preset'] as String? ?? '';
  int get strength => data['strength'] as int? ?? 100;
  bool get starredOnly => data['starredOnly'] == true;
  String get prefix => data['prefix'] as String? ?? '';
  int get edge => (data['edge'] as num?)?.toInt() ?? 3000;
  bool get watermark => data['watermark'] == true;
  static List<CapturePlan> defaults() => [
    CapturePlan({
      'id': 'portrait',
      'name': '人像外拍',
      'format': 'mixed',
      'preset': '',
      'prefix': '人像',
      'edge': 3000,
      'watermark': false,
    }),
    CapturePlan({
      'id': 'event',
      'name': '活动跟拍',
      'format': 'jpeg',
      'preset': '',
      'prefix': '活动',
      'edge': 2048,
      'watermark': false,
    }),
    CapturePlan({
      'id': 'product',
      'name': '产品拍摄',
      'format': 'raw',
      'preset': '',
      'prefix': '产品',
      'edge': 0,
      'watermark': false,
    }),
  ];
  void validate() {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id) ||
        name.trim().isEmpty ||
        name.length > 40 ||
        !['jpeg', 'raw', 'mixed'].contains(format) ||
        ![0, 2048, 3000].contains(edge) ||
        (data['strength'] != null && data['strength'] is! int) ||
        strength < 0 ||
        strength > 100 ||
        (data['starredOnly'] != null && data['starredOnly'] is! bool) ||
        prefix.length > 30 ||
        prefix.contains(RegExp(r'[\\/:*?"<>|\x00-\x1f]')) ||
        (preset.isNotEmpty && !RegExp(r'^[a-f0-9]{64}$').hasMatch(preset))) {
      throw const AppFailure('请检查方案名称、文件名前缀和传输设置。');
    }
  }
}
