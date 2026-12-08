import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor_more.dart';
import 'package:huevia/split_compare.dart';

import 'editor_menu_prototype_test.dart';
import 'editor_color_workspace_test.dart' show frames;

class CreativeMenuCore extends PrototypeMenuCore {
  final fixture = object(
    jsonDecode(File('test/fixtures/automatic-region.json').readAsStringSync()),
  );
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'media.reviewPreview') {
      return {
        'path': File('test/fixtures/creative-analysis.png').absolute.path,
        'width': 64,
        'height': 64,
      };
    }
    if (op == 'media.retouchAnalyze' && payload['mode'] == 'selection') {
      return {
        'coverage': base64Encode(
          List.generate(128 * 128, (i) => i % 128 < 64 ? 255 : 0),
        ),
        'size': 128,
      };
    }
    if (op == 'local.describe') {
      return payload['localData'] == fixture['localData']
          ? fixture
          : {
              'localData': '',
              'sha256': 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
              'regions': [],
            };
    }
    if (op == 'local.change') return fixture;
    return super.call(op, payload, jobId);
  }
}

Future<void> openCreative(WidgetTester tester, String label) async {
  final more = find.byWidgetPredicate(
    (x) => x is EditorHeaderButton && x.label == '更多照片操作和重置',
  );
  await tester.tap(more);
  await frames(tester, count: 3);
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await frames(tester, count: 4);
}

void main() {
  testWidgets(
    'recipe controls open inline and return without reloading or losing zoom',
    (tester) async {
      final h = await openMenu(tester);
      await frames(tester, count: 16);
      zoomMenu(tester);
      await tester.pump();
      final image = tester.element(find.byType(SplitCompare)),
          zoom = h.viewport.zoom,
          focus = h.viewport.focus,
          framesBefore = h.core.returnedFrames.length;
      await openCreative(tester, '调色配方卡');
      expect(find.text('配方名称'), findsOneWidget);
      expect(tester.element(find.byType(SplitCompare)), same(image));
      expect(h.viewport.zoom, closeTo(zoom, 1e-6));
      expect(h.viewport.focus, focus);
      expect(
        h.routes.pushes,
        2,
        reason: 'Only the more-menu popup opens a route',
      );
      expect(h.core.returnedFrames.length, framesBefore);
      await tester.tap(
        find.byWidgetPredicate(
          (x) => x is EditorHeaderButton && x.label == '返回上一级工具',
        ),
      );
      await frames(tester, count: 4);
      expect(h.state.creativeController, isNull);
      expect(tester.element(find.byType(SplitCompare)), same(image));
      expect(h.core.returnedFrames.length, framesBefore);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'automatic local selection keeps the shared photo and immediate back action',
    (tester) async {
      final h = await openMenu(tester, suppliedCore: CreativeMenuCore());
      zoomMenu(tester);
      await tester.pump();
      final image = tester.element(find.byType(SplitCompare)),
          zoom = h.viewport.zoom;
      await openCreative(tester, '智能局部预设');
      await untilMenu(
        tester,
        () =>
            h.state.creativeController != null &&
            h.state.creativeController.busy == false,
      );
      expect(find.text('应用到人物'), findsOneWidget);
      expect(h.state.creativeController.error, isNull);
      expect(tester.element(find.byType(SplitCompare)), same(image));
      expect(h.viewport.zoom, closeTo(zoom, 1e-6));
      expect(
        find.byWidgetPredicate(
          (x) => x is EditorHeaderButton && x.label == '返回上一级工具',
        ),
        findsOneWidget,
      );
      expect(
        h.routes.pushes,
        2,
        reason: 'The local controls stay inside the editor',
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'preset checks identify real clipped pixels and show a zoom-aligned warning',
    (tester) async {
      final h = await openMenu(tester, suppliedCore: CreativeMenuCore());
      zoomMenu(tester);
      await tester.pump();
      final image = tester.element(find.byType(SplitCompare)),
          zoom = h.viewport.zoom;
      await openCreative(tester, '预设体检');
      await untilMenu(
        tester,
        () =>
            h.state.creativeController != null &&
            h.state.creativeController.busy == false,
      );
      expect(h.state.creativeController.error, isNull);
      expect(find.text('高光位置'), findsOneWidget);
      await tester.tap(find.text('高光位置'));
      await frames(tester, count: 4);
      expect(
        tester.widget<SplitCompare>(find.byType(SplitCompare)).warning,
        isNotNull,
      );
      expect(tester.element(find.byType(SplitCompare)), same(image));
      expect(h.viewport.zoom, closeTo(zoom, 1e-6));
      expect(h.routes.pushes, 2, reason: 'The check stays inside the editor');
      expect(tester.takeException(), isNull);
    },
  );
}
