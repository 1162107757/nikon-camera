import 'dart:ui' show Offset;

import 'ai_color_plan.dart';
import 'domain.dart';
import 'editor_creative_controller.dart' show workflowRegionLabels;
import 'light_workspace.dart' show lightMasks;

/// Only the local engine can create masks, region IDs and cleanup analysis.
/// No encoded editor state is sent to, or accepted from, the provider.
Future<({Recipe recipe, Json? local, List<String> skipped})> renderAiColorPlan(
  Recipe source,
  Json changes,
  Future<Json> Function(String, Json) call,
) async {
  final next = source.clone();
  final skipped = <String>[];
  Future<String> cleanup(String id, Recipe snapshot) async {
    final result = await call('media.cleanupAnalyze', {
      'recipe': snapshot.clone().data,
      'regionId': id,
    });
    final data = result['cleanupData'];
    if (data is! String || data.isEmpty) throw const AppFailure('本机去灰分析失败。');
    return data;
  }

  AiColorPlan.apply(next.data, changes);
  if (changes.containsKey('cleanup') &&
      next.data['cleanup']['amount'] > 0 &&
      (next.data['cleanupData'] ?? '') == '') {
    next.data['cleanupData'] = await cleanup('', source);
  }
  Json? local;
  Future<Json> describe() =>
      call('local.describe', {'localData': next.data['localData'] ?? ''});
  if (changes['light'] case final Json light) {
    final state = await describe();
    double value(String key, [int fallback = 0]) =>
        (light[key] as int? ?? fallback).toDouble();
    final mask = lightMasks(
      style: light['style'] as int,
      amount: value('amount'),
      angle: value('angle'),
      size: value('size', 50) / 100,
      warmth: value('warmth'),
      center: Offset(value('x', 50) / 100, value('y', 50) / 100),
    ).single;
    if (light.containsKey('feather')) mask['feather'] = value('feather') / 100;
    mask['saturation'] = light['saturation'] ?? 0;
    local = await call('local.change', {
      'localData': state['localData'],
      'expectedSha': state['sha256'],
      'action': 'addMask',
      'value': mask,
    });
    next.data['localData'] = local['localData'];
  }
  if (changes['regions'] case final Json regions) {
    var state = local ?? await describe();
    for (final entry in regions.entries) {
      final area = entry.key;
      final delta = object(entry.value);
      final label = workflowRegionLabels[area]!;
      final prefix = 'auto_${area}_ai_';
      final previous = (state['regions'] as List)
          .map(object)
          .where(
            (r) =>
                (r['id'] as String).startsWith(prefix) && r['enabled'] != false,
          )
          .lastOrNull;
      final id =
          previous?['id'] as String? ??
          '$prefix${DateTime.now().microsecondsSinceEpoch}';
      String? coverage;
      if (previous == null) {
        try {
          final selection = await call('media.retouchAnalyze', {
            'localData': state['localData'],
            'mode': 'selection',
            'region': area,
          });
          coverage = selection['coverage'] as String?;
        } on AppFailure {
          // A photo may lack a target the model suggested.
        }
        if (coverage == null || coverage.isEmpty) {
          skipped.add(label);
          continue;
        }
      }
      final settings = previous == null
          ? <String, dynamic>{}
          : object(previous['adjustments']);
      AiColorPlan.apply(settings, delta);
      Future<Json> change(Json base, {required bool create}) =>
          call('local.change', {
            'localData': base['localData'],
            'expectedSha': base['sha256'],
            'action': create ? 'addRegion' : 'setRegion',
            if (!create) 'regionId': id,
            'value': {
              'id': id,
              if (create) ...{'name': 'AI $label', 'coverage': coverage},
              if (delta['amount'] case final int amount) 'amount': amount / 100,
              'adjustments': settings,
            },
          });
      if (delta.containsKey('cleanup') &&
          settings['cleanup']['amount'] > 0 &&
          (settings['cleanupData'] ?? '') == '') {
        // The analyzer needs the mask to exist before it can inspect a region.
        final amounts = settings.remove('cleanup');
        if (previous == null) state = await change(state, create: true);
        final snapshot = next.clone()..data['localData'] = state['localData'];
        settings['cleanupData'] = await cleanup(id, snapshot);
        settings['cleanup'] = amounts;
        state = await change(state, create: false);
      } else {
        state = await change(state, create: previous == null);
      }
      local = state;
      next.data['localData'] = state['localData'];
    }
    if (local == null && changes.length == 1) {
      throw const AppFailure('未能建立目标选区，原有调色已保留。');
    }
  }
  return (recipe: next, local: local, skipped: skipped);
}
