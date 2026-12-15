import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/portrait_batch.dart';

class _BatchCore extends HueviaCore {
  final calls = <(String, Json)>[];

  @override
  Future<Json> call(
    String operation, [
    Json arguments = const {},
    String? jobId,
  ]) async {
    calls.add((operation, arguments));
    switch (operation) {
      case 'draft.load':
        return {'sourceSha': 'target-sha'};
      case 'media.retouchDescribe':
      case 'media.retouchAnalyze':
        return {
          'localData': 'target-layout',
          'portrait': {
            'faces': [
              {'cx': .3, 'cy': .5, 'rx': .1, 'ry': .1},
              {'cx': .7, 'cy': .5, 'rx': .1, 'ry': .1},
            ],
          },
        };
      case 'portrait.batchApply':
        return {'changed': 1, 'skipped': 0, 'receipt': 'batch-receipt'};
      case 'portrait.batchUndo':
        return {'restored': 0, 'keptNewer': 1};
      default:
        throw AppFailure(operation);
    }
  }

  @override
  Future<void> cancel(String jobId) async {}
}

void main() {
  testWidgets(
    'Portrait sync requires a target face and carries only chosen settings',
    (tester) async {
      tester.view.physicalSize = const Size(970, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final core = _BatchCore();
      final app = AppState(core)
        ..session = {
          'user': {'id': 'owner'},
        };
      addTearDown(app.dispose);
      const source = Photo('/originals/source.jpg', 'source.jpg', {});
      const target = Photo('/originals/group.jpg', 'group.jpg', {});
      await tester.pumpWidget(
        MaterialApp(
          home: PortraitBatchPage(
            state: app,
            source: source,
            sourceSha: 'source-sha',
            recipe: {...Recipe().data, 'localData': 'source-edits'},
            sourceFace: 0,
            candidates: const [source, target],
            albumLabel: '同组照片',
            owner: 'owner',
            isSourceCurrent: () => true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '同步精修'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('group.jpg'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '确认同一人'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.widgetWithText(ChoiceChip, '人物 2'));
      await tester.pump();
      await tester.tap(find.text('确认同一人'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, '面部补光'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('同步精修 · 1 张'));
      await tester.pumpAndSettle();
      final payload = core.calls
          .singleWhere((call) => call.$1 == 'portrait.batchApply')
          .$2;
      expect(payload['sourceFace'], 0);
      expect(payload['sourceSha'], 'source-sha');
      expect(payload['light'], false);
      expect(payload['targets'], [
        {
          'path': '/originals/group.jpg',
          'analysis': 'target-layout',
          'face': 1,
          'sourceSha': 'target-sha',
        },
      ]);
      await tester.tap(find.text('撤销本次同步'));
      await tester.pumpAndSettle();
      expect(core.calls.last.$1, 'portrait.batchUndo');
      expect(core.calls.last.$2, {
        'owner': 'owner',
        'receipt': 'batch-receipt',
      });
      expect(find.text('已撤销 0 张，保留 1 张后续修改'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
