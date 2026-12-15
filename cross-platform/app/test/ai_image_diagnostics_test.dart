import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_image_diagnostics.dart';
import 'package:huevia/ai_retouch_providers.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/feedback.dart';
import 'package:huevia/help.dart';
import 'package:huevia/theme.dart';

const _id = '5b9ad785-e791-48c2-afb5-81d4ac64819e';
const _model = 'qwen-image-2.1-turbo';

class _Account extends AppState {
  _Account() : super(HueviaCore());
  void login(String owner, {bool pending = false}) {
    session = {
      'user': {'id': owner},
      'logoutPending': pending,
    };
    notifyListeners();
  }
}

Future<void> _record(
  String owner, {
  AiProvider provider = AiProvider.aliyun,
  String model = _model,
  int elapsed = 42000,
  String error = 'InternalError',
  String request = _id,
}) => recordAiImageDiagnostic(
  owner: owner,
  provider: provider,
  model: model,
  maxEdge: 1280,
  width: 1280,
  height: 854,
  bytes: 201234,
  elapsedMs: elapsed,
  asyncMode: false,
  success: false,
  httpStatus: 500,
  errorCode: error,
  requestId: request,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(HueviaCore.channel, (_) async => '{}');
    addTearDown(
      () => messenger.setMockMethodCallHandler(HueviaCore.channel, null),
    );
  });

  test('only the local export includes the active account’s safe generation metadata', () async {
    const owner = 'private-account';
    final state = _Account()..login(owner);
    await _record(owner);
    await _record('separate-owner', elapsed: 5960);
    final snapshot = await diagnosticSnapshot(state);
    final request = (snapshot['aiImageRequests'] as List).single as Json;
    expect(request['at'], isA<String>());
    expect({...request}..remove('at'), {
      'provider': 'aliyun',
      'model': _model,
      'mode': 'sync',
      'maxEdge': 1280,
      'width': 1280,
      'height': 854,
      'bytes': 201234,
      'elapsedMs': 42000,
      'success': false,
      'httpStatus': 500,
      'errorCode': 'InternalError',
      'requestId': _id,
    });
    expect(jsonEncode(snapshot), isNot(contains(owner)));
    expect(feedbackDiagnostics(snapshot), isNot(contains('aiImageRequests')));
    state.login(owner, pending: true);
    expect(await diagnosticSnapshot(state), isNot(contains('aiImageRequests')));
  });

  test('custom endpoints, untrusted model names, error text and malformed IDs stay out', () async {
    const owner = 'redaction';
    await _record(
      owner,
      model: 'private-model',
      error: 'InternalError.Algo\nprivate-key',
      request: '$_id private-path',
    );
    await _record(owner, provider: AiProvider.custom);
    final records = aiImageDiagnostics(owner);
    expect(records, hasLength(2));
    for (final record in records) {
      expect(record['model'], 'custom');
      expect(record, isNot(contains('errorCode')));
      expect(record, isNot(contains('requestId')));
    }
    expect(jsonEncode(records), isNot(contains('private')));
  });

  test(
    'model probes stay in the current account’s manual export only',
    () async {
      const owner = 'probe-owner';
      final state = _Account()..login(owner);
      recordAiModelTestDiagnostic(
        owner: owner,
        provider: AiProvider.aliyun,
        model: 'qwen3-vl-plus',
        image: false,
        success: false,
        httpStatus: 404,
        errorCode: 'ModelNotFound',
        requestId: _id,
      );
      final snapshot = await diagnosticSnapshot(state);
      final row = (snapshot['aiModelTests'] as List).single as Json;
      expect(DateTime.parse(row['at']).isUtc, isTrue);
      expect({...row}..remove('at'), {
        'type': 'color',
        'provider': 'aliyun',
        'model': 'qwen3-vl-plus',
        'result': 'failed',
        'httpStatus': 404,
        'errorCode': 'ModelNotFound',
        'requestId': _id,
      });
      expect(snapshot, isNot(contains('aiImageRequests')));
      expect(jsonEncode(snapshot), isNot(contains(owner)));
      expect(feedbackDiagnostics(snapshot), isNot(contains('aiModelTests')));
      state.login('other-owner');
      expect(await diagnosticSnapshot(state), isNot(contains('aiModelTests')));
      state.login(owner, pending: true);
      expect(await diagnosticSnapshot(state), isNot(contains('aiModelTests')));
    },
  );

  test('model probes bound history and filter unsafe fields at export', () {
    const owner = 'bounded-probes';
    for (var i = 0; i < 10; i++) {
      recordAiModelTestDiagnostic(
        owner: owner,
        provider: AiProvider.doubao,
        model: 'private-model',
        image: true,
        success: false,
        httpStatus: 420 + i,
        errorCode: 'QuotaExceeded\nprivate-key',
        requestId: '20261214223012A12233445566778899ABCD private',
      );
    }
    final tests = aiModelTests(owner);
    expect(tests, hasLength(8));
    expect(tests.first['httpStatus'], 422);
    expect(tests.last['httpStatus'], 429);
    expect(tests.last['model'], 'custom');
    expect(tests.last, isNot(contains('requestId')));
    expect(tests.last, isNot(contains('errorCode')));
    tests.last['model'] = 'private';
    expect(jsonEncode(aiModelTests(owner)), isNot(contains('private')));
  });

  test(
    'the trace is bounded and exported copies cannot mutate retained entries',
    () async {
      for (var i = 0; i < 12; i++) {
        await _record('bounded', elapsed: i);
      }
      final records = aiImageDiagnostics('bounded');
      expect(records, hasLength(8));
      expect(records.first['elapsedMs'], 4);
      expect(records.last['elapsedMs'], 11);
      records.first['untrusted'] = 'private-path';
      expect(
        jsonEncode(aiImageDiagnostics('bounded')),
        isNot(contains('private-path')),
      );
    },
  );

  testWidgets('a user switch retires the open diagnostic report', (
    tester,
  ) async {
    final state = _Account()..login('first-account');
    await _record('first-account');
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: DiagnosticsPage(state: state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('AI 出图记录'), findsOneWidget);
    state.login('new-account');
    await tester.pumpAndSettle();
    expect(find.textContaining('AI 出图记录'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '导出 JSON'))
          .onPressed,
      isNull,
    );
  });
}
