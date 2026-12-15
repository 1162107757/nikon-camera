import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_color_plan.dart';
import 'package:huevia/ai_color_render.dart';
import 'package:huevia/domain.dart';

void main() {
  test(
    'all native controls accept signed deltas and clamp to their real range',
    () {
      final recipe = Recipe();
      final values = {for (final item in aiColorControls) item.$1: item.$4};
      expect(values.length, 17);
      final plan = AiColorPlan.parse(jsonEncode({'values': values}));
      AiColorPlan.apply(recipe.data, plan);
      AiColorPlan.apply(recipe.data, plan);
      expect(recipe.values, [
        100,
        30,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
        100,
      ]);
      final reductions = AiColorPlan.parse(
        jsonEncode({
          'values': values.map((name, value) => MapEntry(name, -value)),
        }),
      );
      AiColorPlan.apply(recipe.data, reductions);
      AiColorPlan.apply(recipe.data, reductions);
      expect(recipe.values, [
        -100,
        -30,
        -100,
        -100,
        -100,
        -100,
        -100,
        -100,
        -100,
        -100,
        -100,
        -100,
        0,
        0,
        0,
        0,
        0,
      ]);
    },
  );

  test('curves, HSL, existing preset strength, palette and cleanup preserve untouched data', () async {
    final recipe = Recipe();
    recipe.data.addAll({
      'geometry': {'turns': 1},
      'presetId': 'local',
      'curves': [
        [0, 0, 255, 255],
        [0, 2, 255, 251],
        [0, 0, 255, 255],
        [0, 0, 255, 255],
      ],
      'palette': {'amount': 70, 'tone': 30, 'color': 7},
      'hsl': List.filled(24, 3),
    });
    final original = recipe.clone();
    final plan = AiColorPlan.parse('''{
      "hsl":{"blue":[4,-5,100],"magenta":[-7,4,2]},
      "curves":{"rgb":[0,7,77,85,255,244]},
      "cleanup":{"amount":40,"haze":-15},
      "palette":{"tone":-50,"amount":50},"strength":-8
    }''');
    final result = await renderAiColorPlan(recipe, plan, (op, args) async {
      expect(op, 'media.cleanupAnalyze');
      expect(args['regionId'], '');
      expect(args['recipe'], original.data);
      return {'cleanupData': 'local-analysis'};
    });
    expect(recipe.data, original.data);
    final data = result.recipe.data;
    expect(data['geometry'], original.data['geometry']);
    expect(data['strength'], 92);
    expect(data['palette'], {'tone': -20, 'color': 7, 'amount': 100});
    expect(data['hsl'].sublist(15), [7, -2, 100, 3, 3, 3, -4, 7, 5]);
    expect(data['curves'][0], [0, 7, 77, 85, 255, 244]);
    expect(data['curves'][1], [0, 2, 255, 251]);
    expect(data['cleanupData'], 'local-analysis');
    expect(data['cleanup'], {'amount': 40, 'haze': 85, 'noise': 100});
  });

  test(
    'light uses editor mask settings and keeps earlier masks intact',
    () async {
      final plan = AiColorPlan.parse('''{
      "light":{"style":2,"x":31,"y":40,"amount":50,"warmth":18,"size":45,"feather":75,"saturation":-3}
    }''');
      final recipe = Recipe()..data['localData'] = 'manual';
      final result = await renderAiColorPlan(recipe, plan, (op, args) async {
        if (op == 'local.describe') {
          return {'sha256': 'hash', 'localData': 'manual'};
        }
        expect(op, 'local.change');
        expect(args['action'], 'addMask');
        expect(args['localData'], 'manual');
        expect(args['expectedSha'], 'hash');
        final mask = object(args['value']);
        expect(mask['kind'], 'radial');
        expect(mask['x0'], .31);
        expect(mask['y0'], .40);
        expect(mask['x1'], .45);
        expect(mask['temperature'], 9);
        expect(mask['exposure'], 12);
        expect(mask['feather'], .75);
        expect(mask['saturation'], -3);
        return {'localData': 'edited'};
      });
      expect(result.recipe.data['localData'], 'edited');
      expect(recipe.data['localData'], 'manual');
    },
  );

  test('reject invalid data, untrusted masks and changes outside the color contract', () {
    for (final text in [
      '{}',
      '{"values":{}}',
      '{"values":{"EXPOSURE":31}}',
      '{"light":{"style":4,"amount":70}}',
      '{"light":{"style":1,"amount":70,"x":120}}',
      '{"values":{"GRAIN":4.2}}',
      '{"values":{"SHADOWS":-101}}',
      '{"hsl":{"red":[1,2]}}',
      '{"hsl":{"pink":[1,2,3]}}',
      '{"curves":{"rgb":[0,2,0,30,255,255]}}',
      '{"curves":{"rgb":[0,0,254,255]}}',
      '{"curves":{"blue":[0,0,255,256]}}',
      '{"palette":{"amount":true}}',
      '{"regions":{"sky":{"coverage":"bad","amount":99}}}',
      '{"regions":{"person":{"strength":10}}}',
      '{"regions":{"sky":{"amount":-10,"values":{"TINT":3}}}}',
      '{"regions":{"skin":{"regions":{"sky":{"values":{"TINT":1}}}}}}',
      '{"cleanupData":"unsafe"}',
      '{"values":{"BRIGHTNESS":2},"export":1}',
    ]) {
      expect(
        () => AiColorPlan.parse(text),
        throwsFormatException,
        reason: text,
      );
    }
  });

  test(
    'second pass reuses local masks and applies changes on top of the first',
    () async {
      var selections = 0;
      Json state = {'sha256': 'v0', 'regions': [], 'localData': 'v0'};
      Future<Json> engine(String op, Json args) async {
        switch (op) {
          case 'local.describe':
            return state;
          case 'media.retouchAnalyze':
            selections++;
            if (args['region'] == 'person') throw const AppFailure('no person');
            expect(args['region'], 'sky');
            return {'coverage': 'local-mask'};
          case 'local.change':
            final value = object(args['value']);
            expect(args['expectedSha'], state['sha256']);
            if (args['action'] == 'addRegion') {
              expect(value['coverage'], 'local-mask');
            } else {
              expect(value.containsKey('coverage'), false);
              expect(args['regionId'], state['regions'][0]['id']);
            }
            final v = args['action'] == 'addRegion' ? 'v1' : 'v2';
            return state = {
              'sha256': v,
              'regions': [value],
              'localData': v,
            };
          default:
            throw StateError(op);
        }
      }

      final first = await renderAiColorPlan(
        Recipe(),
        AiColorPlan.parse('''{
      "regions":{"sky":{"values":{"HIGHLIGHTS":-8},"amount":60},"person":{"values":{"TINT":3}}}
    }'''),
        engine,
      );
      expect(first.skipped, ['人物']);
      expect(first.local!['regions'][0]['amount'], .6);
      final second = await renderAiColorPlan(
        first.recipe,
        AiColorPlan.parse('{"regions":{"sky":{"values":{"HIGHLIGHTS":4}}}}'),
        engine,
      );
      expect(selections, 2);
      expect(second.local!['regions'][0]['adjustments']['values'][3], -4);
      expect(first.recipe.data['localData'], 'v1');
      expect(second.recipe.data['localData'], 'v2');
    },
  );
}
