import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/capture_jobs_page.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';

import 'workflow_receipts_test.dart' as receipts;

void main() {
  Future<void> open(
    WidgetTester tester,
    Widget page, {
    required Size size,
    required double scale,
    required Finder ready,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(
          size.width > size.height ? Brightness.dark : Brightness.light,
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            padding: const EdgeInsets.only(top: 24, bottom: 24),
          ),
          child: child!,
        ),
        home: const SizedBox.shrink(),
        initialRoute: '/page',
        routes: {'/page': (_) => page},
      ),
    );
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (ready.evaluate().isNotEmpty) return;
    }
    expect(ready, findsWidgets);
  }

  const longPreset = '青灰旧巷电影感人像摄影城市旅拍街景预设第三版 · Nikon Z6 II';
  const longPlan = '周末下午人像外拍与生活纪实摄影长方案名测试';

  testWidgets('narrow task header keeps back, title and cleanup visible', (
    tester,
  ) async {
    final (state, _, _) = receipts.fixture();
    await open(
      tester,
      CaptureJobsPage(state: state),
      size: const Size(320, 568),
      scale: 2,
      ready: find.text('暂无出片任务'),
    );
    expect(find.byType(BackButton).hitTestable(), findsOneWidget);
    final title = tester.renderObject<RenderParagraph>(find.text('出片任务'));
    expect(title.didExceedMaxLines, isFalse);
    final cleanup = find.text('清理记录').hitTestable();
    expect(cleanup, findsOneWidget);
    await tester.tap(cleanup);
    await tester.pumpAndSettle();
    expect(find.text('取消').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long active preset fits a narrow plan form at 200% text', (
    tester,
  ) async {
    final (state, _, _) = receipts.fixture();
    final id = 'a' * 64;
    state.presets = [
      Preset({'id': id, 'displayName': longPreset}),
    ];
    final plan = {...receipts.plan().data, 'name': longPlan, 'preset': id};
    await tester.runAsync(
      () => CreativeStore(state).update((data) {
        data['plans'] = [plan];
        data['activePlan'] = plan['id'];
      }),
    );
    await open(
      tester,
      CapturePlansPage(state: state),
      size: const Size(320, 568),
      scale: 2,
      ready: find.byType(ListView),
    );
    final list = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    final preset = find.byKey(ValueKey('capture-preset-${plan['id']}-$id'));
    await tester.scrollUntilVisible(preset, 160, scrollable: list);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(preset);
    await tester.pumpAndSettle();
    await tester.tap(find.text('不自动套用').hitTestable().last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('启用此方案'), 160, scrollable: list);
    expect(find.text('启用此方案').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'landscape jobs scroll to the action and confirmation at 200% text',
    (tester) async {
      final (state, _, _) = receipts.fixture();
      await tester.runAsync(
        () => CreativeStore(state).update((data) {
          data['captureJobs'] = {
            'source': {
              'photo': {'name': 'DSC_0123456789123456789_周末人像试拍照片.JPG'},
              'plan': {'name': longPlan},
              'phase': 'awaitingStar',
            },
          };
        }),
      );
      await open(
        tester,
        CaptureJobsPage(state: state),
        size: const Size(568, 320),
        scale: 2,
        ready: find.byType(SliverList),
      );
      final stop = find.text('停止这张出片');
      await tester.scrollUntilVisible(
        stop,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(stop.hitTestable(), findsOneWidget);
      expect(find.textContaining('出片任务与相机接收独立').hitTestable(), findsNothing);
      await tester.tap(stop);
      await tester.pumpAndSettle();
      expect(find.text('返回').hitTestable(), findsOneWidget);
      expect(find.text('停止出片').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
