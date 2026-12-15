import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_image_progress.dart';

void main() {
  testWidgets(
    'estimated progress follows real stages and transfer bytes, never elapsed time',
    (tester) async {
      final run = AiImageRun();
      addTearDown(run.dispose);
      var stopped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 270,
                child: AiImageProgress(run: run, onStop: () => stopped = true),
              ),
            ),
          ),
        ),
      );
      expect(find.text('正在准备照片'), findsOneWidget);
      expect(find.text('约 5%'), findsOneWidget);
      run.waitForModel(submittingTask: true);
      await tester.pump(const Duration(seconds: 63));
      expect(find.text('已用 01:03'), findsOneWidget);
      expect(find.text('正在提交请求'), findsOneWidget);
      expect(find.text('约 15%'), findsOneWidget);
      run.taskStatus('PENDING');
      await tester.pump();
      expect(find.text('约 25%'), findsOneWidget);
      run.taskStatus('RUNNING');
      await tester.pump();
      expect(find.text('约 45%'), findsOneWidget);
      run.taskStatus('SUCCEEDED');
      await tester.pump();
      expect(find.text('约 80%'), findsOneWidget);
      run.receive(2048, null);
      await tester.pump();
      expect(find.text('已接收 2 KB'), findsOneWidget);
      run.receive(3072, 4096);
      await tester.pump();
      expect(find.text('正在接收图片'), findsOneWidget);
      expect(find.text('约 91%'), findsOneWidget);
      expect(
        tester
            .widgetList<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .map((step) => step.value),
        [.91],
      );
      run.checkImage();
      await tester.pump();
      expect(find.text('正在检查新图'), findsOneWidget);
      expect(find.text('约 98%'), findsOneWidget);
      await tester.tap(find.text('取消'));
      expect(stopped, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
    },
  );
}
