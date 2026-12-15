import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';

const _origin = 'https://dashscope.aliyuncs.com';
const _secret = 'test-only-dashscope-secret';
const _config = AiServiceConfig(
  provider: AiProvider.aliyun,
  baseUrl: '$_origin/compatible-mode/v1',
  apiKey: _secret,
  imageModel: 'qwen-image-2.1-turbo',
);
const _prompt = '保留构图，改为冬日傍晚';
const _taskId = 'd8dea022-e25f-408d-88c8-25c3cc5c1bdd';
const _responseId = '9bd58b37-9d5e-4b67-9b30-b6cc42f3ca51';
const _submit = '$_origin/api/v1/services/aigc/image-generation/generation';
const _poll = '$_origin/api/v1/tasks/$_taskId';
const _bucket = 'dashscope-result-sz.oss-cn-shenzhen.aliyuncs.com';
const _signedImage =
    'https://$_bucket/result/one.png?Expires=1893456000&'
    'OSSAccessKeyId=example&Signature=private-signature%2B%2F%3D';
const _interval = Duration(seconds: 3);
final _jpeg = Uint8List.fromList([255, 216, 255, 225, 0, 2, 255, 217]);
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR4nGMQWm3yHx9mGBkKAKq5fAFPbl0bAAAAAElFTkSuQmCC',
);

http.Response _reply(
  String status, {
  String id = _taskId,
  String? image,
  String? code,
}) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'request_id': status == 'PENDING' ? _taskId : _responseId,
      'output': {
        'task_id': id,
        'task_status': status,
        if (code != null) ...{'code': code, 'message': 'private-reply'},
        if (image != null)
          'choices': [
            {
              'finish_reason': 'stop',
              'message': {
                'role': 'assistant',
                'content': [
                  {'image': image},
                ],
              },
            },
          ],
      },
    }),
  ),
  200,
  headers: {'content-type': 'application/json'},
);

class _Scenario {
  _Scenario(this.responses);

  final List<FutureOr<http.Response>> responses;
  final requests = <http.Request>[];
  final stages = <String>[];
  final progress = <(int, int?)>[];

  late final api = AiRetouchApi(
    _config,
    client: MockClient((request) async {
      requests.add(request);
      if (requests.length > responses.length) {
        return http.Response('unexpected', 500);
      }
      return responses[requests.length - 1];
    }),
  );

  Future<Uint8List> start() => api.generate(
    jpeg: _jpeg,
    prompt: _prompt,
    useTask: true,
    onTaskStatus: stages.add,
    onReceive: (received, total) => progress.add((received, total)),
  );
}

final _safeError = isA<AiServiceException>().having(
  (e) => e.message,
  'no server text, signed query or key',
  allOf(
    isNot(contains('private-reply')),
    isNot(contains('private-signature')),
    isNot(contains(_secret)),
  ),
);

void main() {
  testWidgets(
    'creation and polling share a client; signed download is isolated',
    (tester) async {
      final clientIds = <int>[];
      final auth = <String?>[];
      var clients = 0;
      final large = Uint8List(600 * 1024)..setAll(0, _png);
      await http.runWithClient(
        () async {
          final api = AiRetouchApi(_config);
          final result = api.generate(
            jpeg: _jpeg,
            prompt: _prompt,
            useTask: true,
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          await tester.pump(const Duration(seconds: 2));
          final bytes = await result;
          expect(bytes.length, large.length);
          expect(bytes.take(_png.length), _png);
        },
        () {
          final id = ++clients;
          return MockClient((request) async {
            clientIds.add(id);
            auth.add(request.headers['authorization']);
            if (request.url.host == _bucket) {
              return http.Response.bytes(large, 200);
            }
            if (clientIds.length < 3) return _reply('RUNNING');
            return _reply('SUCCEEDED', image: _signedImage);
          });
        },
      );
      expect(clientIds, [1, 1, 1, 2]);
      expect(auth, [for (var i = 0; i < 3; i++) 'Bearer $_secret', null]);
    },
  );

  test('accepts rotating Qwen result hosts without changing the signature or sending a key', () async {
    for (final host in [
      'dashscope-a717.oss-accelerate.aliyuncs.com',
      'dashscope-66f3.oss-cn-hangzhou.aliyuncs.com',
      'dashscope-0484.oss-cn-wulanchabu-acdr-1.aliyuncs.com',
      'dashscope-result-sh.oss-accelerate.aliyuncs.com',
    ]) {
      final image = _signedImage.replaceFirst(_bucket, host);
      final run = _Scenario([
        _reply('SUCCEEDED', image: image),
        http.Response.bytes(_png, 200),
      ]);
      expect(await run.start(), _png);
      expect(run.api.completedImageTask, _taskId);
      expect(run.requests.map((r) => r.method), ['POST', 'GET']);
      final req = run.requests.last;
      expect(req.url.toString(), image);
      expect(req.followRedirects, false);
      expect(req.headers['authorization'], isNull);
    }
  });

  testWidgets('a transient 500 on a status query only repeats the GET', (
    tester,
  ) async {
    final run = _Scenario([
      _reply('PENDING'),
      http.Response('{"code":"InternalError"}', 500),
      _reply('SUCCEEDED', image: _signedImage),
      http.Response.bytes(_png, 200),
    ]);
    final done = expectLater(run.start(), completion(equals(_png)));
    await tester.pump();
    await tester.pump(_interval);
    await tester.pump(const Duration(seconds: 4));
    expect(run.requests, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    await done;
    expect(run.requests.map((r) => r.method), ['POST', 'GET', 'GET', 'GET']);
    expect(run.requests[1].url, run.requests[2].url);
  });

  testWidgets('status outages back off and stop after two GET retries', (
    tester,
  ) async {
    final run = _Scenario([
      _reply('RUNNING'),
      for (var i = 0; i < 3; i++)
        http.Response('{"code":"InternalError"}', 503),
    ]);
    final done = expectLater(run.start(), throwsA(_safeError));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(run.requests, hasLength(2));
    await tester.pump(const Duration(seconds: 5));
    expect(run.requests, hasLength(3));
    await tester.pump(const Duration(seconds: 9));
    expect(run.requests, hasLength(3));
    await tester.pump(const Duration(seconds: 1));
    await done;
    await tester.pump(const Duration(seconds: 30));
    expect(run.requests.map((r) => r.url.toString()), [
      _submit,
      _poll,
      _poll,
      _poll,
    ]);
    expect(run.stages, ['RUNNING']);
  });

  testWidgets('a running task slows down after the first 30 seconds', (
    tester,
  ) async {
    final run = _Scenario([
      for (var i = 0; i < 16; i++) _reply('RUNNING'),
      _reply('SUCCEEDED', image: _signedImage),
      http.Response.bytes(_png, 200),
    ]);
    final done = expectLater(run.start(), completion(equals(_png)));
    await tester.pump();
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(seconds: 2));
      expect(run.requests, hasLength(i + 2));
    }
    await tester.pump(const Duration(seconds: 4));
    expect(run.requests, hasLength(16));
    await tester.pump(const Duration(seconds: 1));
    await done;
    expect(run.requests.where((r) => r.method == 'POST'), hasLength(1));
    expect(run.stages, ['RUNNING', 'SUCCEEDED']);
  });

  testWidgets('the overall deadline stops polling a long-running task', (
    tester,
  ) async {
    final run = _Scenario([for (var i = 0; i < 100; i++) _reply('RUNNING')]);
    final done = expectLater(
      run.start(),
      throwsA(
        _safeError.having((e) => e.message, 'deadline', contains('等待百炼任务超时')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(minutes: 4));
    await done;
    final calls = run.requests.length;
    await tester.pump(const Duration(seconds: 20));
    expect(run.requests, hasLength(calls));
    expect(run.requests.where((r) => r.method == 'POST'), hasLength(1));
    expect(run.api.completedImageTask, isNull);
  });

  testWidgets('an unaccepted submission is never retried', (tester) async {
    final run = _Scenario([
      http.Response(
        '{"code":"InternalError","request_id":"$_responseId"}',
        500,
      ),
    ]);
    final done = expectLater(
      run.start(),
      throwsA(
        _safeError
            .having((e) => e.requestId, 'request ID', _responseId)
            .having((e) => e.httpStatus, 'HTTP', 500)
            .having((e) => e.errorCode, 'error code', 'InternalError'),
      ),
    );
    await tester.pump();
    await done;
    await tester.pump(const Duration(minutes: 5));
    expect(run.requests.single.method, 'POST');
  });

  testWidgets(
    'submits one edit, polls the same task, and fetches only the signed image without credentials',
    (tester) async {
      final run = _Scenario([
        _reply('PENDING'),
        _reply('RUNNING'),
        _reply('SUCCEEDED', image: _signedImage),
        http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'}),
      ]);
      final done = expectLater(run.start(), completion(equals(_png)));
      await tester.pump();
      final post = run.requests.single;
      expect(post.method, 'POST');
      expect(post.url.toString(), _submit);
      expect(post.headers['x-dashscope-async'], 'enable');
      expect(post.headers['content-type'], startsWith('application/json'));
      final body = jsonDecode(utf8.decode(post.bodyBytes));
      expect(body['model'], _config.imageModel);
      expect(body['input']['messages'], [
        {
          'role': 'user',
          'content': [
            {'image': 'data:image/jpeg;base64,${base64Encode(_jpeg)}'},
            {'text': _prompt},
          ],
        },
      ]);
      expect(body['parameters']['n'], 1);
      expect(body['parameters'].containsKey('response_format'), isFalse);
      expect(post.body, isNot(contains('b64_json')));
      expect(post.body, isNot(contains(_secret)));
      expect(run.stages, ['PENDING']);
      await tester.pump(const Duration(seconds: 2));
      expect(run.requests, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      expect(run.requests, hasLength(2));
      expect(run.stages, ['PENDING', 'RUNNING']);
      expect(run.progress, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(run.requests, hasLength(2));
      await tester.pump(const Duration(seconds: 1));
      expect(run.requests, hasLength(4));
      await done;
      expect(run.stages, ['PENDING', 'RUNNING', 'SUCCEEDED']);
      for (final call in run.requests.take(3)) {
        expect(call.headers['authorization'], 'Bearer $_secret');
        expect(call.followRedirects, isFalse);
      }
      for (final poll in run.requests.skip(1).take(2)) {
        expect(poll.method, 'GET');
        expect(poll.url.toString(), _poll);
        expect(poll.headers['x-dashscope-async'], isNull);
        expect(poll.bodyBytes, isEmpty);
      }
      final download = run.requests.last;
      expect(download.method, 'GET');
      expect(download.url.toString(), _signedImage);
      expect(download.headers['authorization'], isNull);
      expect(download.headers['x-goog-api-key'], isNull);
      expect(download.headers['x-dashscope-async'], isNull);
      expect(download.followRedirects, isFalse);
      expect(download.bodyBytes, isEmpty);
      expect(run.progress.last, (_png.length, _png.length));
    },
  );

  testWidgets(
    'HTTP 200 task failure keeps the poll request ID and nested error code without resubmitting',
    (tester) async {
      final run = _Scenario([
        _reply('PENDING'),
        _reply('FAILED', code: 'InternalError.Algo'),
      ]);
      final done = expectLater(
        run.start(),
        throwsA(
          _safeError
              .having((e) => e.requestId, 'request ID', _responseId)
              .having(
                (e) => e.message,
                'service code',
                contains('InternalError.Algo'),
              ),
        ),
      );
      await tester.pump();
      await tester.pump(_interval);
      await done;
      await tester.pump(const Duration(seconds: 15));
      expect(run.requests.map((r) => r.method), ['POST', 'GET']);
      expect(run.progress, isEmpty);
    },
  );

  testWidgets('rejects unsafe task IDs before any status query', (
    tester,
  ) async {
    for (final id in [
      '',
      '../other',
      '$_taskId?key=test',
      'https://example.org/job',
    ]) {
      final run = _Scenario([_reply('PENDING', id: id)]);
      final done = expectLater(run.start(), throwsA(_safeError));
      await tester.pump();
      await tester.pump(_interval);
      await done;
      expect(run.requests.single.url.toString(), _submit);
    }
  });

  testWidgets(
    'refuses off-origin, insecure or credential-bearing result links before downloading',
    (tester) async {
      for (final url in [
        'http://$_bucket/one.png',
        'https://$_bucket.example.org/one.png',
        'https://other.oss-cn-shenzhen.aliyuncs.com/one.png',
        'https://$_bucket:8443/one.png',
        'https://user@$_bucket/one.png',
        'https://dashscope-a717.oss-accelerate.aliyuncs.com.bad.tld/a',
        'https://dashscope-a717.oss-accelerate.aliyuncs.com/a#other',
        'https://dashscope-a717.oss-accelerate.aliyuncs.com:8080/a',
        'https://foo@dashscope-66f3.oss-cn-shanghai.aliyuncs.com/a',
        'https://dashscope-other.oss-cn-shanghai.aliyuncs.com/a',
        'https://dashscope-66f3.oss-cn-abc.other.aliyuncs.com/a',
      ]) {
        final run = _Scenario([
          _reply('PENDING'),
          _reply('SUCCEEDED', image: url),
        ]);
        final done = expectLater(
          run.start(),
          throwsA(
            _safeError.having((e) => e.requestId, 'request ID', _responseId),
          ),
        );
        await tester.pump();
        await tester.pump(_interval);
        await done;
        expect(run.requests.map((r) => r.url.toString()), [_submit, _poll]);
        expect(run.api.completedImageTask, _taskId);
      }
    },
  );

  testWidgets(
    'does not follow OSS redirects or send the provider API key to OSS',
    (tester) async {
      final run = _Scenario([
        _reply('PENDING'),
        _reply('SUCCEEDED', image: _signedImage),
        http.Response(
          '',
          307,
          headers: {'location': 'https://example.org/other.png'},
        ),
      ]);
      final done = expectLater(run.start(), throwsA(_safeError));
      await tester.pump();
      await tester.pump(_interval);
      await done;
      expect(run.requests, hasLength(3));
      expect(run.requests.last.followRedirects, isFalse);
      expect(run.requests.last.headers['authorization'], isNull);
    },
  );

  testWidgets(
    'canceling while queued stops polling without another generation',
    (tester) async {
      final run = _Scenario([_reply('PENDING')]);
      final done = expectLater(run.start(), throwsA(_safeError));
      await tester.pump();
      expect(run.stages, ['PENDING']);
      run.api.cancel();
      await tester.pump(const Duration(seconds: 30));
      await done;
      expect(run.requests.single.url.toString(), _submit);
    },
  );

  testWidgets('canceling an in-flight poll ignores a late successful task', (
    tester,
  ) async {
    final poll = Completer<http.Response>();
    final run = _Scenario([_reply('PENDING'), poll.future]);
    final done = expectLater(run.start(), throwsA(_safeError));
    await tester.pump();
    await tester.pump(_interval);
    expect(run.requests, hasLength(2));
    run.api.cancel();
    await tester.pump();
    poll.complete(_reply('SUCCEEDED', image: _signedImage));
    await tester.pump(const Duration(seconds: 30));
    await done;
    expect(run.requests, hasLength(2));
    expect(run.stages, isNot(contains('SUCCEEDED')));
    expect(run.progress, isEmpty);
  });
}
