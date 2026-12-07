import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/feedback.dart';
import 'package:huevia/support_inbox_api.dart';
import 'package:huevia/theme.dart';

class _FeedbackService extends SupportInboxApi {
  final requests = <(String, String, String, Json?)>[];
  final results = <Completer<String>>[];

  @override
  Future<String> sendFeedback(
    String message, {
    required String requestId,
    String contact = '',
    Json? diagnostics,
  }) {
    requests.add((message, requestId, contact, diagnostics));
    final result = Completer<String>();
    results.add(result);
    return result.future;
  }
}

void main() {
  const message = Key('feedback-message');
  const submit = Key('feedback-submit');
  const attach = Key('feedback-attach-diagnostics');
  const id = '9b015321-36ef-42c7-b69b-ec4923709190';

  testWidgets('unchecked feedback never collects diagnostics', (tester) async {
    final state = AppState(HueviaCore());
    addTearDown(state.dispose);
    final service = _FeedbackService();
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: FeedbackPage(
          state: state,
          service: service,
          readDiagnostics: (_) =>
              throw StateError('Unexpected diagnostic read'),
        ),
      ),
    );
    expect(tester.widget<CheckboxListTile>(find.byKey(attach)).value, isFalse);
    await tester.tap(find.byKey(submit));
    await tester.pump();
    expect(service.requests, isEmpty);
    await tester.enterText(find.byKey(message), ' 相机照片没有加载 ');
    await tester.tap(find.byKey(submit));
    await tester.pump();
    expect(service.requests.single.$1, '相机照片没有加载');
    expect(service.requests.single.$4, isNull);
    service.results.single.complete(id);
    await tester.pump();
    expect(find.text('反馈已提交'), findsOneWidget);
    expect(find.text(id), findsOneWidget);
  });

  testWidgets('opt-in attaches a bounded snapshot once and reuses retry id', (
    tester,
  ) async {
    final state = AppState(HueviaCore());
    addTearDown(state.dispose);
    final service = _FeedbackService();
    var reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: FeedbackPage(
          state: state,
          service: service,
          readDiagnostics: (_) async {
            reads++;
            return {
              'schema': 1,
              'application': {
                'platform': 'android',
                'version': '0.31.43-test',
                'build': 289,
                'systemVersion': 'private-build-property',
              },
              'camera': {
                'available': true,
                'connected': false,
                'trace': ['wall_ms=1 mono_ms=1 event=PTP_CLOSED'],
              },
              'appStability': {
                'available': true,
                'model': 'private',
                'processExitHistory': [
                  {'message': 'private'},
                ],
              },
              'operations': [],
              'photos': ['private.jpg'],
            };
          },
        ),
      ),
    );
    await tester.enterText(find.byKey(message), '手机热点切后台断开');
    await tester.enterText(
      find.byKey(const Key('feedback-contact')),
      'user@example.test',
    );
    await tester.tap(find.byKey(attach));
    await tester.pump();
    expect(reads, 0);
    await tester.tap(find.byKey(submit));
    await tester.pump();
    final first = service.requests.single;
    expect(reads, 1);
    expect(first.$3, 'user@example.test');
    expect(first.$4!['application'], {
      'platform': 'android',
      'version': '0.31.43-test',
      'build': 289,
    });
    expect(first.$4!['camera']['trace'], isNotEmpty);
    expect(first.$4.toString(), isNot(contains('private')));
    expect(tester.widget<FilledButton>(find.byKey(submit)).onPressed, isNull);
    service.results.first.completeError(const AppFailure('网络超时'));
    await tester.pump();
    expect(find.text('网络超时'), findsOneWidget);
    await tester.tap(find.byKey(submit));
    await tester.pump();
    expect(service.requests.last, first);
    expect(reads, 1);
    service.results.last.complete(id);
    await tester.pump();
    expect(find.byKey(const Key('feedback-receipt')), findsOneWidget);
  });
}
