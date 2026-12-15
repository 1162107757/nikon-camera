import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';

const _origin = 'https://dashscope.aliyuncs.com';
const _tasks = '$_origin/api/v1/tasks';
const _model = 'qwen-image-2.1-turbo';
const _secret = 'fixture-recovery-key';
const _config = AiServiceConfig(
  provider: AiProvider.aliyun,
  baseUrl: '$_origin/compatible-mode/v1',
  apiKey: _secret,
  imageModel: _model,
);
const _id = '8ac41572-1264-4c41-9de7-cc04a3c96707';
const _prior = '048f4c14-2819-4c92-9147-83759ee72372';
const _other = 'd861091e-31bb-4bf8-9020-172d53f0cd46';
const _image =
    'https://dashscope-a717.oss-accelerate.aliyuncs.com/foo.png?'
    'Expires=1893456000&OSSAccessKeyId=sample&Signature=private-signature%2B%2F%3D';
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR4nGMQWm3yHx9mGBkKAKq5fAFPbl0bAAAAAElFTkSuQmCC',
);

http.Response _json(Map<String, Object> data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _result({
  String id = _id,
  String status = 'SUCCEEDED',
  String image = _image,
  String? model,
}) => _json({
  'output': {
    'task_id': id,
    'task_status': status,
    'model_name': ?model,
    'choices': [
      {
        'finish_reason': 'stop',
        'message': {
          'role': 'assistant',
          'content': [
            {'image': image, 'type': 'image'},
          ],
        },
      },
    ],
  },
});

class _Fixture {
  _Fixture(this.replies, {this.config = _config});
  final AiServiceConfig config;
  final List<FutureOr<http.Response>> replies;
  final calls = <http.Request>[];
  late final api = AiRetouchApi(
    config,
    client: MockClient((r) async {
      calls.add(r);
      if (calls.length > replies.length) {
        return http.Response('extra call', 400);
      }
      return replies[calls.length - 1];
    }),
  );
}

void _checkApiRequest(http.Request request, String path) {
  expect(request.method, 'GET');
  expect(request.url.origin + request.url.path, path);
  expect(request.url.toString(), isNot(contains(_secret)));
  expect(request.headers['authorization'], 'Bearer $_secret');
  expect(request.headers['x-dashscope-async'], isNull);
  expect(request.bodyBytes, isEmpty);
  expect(request.followRedirects, isFalse);
}

final _rejected = throwsA(
  isA<AiServiceException>().having(
    (e) => e.message,
    'sanitized message',
    allOf(
      isNot(contains(_secret)),
      isNot(contains('private-signature')),
      isNot(contains('private-reply')),
    ),
  ),
);

Map<String, Object> _row(
  String id, {
  int? createdAt,
  String model = _model,
  String status = 'SUCCEEDED',
}) => {
  'task_id': id,
  'model_name': model,
  'status': status,
  'gmt_create': ?createdAt,
};

void main() {
  test('recent tasks query only this Qwen model, filter, deduplicate and sort by creation time', () async {
    final t = DateTime.now().millisecondsSinceEpoch - 60000;
    final run = _Fixture([
      _json({
        'page_no': 1,
        'page_size': 20,
        'total': 25,
        'total_page': 2,
        'data': [
          {..._row(_prior), 'end_time': t - 2},
          {..._row(_other), 'start_time': t - 1, 'end_time': t + 3},
          _row(_id, createdAt: t, model: 'qwen-image-3.0'),
          _row(_id, createdAt: t, status: 'RUNNING'),
          _row('../invalid', createdAt: t),
          _row('1e76823a-4fab-4af6-afa5-b9d7c95ea810'),
          _row(
            '4d7fe712-18df-4031-9485-ffd8b38d3437',
            createdAt: t,
            model: 'another-model',
          ),
          _row(
            'be00a056-d90e-495d-8646-8a2ee29579b2',
            createdAt: t,
            status: 'FAILED',
          ),
          null,
          {..._row(_id, createdAt: t), 'start_time': t + 1, 'end_time': t + 2},
          _row(_id, createdAt: t),
        ],
      }),
      _json({
        'page_no': 2,
        'page_size': 20,
        'total_page': 2,
        'total': 25,
        'data': [],
      }),
    ]);
    final first = await run.api.recentImageTasks();
    expect(first.items.map((item) => item.id), [_id, _other, _prior]);
    expect(first.items.map((item) => item.createdAt.millisecondsSinceEpoch), [
      t,
      t - 1,
      t - 2,
    ]);
    expect(first.hasMore, isTrue);
    final last = await run.api.recentImageTasks(page: 2);
    expect(last.items, isEmpty);
    expect(last.hasMore, isFalse);
    expect(run.calls, hasLength(2));
    for (final (index, request) in run.calls.indexed) {
      _checkApiRequest(request, _tasks);
      expect(request.url.queryParameters, {
        'model_name': _model,
        'status': 'SUCCEEDED',
        'page_no': (index + 1).toString(),
        'page_size': '20',
      });
    }
    await expectLater(run.api.recentImageTasks(page: 0), _rejected);
    expect(run.calls, hasLength(2));
  });

  test(
    'no tasks are exposed on list access denial or malformed results',
    () async {
      for (final reply in [
        http.Response('private-reply', 403),
        _json({'data': 'private-reply'}),
      ]) {
        final run = _Fixture([reply]);
        await expectLater(run.api.recentImageTasks(), _rejected);
        _checkApiRequest(run.calls.single, _tasks);
      }
    },
  );

  test('recovering a previous image only gets its detail and the signed OSS result', () async {
    final run = _Fixture([
      _result(),
      http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'}),
    ]);
    final progress = <(int, int?)>[];
    final image = await run.api.recoverImage(
      taskId: _id,
      onReceive: (received, total) => progress.add((received, total)),
    );
    expect(image, _png);
    expect(progress.last, (_png.length, _png.length));
    expect(run.calls, hasLength(2));
    _checkApiRequest(run.calls.first, '$_tasks/$_id');
    expect(run.calls.first.url.hasQuery, isFalse);
    final download = run.calls.last;
    expect(download.method, 'GET');
    expect(download.url.toString(), _image);
    expect(download.bodyBytes, isEmpty);
    expect(download.followRedirects, isFalse);
    expect(download.headers['authorization'], isNull);
    expect(download.headers['x-goog-api-key'], isNull);
    expect(download.headers['x-dashscope-async'], isNull);
    expect(download.headers.values.join(' '), isNot(contains(_secret)));
  });

  test(
    'tasks from another origin and requests without a key are blocked locally',
    () async {
      for (final config in [
        const AiServiceConfig(
          baseUrl: '$_origin/compatible-mode/v1',
          apiKey: _secret,
          imageModel: _model,
        ),
        const AiServiceConfig(
          provider: AiProvider.aliyun,
          baseUrl: 'https://other.example/v1',
          apiKey: _secret,
          imageModel: _model,
        ),
        const AiServiceConfig(
          provider: AiProvider.aliyun,
          baseUrl: '$_origin/compatible-mode/v1',
          imageModel: _model,
        ),
        const AiServiceConfig(
          provider: AiProvider.openai,
          baseUrl: 'https://api.openai.com/v1',
          apiKey: _secret,
          imageModel: _model,
        ),
      ]) {
        final run = _Fixture([], config: config);
        await expectLater(run.api.recentImageTasks(), _rejected);
        await expectLater(run.api.recoverImage(taskId: _id), _rejected);
        expect(run.calls, isEmpty);
      }
    },
  );

  test('task IDs cannot change the path, query or download host', () async {
    for (final id in [
      '',
      '../other',
      '$_id?key=abc',
      '$_id#section',
      '$_id%2Fother',
      _image,
    ]) {
      final run = _Fixture([]);
      await expectLater(run.api.recoverImage(taskId: id), _rejected);
      expect(run.calls, isEmpty);
    }
  });

  test('failed, incomplete, expired and unrelated tasks never fetch an image or start a generation', () async {
    for (final detail in [
      _result(id: _other),
      _result(model: 'qwen-image-3.0'),
      for (final state in [
        'FAILED',
        'RUNNING',
        'PENDING',
        'CANCELED',
        'UNKNOWN',
      ])
        _result(status: state),
      _result(
        image: 'https://other.example/foo.png?Signature=private-signature',
      ),
      http.Response('private-reply', 403),
      http.Response('private-reply', 404),
      http.Response('private-reply', 500),
    ]) {
      final run = _Fixture([detail]);
      await expectLater(run.api.recoverImage(taskId: _id), _rejected);
      _checkApiRequest(run.calls.single, '$_tasks/$_id');
    }
  });

  test(
    'a failed result download never redirects, authenticates or resubmits',
    () async {
      for (final download in [
        http.Response(
          '',
          307,
          headers: {'location': 'https://other.example/secret.png'},
        ),
        http.Response('private-reply', 403),
        http.Response('not an image', 200),
      ]) {
        final run = _Fixture([_result(), download]);
        await expectLater(run.api.recoverImage(taskId: _id), _rejected);
        expect(run.calls.map((r) => r.method), ['GET', 'GET']);
        expect(run.calls.last.url.toString(), _image);
        expect(run.calls.last.headers['authorization'], isNull);
        expect(run.calls.last.followRedirects, isFalse);
      }
    },
  );

  testWidgets('canceling recovery ignores late success without a download', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final run = _Fixture([pending.future]);
    final done = expectLater(run.api.recoverImage(taskId: _id), _rejected);
    await tester.pump();
    _checkApiRequest(run.calls.single, '$_tasks/$_id');
    run.api.cancel();
    await tester.pump();
    pending.complete(_result());
    await tester.pump(const Duration(seconds: 30));
    await done;
    expect(run.calls, hasLength(1));
  });
}
