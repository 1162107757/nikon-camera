import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'creative_workflows.dart';
import 'domain.dart';
import 'recipe_card.dart';
import 'recipe_card_library.dart';
import 'workflow_analysis.dart';

const workflowRegionLabels = {
  'person': '人物',
  'skin': '皮肤',
  'sky': '天空',
  'background': '背景',
};

class EditorCreativeController extends ChangeNotifier {
  EditorCreativeController({
    required this.state,
    required this.photo,
    required this.owner,
    required Json recipe,
    required this.mode,
    required this.isCurrent,
    required this.onPreview,
  }) : base = workflowCopy(recipe),
       committed = workflowCopy(recipe),
       candidate = workflowCopy(recipe);
  final AppState state;
  final Photo photo;
  final String owner, mode;
  final bool Function() isCurrent;
  final void Function(Json recipe, Json? local) onPreview;
  final Json base;
  Json committed, candidate;
  bool alive = true,
      busy = false,
      processing = false,
      showMask = false,
      protectHighlights = false,
      protectSkin = false;
  bool includePreset = true,
      includeBasic = true,
      includeLocal = true,
      includeExif = false;
  String region = 'person', style = '温润人像', name = '我的调色配方';
  double amount = 60;
  String? error, message, job;
  int revision = 0;
  final masks = <String, String>{}, ids = <String, String>{};
  final localSettings = <String, Json>{};
  Json? candidateSettings;
  static const retainedStyle = '保留当前调节';
  List<String> get localStyles => [
    if (localSettings.containsKey(region)) retainedStyle,
    '温润人像',
    '柔和胶片',
    '清透自然',
  ];
  final applied = <String>{};
  String? candidateId, candidateRegion;
  Timer? healthDebounce;
  int healthRevision = 0;
  int overlayRevision = 0;
  bool healthAnalyzing = false;
  WorkflowAnalysis? beforeAnalysis, afterAnalysis;
  ui.Image? overlay;
  String risk = '';
  bool get current =>
      alive &&
      state.signedInOwner == owner &&
      state.session['logoutPending'] != true &&
      isCurrent();
  void check() {
    if (!current) throw const AppFailure('照片或账号已变化，请重新打开工具。');
  }

  void changed() {
    if (alive) notifyListeners();
  }

  Future<Json> call(String operation, Json payload) async {
    check();
    final id = 'creative-editor-${DateTime.now().microsecondsSinceEpoch}';
    job = id;
    try {
      final result = await state.core.call(operation, {
        'path': photo.path,
        'owner': owner,
        ...payload,
      }, id);
      check();
      return result;
    } finally {
      if (job == id) job = null;
    }
  }

  Future<void> initialize() async {
    if (mode == 'local') {
      busy = true;
      changed();
      try {
        final local = await call('local.describe', {
          'localData': committed['localData'] ?? '',
        });
        for (final value in (local['regions'] as List? ?? []).map(object)) {
          final id = value['id'] as String;
          for (final key in workflowRegionLabels.keys) {
            if (id.startsWith('auto_${key}_')) {
              ids[key] = id;
              localSettings[key] = workflowCopy(value);
            }
          }
        }
        restoreLocalControls();
        await updateLocal();
      } catch (f) {
        if (current) {
          error = '$f';
          busy = false;
          changed();
        }
      }
      return;
    }
    if (mode == 'health') {
      busy = true;
      amount = (base['strength'] as num? ?? 100).toDouble();
      changed();
      try {
        final before = workflowCopy(base)
          ..['presetId'] = ''
          ..['strength'] = 0;
        before.remove('editorPreset');
        final a = await call('media.reviewPreview', {
          'recipe': before,
          'maxEdge': 256,
        });
        final b = await call('media.reviewPreview', {
          'recipe': base,
          'maxEdge': 256,
        });
        beforeAnalysis = await analyzeWorkflowFrame(
          WorkflowFrame(
            a['path'] as String,
            a['width'] as int,
            a['height'] as int,
          ),
        );
        afterAnalysis = await analyzeWorkflowFrame(
          WorkflowFrame(
            b['path'] as String,
            b['width'] as int,
            b['height'] as int,
          ),
        );
        check();
      } catch (f) {
        if (current) error = '$f';
      } finally {
        if (current) {
          busy = false;
          changed();
        }
      }
    }
  }

  bool get highRisk =>
      afterAnalysis != null &&
      (afterAnalysis!.clipped > (beforeAnalysis?.clipped ?? 0) + .005 ||
          afterAnalysis!.clipped > .035);
  bool get skinRisk =>
      afterAnalysis != null &&
      afterAnalysis!.skinSaturation > .4 &&
      afterAnalysis!.skinSaturation >
          (beforeAnalysis?.skinSaturation ?? 0) + .035;
  Future<void> updateLocal() async {
    ++revision;
    if (processing || !current) return;
    processing = true;
    try {
      var accepted = -1;
      while (current && accepted != revision) {
        accepted = revision;
        final selected = region, preset = style, strength = amount;
        busy = true;
        error = null;
        changed();
        final existing = ids[selected];
        var coverage = masks[selected];
        if (existing == null && coverage == null) {
          final value = await call('media.retouchAnalyze', {
            'localData': committed['localData'] ?? '',
            'mode': 'selection',
            'region': selected,
          });
          coverage = value['coverage'] as String;
          masks[selected] = coverage;
        }
        final description = await call('local.describe', {
          'localData': committed['localData'] ?? '',
        });
        final id =
            existing ??
            'auto_${selected}_${DateTime.now().microsecondsSinceEpoch}';
        final settings = {
          'id': id,
          if (existing == null) 'name': '智能${workflowRegionLabels[selected]}',
          if (existing == null) 'coverage': coverage,
          'adjustments': preset == retainedStyle
              ? workflowCopy(object(localSettings[selected]!['adjustments']))
              : workflowLocalStyle(preset),
          'amount': strength / 100,
        };
        final value = await call('local.change', {
          'localData': description['localData'],
          'expectedSha': description['sha256'],
          'action': existing == null ? 'addRegion' : 'setRegion',
          if (existing != null) 'regionId': id,
          'value': settings,
        });
        if (!current) return;
        if (accepted == revision) {
          candidateId = id;
          candidateRegion = selected;
          candidateSettings = workflowCopy(settings);
          candidate = {...committed, 'localData': value['localData']};
          onPreview(workflowCopy(candidate), value);
        }
      }
    } catch (f) {
      if (current) error = '$f';
    } finally {
      processing = false;
      if (current) {
        busy = false;
        changed();
      }
    }
  }

  void restoreLocalControls() {
    final saved = localSettings[region];
    style = saved == null ? '温润人像' : retainedStyle;
    amount = saved == null ? 60 : ((saved['amount'] as num?) ?? 1) * 100;
  }

  void selectRegion(String value) {
    region = value;
    message = null;
    restoreLocalControls();
    unawaited(updateLocal());
  }

  void commitLocal() {
    if (busy || !current || error != null || candidateRegion != region) return;
    committed = workflowCopy(candidate);
    if (candidateId != null) ids[region] = candidateId!;
    if (candidateSettings != null) {
      localSettings[region] = workflowCopy(candidateSettings!);
    }
    applied.add(workflowRegionLabels[region]!);
    message = '已应用到${workflowRegionLabels[region]}';
    changed();
  }

  void updateHealth() {
    candidate = protectWorkflowPreset(
      base,
      highlights: protectHighlights,
      skin: protectSkin,
      strength: amount.round(),
    );
    onPreview(workflowCopy(candidate), null);
    changed();
    ++healthRevision;
    healthDebounce?.cancel();
    healthDebounce = Timer(
      const Duration(milliseconds: 240),
      () => unawaited(refreshHealth()),
    );
  }

  Future<void> refreshHealth() async {
    if (healthAnalyzing || !current) return;
    healthAnalyzing = true;
    try {
      var accepted = -1;
      while (current && accepted != healthRevision) {
        accepted = healthRevision;
        final frozen = workflowCopy(candidate);
        final rendered = await call('media.reviewPreview', {
          'recipe': frozen,
          'maxEdge': 256,
        });
        final analysis = await analyzeWorkflowFrame(
          WorkflowFrame(
            rendered['path'] as String,
            rendered['width'] as int,
            rendered['height'] as int,
          ),
        );
        check();
        if (accepted == healthRevision) {
          afterAnalysis = analysis;
          final selected = risk;
          if (selected.isNotEmpty) {
            risk = '';
            await showRisk(selected);
          }
          changed();
        }
      }
    } catch (f) {
      if (current) {
        error = '$f';
        changed();
      }
    } finally {
      healthAnalyzing = false;
    }
  }

  Future<void> showRisk(String selected) async {
    final revision = ++overlayRevision;
    risk = risk == selected ? '' : selected;
    final old = overlay;
    overlay = null;
    if (old != null) {
      unawaited(WidgetsBinding.instance.endOfFrame.then((_) => old.dispose()));
    }
    if (risk.isNotEmpty && afterAnalysis != null) {
      final analysis = afterAnalysis!,
          mask = risk == 'skin' ? analysis.skin : analysis.highlights,
          rgba = Uint8List(mask.length * 4);
      for (var i = 0; i < mask.length; i++) {
        final a = mask[i] == 0 ? 0 : 100;
        rgba[i * 4] = a;
        rgba[i * 4 + 1] = (a * .18).round();
        rgba[i * 4 + 2] = (a * .1).round();
        rgba[i * 4 + 3] = a;
      }
      final done = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        rgba,
        analysis.width,
        analysis.height,
        ui.PixelFormat.rgba8888,
        done.complete,
      );
      final image = await done.future;
      if (!current || revision != overlayRevision) {
        image.dispose();
        return;
      }
      overlay = image;
    }
    changed();
  }

  Future<({String image, String bundle})> generateCard() async {
    check();
    if (!includePreset && !includeBasic && !includeLocal) {
      throw const AppFailure('请至少包含一类调色内容。');
    }
    if (name.trim().isEmpty || name.length > 40) {
      throw const AppFailure('请填写 1–40 个字的配方名称。');
    }
    final selected = Recipe().data;
    if (includePreset) {
      for (final key in ['presetId', 'editorPreset', 'strength']) {
        if (base.containsKey(key)) selected[key] = base[key];
      }
    }
    if (includeBasic) {
      for (final key in [
        'values',
        'curves',
        'hsl',
        'palette',
        'cleanup',
        'cleanupData',
      ]) {
        if (base.containsKey(key)) selected[key] = base[key];
      }
    }
    if (includeLocal && base.containsKey('localData')) {
      selected['localData'] = base['localData'];
    }
    final packed = await call('recipe.pack', {
          'recipe': selected,
          'name': name.trim(),
        }),
        bundle = object(packed['bundle']);
    String camera = '';
    if (includeExif) {
      final meta = await call('media.borderInfo', {});
      camera = meta['model'] as String? ?? '';
      bundle['camera'] = camera;
    }
    final before = await call('media.reviewPreview', {
          'recipe': Recipe().data,
          'maxEdge': 768,
        }),
        after = await call('media.reviewPreview', {
          'recipe': selected,
          'maxEdge': 768,
        });
    final png = await drawRecipeCard(
      before: before['path'] as String,
      after: after['path'] as String,
      name: name.trim(),
      summary: [
        if (includePreset) '预设与强度',
        if (includeBasic) '基础调色',
        if (includeLocal) '局部调节',
      ].join(' · '),
      camera: camera,
    );
    check();
    final folder = Directory(p.join(state.core.root, 'shared-exports'));
    await folder.create(recursive: true);
    final stem = 'Huevia-${DateTime.now().microsecondsSinceEpoch}',
        card = File(p.join(folder.path, '$stem.png')),
        file = File(p.join(folder.path, '$stem.huevia'));
    await card.writeAsBytes(embedRecipeCard(png, bundle), flush: true);
    await file.writeAsString(jsonEncode(bundle), flush: true);
    check();
    final library = RecipeCardLibrary(state);
    final record = await library.add(name, card.path, file.path);
    check();
    await card.delete();
    await file.delete();
    return (
      image: library.image(record['id'] as String).path,
      bundle: library.bundle(record['id'] as String).path,
    );
  }

  Future<void> importCard({XFile? source}) async {
    if (busy) return;
    check();
    busy = true;
    error = null;
    changed();
    try {
      final file =
          source ??
          await openFile(
            acceptedTypeGroups: [
              const XTypeGroup(
                label: 'Huevia 配方卡与配方',
                extensions: ['png', 'huevia'],
                mimeTypes: [
                  'image/png',
                  'application/octet-stream',
                  'application/json',
                ],
              ),
            ],
          );
      if (file == null) return;
      check();
      if (await file.length() > 8 * 1024 * 1024) {
        throw const AppFailure('请选择小于 8 MB 的配方卡或配方包。');
      }
      final bundle = readRecipeCard(await file.readAsBytes());
      check();
      final result = await call('recipe.unpack', {
        'bundle': bundle,
        'recipe': committed,
      });
      candidate = object(result['recipe']);
      onPreview(workflowCopy(candidate), null);
      message = '已预览「${result['name']}」，点击应用以保留。';
      changed();
    } catch (_) {
      if (current) {
        candidate = workflowCopy(committed);
        message = null;
        onPreview(workflowCopy(candidate), null);
      }
      rethrow;
    } finally {
      if (current) {
        busy = false;
        changed();
      }
    }
  }

  @override
  void dispose() {
    healthDebounce?.cancel();
    alive = false;
    revision++;
    if (job != null) unawaited(state.core.cancel(job!).catchError((_) {}));
    final old = overlay;
    overlay = null;
    if (old != null) {
      unawaited(WidgetsBinding.instance.endOfFrame.then((_) => old.dispose()));
    }
    super.dispose();
  }
}
