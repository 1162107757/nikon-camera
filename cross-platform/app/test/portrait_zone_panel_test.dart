import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart' show Json;
import 'package:huevia/portrait_zone_panel.dart';

class _Scene {
  final zones = List<Json>.generate(
    7,
    (index) => {
      'cx': .5,
      'cy': .4,
      'rx': .1,
      'ry': .07,
      'values': [0, 0, 0, 0],
      'hasPatch': false,
      'strokeCount': 0,
      'enabled': true,
    },
  );
  int part = 0, side = 0, effect = 0, brush = 0;
  double radius = .012;
  bool enabled = true, brushing = false;
  VoidCallback? onCancel;
  final events = <String>[];
  PortraitZoneSelection? result;

  Widget build({double width = 320, double height = 180, double scale = 1}) =>
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, update) {
                return Column(
                  children: [
                    TextButton(
                      onPressed: () async {
                        result = await showPortraitZoneList(context, zones);
                      },
                      child: const Text('清单'),
                    ),
                    SizedBox(
                      width: width,
                      height: height,
                      child: PortraitZonePanel(
                        zones: zones,
                        part: part,
                        side: side,
                        effect: effect,
                        enabled: enabled,
                        brushing: brushing,
                        brush: brush,
                        radius: radius,
                        onPart: (value) => update(() {
                          part = value;
                          side = effect = 0;
                        }),
                        onSide: (value) => update(() => side = value),
                        onEffect: (value) => update(() => effect = value),
                        onCustom: () => events.add('custom'),
                        onApply: () => events.add('apply'),
                        onStart: (_) => events.add('start'),
                        onChanged: (value) => update(() {
                          events.add('changed');
                          for (final id in portraitZoneKeys(part, side)) {
                            zones[id]['values'][effect] = value.round();
                          }
                        }),
                        onEnd: (_) => events.add('end'),
                        onCancel: onCancel,
                        onBrush: (value) => update(() => brush = value),
                        onRadius: (value) => update(() => radius = value),
                        onResetBrush: () => events.add('reset'),
                        onCancelBrush: () => events.add('cancel'),
                        onFinishBrush: () => events.add('finish'),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  test('screen sides have independent keys and shared part count', () {
    expect(portraitZoneKeys(0, 0), [0, 1]);
    expect(portraitZoneKeys(0, 2), [1]);
    expect(portraitZoneKeys(1, 1), [2]);
    expect(portraitZoneKeys(2, 1), [3]);
    expect(portraitZoneKeys(2, 2), [4]);
    expect(portraitZoneKeys(3, 0), [5]);
    expect(portraitZoneKeys(4, 0), [6]);
    final zones = _Scene().zones;
    zones[0]['values'][0] = 35;
    zones[1]['values'][0] = 61;
    zones[4]['strokeCount'] = 1;
    zones[6]['hasPatch'] = true;
    expect(portraitZoneCount(zones), 3);
  });

  testWidgets(
    'part previews share a fixed asset and disabled controls reject taps',
    (tester) async {
      final scene = _Scene()..enabled = false;
      scene.zones[0]['cx'] = .28;
      scene.zones[2]['cx'] = .46;
      await tester.pumpWidget(scene.build());
      final images = tester.widgetList<Image>(find.byType(Image));
      expect(images, hasLength(5));
      expect(images.map((image) => image.image).toSet(), {
        const AssetImage('assets/ai-recipes/portrait-parts.jpg'),
      });
      final samples = find.byType(Image);
      final crop = tester.getRect(samples.first);
      expect(crop.size, isNot(tester.getSize(samples.at(1))));
      scene.zones[0]['cx'] = .95;
      scene.zones[0]['automatic'] = false;
      await tester.pumpWidget(scene.build());
      expect(tester.getRect(samples.first), crop);
      await tester.tap(find.text('鼻子'), warnIfMissed: false);
      await tester.tap(find.text('应用'), warnIfMissed: false);
      await tester.pump();
      expect(scene.part, 0);
      expect(scene.events, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a cancelled paired drag allows the editor to restore both initial strengths',
    (tester) async {
      final scene = _Scene();
      scene.zones[0]['values'][0] = 16;
      scene.zones[1]['values'][0] = 70;
      scene.onCancel = () => scene.events.add('restore');
      await tester.pumpWidget(scene.build());
      expect(find.text('43'), findsOneWidget);
      final drag = await tester.startGesture(
        tester.getCenter(find.byType(Slider)),
      );
      await drag.moveBy(const Offset(28, 0));
      await tester.pump();
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(scene.events.last, 'restore');
      expect(scene.events.contains('end'), isFalse);
    },
  );

  testWidgets(
    'a large-text list scrolls independently above the gesture area',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 300);
      tester.view.padding = const FakeViewPadding(bottom: 22);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final scene = _Scene();
      for (final (index, zone) in scene.zones.indexed) {
        zone['values'] = [index + 1, 25, 37, 0];
      }
      await tester.pumpWidget(scene.build());
      await _tap(tester, '清单');
      final remove = find.byTooltip('移除头发');
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      expect(remove.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(find.text('继续精修')).dy, lessThan(278));
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(scene.result!.zones, [6]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'small docks keep all parts, effects and apply on screen at large text scales',
    (tester) async {
      final scene = _Scene();
      for (final width in [240.0, 320.0, 398.0]) {
        await tester.pumpWidget(scene.build(width: width, scale: 2.5));
        for (var i = 0; i < 5; i++) {
          await _tap(tester, portraitZoneNames[i]);
          expect(scene.part, i);
          for (final name in portraitZoneEffects[i]) {
            expect(find.text(name).hitTestable(), findsOneWidget);
          }
          expect(find.text('应用').hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        await _tap(tester, '应用');
      }
      expect(scene.events, ['apply', 'apply', 'apply']);
    },
  );

  testWidgets('short landscape docks keep final actions in view', (
    tester,
  ) async {
    final scene = _Scene();
    for (final brush in [false, true]) {
      scene.brushing = brush;
      await tester.pumpWidget(scene.build(width: 282, height: 110, scale: 1.3));
      await _tap(tester, brush ? '完成' : '应用');
      expect(tester.takeException(), isNull);
    }
    expect(scene.events, ['apply', 'finish']);
  });

  testWidgets(
    'eye and ear side choices and slider edits survive live parent updates',
    (tester) async {
      final scene = _Scene();
      await tester.pumpWidget(scene.build());
      await _tap(tester, '双眼');
      await _tap(tester, '画面右眼');
      expect(scene.side, 2);
      await _tap(tester, '眼白净化');
      final slider = tester.getRect(find.byType(Slider));
      final drag = await tester.startGesture(
        slider.centerLeft + const Offset(16, 0),
      );
      await drag.moveBy(const Offset(36, 0));
      await tester.pump();
      final intermediate = scene.zones[1]['values'][1] as int;
      expect(intermediate, greaterThan(0));
      expect(find.text('$intermediate'), findsOneWidget);
      await drag.moveTo(slider.centerRight);
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(scene.events.where((x) => x == 'start'), hasLength(1));
      expect(scene.events.last, 'end');
      expect(scene.zones[0]['values'], [0, 0, 0, 0]);
      expect(scene.zones[1]['values'], [0, 100, 0, 0]);
      await _tap(tester, '耳朵');
      await _tap(tester, '双耳');
      await _tap(tester, '画面左耳');
      expect(scene.side, 1);
      expect(find.text('左耳'), findsOneWidget);
    },
  );

  testWidgets(
    'cancelled drag rolls back, and custom results can be reselected without generating again',
    (tester) async {
      final scene = _Scene();
      // A single rendered eye does not unlock a two-eye custom slider.
      scene.zones[0]['hasPatch'] = true;
      scene.zones[2]['values'] = [12, 0, 0, 64];
      scene.zones[2]['hasPatch'] = true;
      await tester.pumpWidget(scene.build());
      final wand = find.byTooltip('自定义局部 AI 指令');
      await tester.tap(wand);
      await tester.pumpAndSettle();
      expect(scene.events.removeLast(), 'custom');
      await _tap(tester, '鼻子');
      await tester.tap(wand);
      await tester.pumpAndSettle();
      expect(scene.effect, 3);
      expect(scene.events, isEmpty);
      expect(find.text('64'), findsOneWidget);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(Slider)),
      );
      await gesture.moveBy(const Offset(42, 0));
      await tester.pump();
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(scene.events.last, 'end');
      expect(scene.zones[2]['values'], [12, 0, 0, 64]);
      await tester.tap(wand);
      await tester.pumpAndSettle();
      expect(scene.events.last, 'custom');
    },
  );

  testWidgets(
    'brush replaces the parts and radius stays within normalized bounds',
    (tester) async {
      final scene = _Scene()..brushing = true;
      await tester.pumpWidget(scene.build(width: 240, scale: 2));
      expect(find.text('眼睛'), findsNothing);
      await _tap(tester, '擦除');
      expect(scene.brush, 1);
      await tester.tap(find.byType(Slider));
      await tester.pumpAndSettle();
      expect(scene.radius, inInclusiveRange(.003, .08));
      expect(scene.radius, isNot(.012));
      await _tap(tester, '移动');
      expect(scene.brush, 2);
      await _tap(tester, '恢复自动选区');
      await _tap(tester, '取消');
      await _tap(tester, '完成');
      expect(scene.events, ['reset', 'cancel', 'finish']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty list chooses a part, paired edits group and mixed sides stay separate',
    (tester) async {
      final scene = _Scene();
      await tester.pumpWidget(scene.build());
      await _tap(tester, '清单');
      expect(find.text('选择部位'), findsOneWidget);
      await tester.tap(find.text('耳朵').last);
      await tester.pumpAndSettle();
      expect(scene.result!.zones, [3, 4]);
      expect(scene.result!.action, 'edit');
      scene.zones[0]['values'][0] = 20;
      scene.zones[1]['values'][0] = 62;
      scene.zones[1]['enabled'] = false;
      scene.zones[3]['values'][1] = scene.zones[4]['values'][1] = 10;
      await _tap(tester, '清单');
      expect(find.text('已选 2 处'), findsOneWidget);
      expect(find.text('已停用 · 眼神清晰 62'), findsOneWidget);
      await tester.tap(find.byTooltip('启用画面右眼'));
      await tester.pumpAndSettle();
      expect(scene.result!.action, 'toggle');
      expect(scene.result!.zones, [1]);
      await _tap(tester, '清单');
      await tester.tap(find.byTooltip('移除双耳'));
      await tester.pumpAndSettle();
      expect(scene.result!.action, 'delete');
      expect(scene.result!.zones, [3, 4]);
      await _tap(tester, '清单');
      await _tap(tester, '重置调整');
      expect(scene.result!.action, 'reset');
    },
  );
}
