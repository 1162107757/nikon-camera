import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/copy_adjustments.dart';
import 'package:huevia/domain.dart';

class ReceiptCore extends HueviaCore {
  final calls = <Json>[];
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    expect(operation, 'photo.copyUndo');
    calls.add(payload);
    return {'restored': 2, 'keptNewer': 0};
  }
}

void main() {
  Future<void> open(
    WidgetTester tester,
    ReceiptCore core, {
    bool accessible = false,
    bool Function()? isCurrent,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(accessibleNavigation: accessible),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                for (final count in [2, 3])
                  TextButton(
                    onPressed: () => showCopyReceipt(context, core, 'alice', {
                      'changed': count,
                      'skipped': 0,
                      'receipt': 'receipt-$count',
                    }, isCurrent: isCurrent),
                    child: Text('复制 $count 张'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('复制 2 张'));
    await tester.pumpAndSettle();
  }

  for (final accessible in [false, true]) {
    testWidgets(
      'Copy receipt automatically disappears with Undo (accessible=$accessible)',
      (tester) async {
        final core = ReceiptCore();
        await open(tester, core, accessible: accessible);
        expect(find.text('已复制到 2 张照片'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        expect(find.text('已复制到 2 张照片'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text('已复制到 2 张照片'), findsNothing);
        expect(find.text('撤销'), findsNothing);
        expect(core.calls, isEmpty);
      },
    );
  }

  testWidgets('Copy receipt closes immediately when requested', (tester) async {
    final core = ReceiptCore();
    await open(tester, core);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('已复制到 2 张照片'), findsNothing);
    expect(core.calls, isEmpty);
  });

  testWidgets(
    'A newer copy replaces queued receipts and retains the correct Undo',
    (tester) async {
      final core = ReceiptCore();
      await open(tester, core);
      await tester.tap(find.text('复制 3 张'));
      await tester.pumpAndSettle();
      expect(find.text('已复制到 2 张照片'), findsNothing);
      expect(find.text('已复制到 3 张照片'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(core.calls.single, {'owner': 'alice', 'receipt': 'receipt-3'});
      expect(find.text('已撤销 2 张'), findsOneWidget);
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    },
  );

  testWidgets('A stale account cannot undo from a receipt', (tester) async {
    var current = true;
    final core = ReceiptCore();
    await open(tester, core, isCurrent: () => current);
    current = false;
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(core.calls, isEmpty);
  });
}
