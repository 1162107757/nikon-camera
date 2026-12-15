import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';

const _key = 'test-provider-key';
const _prompt = '保留蓝天，降低高光';
final _jpeg = Uint8List.fromList([255, 216, 255, 225, 0, 2, 255, 217]);
final _dataUri = 'data:image/jpeg;base64,${base64Encode(_jpeg)}';
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
    'AEhQGAhKmMIQAAAABJRU5ErkJggg==';
const _adjustments = {
  'HIGHLIGHTS': -30,
  'SHADOWS': 5,
  'TEMPERATURE': 0,
  'VIBRANCE': 3,
};

AiServiceConfig _config(AiProvider provider, {String? baseUrl}) =>
    AiServiceConfig(
      provider: provider,
      apiKey: _key,
      baseUrl: baseUrl ?? provider.baseUrl,
      colorModel: provider.colorModels.keys.first,
      imageModel: provider.imageModels.keys.first,
    );

http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

void _verify(http.Request request, String method, String url) {
  expect(request.method, method);
  expect(request.url.origin + request.url.path, url);
  expect(request.headers['authorization'], 'Bearer $_key');
  expect(request.followRedirects, isFalse);
  expect(request.url.toString(), isNot(contains(_key)));
  expect(
    utf8.decode(request.bodyBytes, allowMalformed: true),
    isNot(contains(_key)),
  );
}

const _dashScopeUrl =
    'https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation';

Map<String, Object> _dashScopeReply(String image, {String finish = 'stop'}) => {
  'output': {
    'choices': [
      {
        'finish_reason': finish,
        'message': {
          'role': 'assistant',
          'content': [
            {'text': 'private result'},
            {'image': image},
          ],
        },
      },
    ],
  },
};

void main() {
  const bases = {
    AiProvider.aliyun: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    AiProvider.doubao: 'https://ark.cn-beijing.volces.com/api/v3',
    AiProvider.openai: 'https://api.openai.com/v1',
  };

  group('Ark model failures', () {
    const requestId = '20261214223012A12233445566778899ABCD';
    for (final (status, code, reason) in [
      (404, 'ModelNotOpen', '未开通'),
      (404, 'InvalidEndpointOrModel.NotFound', '无权访问'),
      (429, 'SetLimitExceeded', '用量上限'),
      (429, 'ModelAccountIpmRateLimitExceeded', '每分钟'),
      (429, 'QuotaExceeded', '免费试用额度'),
      (429, 'ServerOverloaded', '服务繁忙'),
    ]) {
      test('explains $code without retrying or echoing private data', () async {
        final sent = <http.Request>[];
        final service = AiRetouchApi(
          _config(AiProvider.doubao),
          client: MockClient((request) async {
            sent.add(request);
            return http.Response(
              jsonEncode({
                'error': {
                  'code': code,
                  'message':
                      '$_key exhausted its free trial quota. Request ID: $requestId',
                },
              }),
              status,
            );
          }),
        );
        await expectLater(
          status == 404
              ? service.adjust(jpeg: _jpeg, prompt: _prompt)
              : service.generate(jpeg: _jpeg, prompt: _prompt),
          throwsA(
            isA<AiServiceException>()
                .having(
                  (e) => e.message,
                  'reason',
                  allOf(
                    contains('HTTP $status'),
                    contains(reason),
                    isNot(contains(_key)),
                  ),
                )
                .having((e) => e.errorCode, 'code', code)
                .having((e) => e.requestId, 'request', requestId)
                .having((e) => e.httpStatus, 'status', status),
          ),
        );
        expect(sent, hasLength(1));
        expect(
          sent.single.url.path,
          status == 404
              ? '/api/v3/chat/completions'
              : '/api/v3/images/generations',
        );
      });
    }
    test('rejects echoed details, malformed bodies and untrusted request identifiers', () async {
      for (final body in [
        '<html>$_key</html>',
        _key * 3000,
        '{"error":{"code":"$_key","message":"Request ID: $_key","request_id":"$_key"}}',
        '{"error":{"code":"QuotaExceeded","message":"$_key"}}',
      ]) {
        final service = AiRetouchApi(
          _config(AiProvider.doubao),
          client: MockClient(
            (_) async =>
                http.Response(body, 429, headers: {'x-request-id': _key}),
          ),
        );
        await expectLater(
          service.generate(jpeg: _jpeg, prompt: _prompt),
          throwsA(
            isA<AiServiceException>()
                .having((e) => e.requestId, 'requestId', isNull)
                .having((e) => e.errorCode, 'code', isNot(_key))
                .having(
                  (e) => e.message,
                  'bounded fallback',
                  allOf(
                    contains('HTTP 429'),
                    isNot(contains(_key)),
                    isNot(contains('免费试用额度已用完')),
                  ),
                ),
          ),
        );
      }
    });
  });

  group('DashScope image editing', () {
    final config = _config(AiProvider.aliyun);
    late List<http.Request> sent;
    setUp(() => sent = []);

    AiRetouchApi service(http.Response response) => AiRetouchApi(
      config,
      client: MockClient((request) async {
        sent.add(request);
        return response;
      }),
    );

    test(
      'DashScope 500 safely identifies known errors and redacts arbitrary data',
      () async {
        for (final body in [
          '{"request_id":"$_key","code":"$_key","message":"$_key"}',
          '{"error":{"code":"InternalError.Timeout","message":"$_key"}}',
          '<html>$_key</html>',
        ]) {
          sent.clear();
          final api = service(http.Response(body, 500));
          final failure = isA<AiServiceException>()
              .having(
                (e) => e.message,
                'diagnosis',
                allOf(
                  contains('HTTP 500'),
                  isNot(contains(_key)),
                  contains(body.contains('Timeout') ? '模型处理超时' : '服务端处理请求时出错'),
                ),
              )
              .having((e) => e.serverError, 'server error', isTrue)
              .having((e) => e.requestId, 'no leaked request id', isNull);
          await expectLater(
            api.generate(jpeg: _jpeg, prompt: _prompt),
            throwsA(failure),
          );
          expect(sent, hasLength(1));
        }
      },
    );

    test(
      'uses only the stored Beijing endpoint and never retries after an error',
      () async {
        for (final example in [
          (404, '{"code":"ModelNotFound","message":"$_key"}', 'ModelNotFound'),
          (
            404,
            '{"error":{"code":"model_not_found","message":"$_key"}}',
            'model_not_found',
          ),
          (404, '{"code":"$_key","message":"$_key"}', '接口或资源'),
          (405, '$_key<html>', '请求方式'),
          (401, '{"error":"$_key"}', '北京地域'),
          (403, '{"code":"AllocationQuota.FreeTierOnly"}', '用完即停'),
          (403, '{"code":"Model.AccessDenied"}', '模型授权'),
          (400, '{"code":"InvalidParameter"}', '请求参数'),
          (404, _key * 3000, '接口或资源'),
        ]) {
          final (status, body, expected) = example;
          sent.clear();
          final api = service(http.Response(body, status));
          await expectLater(
            api.generate(jpeg: _jpeg, prompt: _prompt),
            throwsA(
              isA<AiServiceException>().having(
                (e) => e.message,
                'diagnostic',
                allOf(
                  contains('HTTP $status'),
                  contains(expected),
                  isNot(contains(_key)),
                ),
              ),
            ),
          );
          _verify(sent.single, 'POST', _dashScopeUrl);
        }
      },
    );

    test('rejects incomplete images, text-only results and arbitrary image URLs without fetching', () async {
      for (final reply in [
        _dashScopeReply('https://other.example/$_key'),
        _dashScopeReply('data:image/png;base64,YWJj'),
        _dashScopeReply(_png, finish: 'length'),
        _dashScopeReply(''),
        {
          'output': {'choices': []},
        },
        {'code': 'ModelNotFound', 'message': _key},
      ]) {
        sent.clear();
        await expectLater(
          service(_json(reply)).generate(jpeg: _jpeg, prompt: _prompt),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.message,
              'no leaked data',
              isNot(contains(_key)),
            ),
          ),
        );
        _verify(sent.single, 'POST', _dashScopeUrl);
      }
    });

    test(
      'rejects an oversized reference before contacting DashScope',
      () async {
        final large = Uint8List(10 * 1024 * 1024 + 1)..setAll(0, _jpeg);
        await expectLater(
          service(_json({})).generate(jpeg: large, prompt: _prompt),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.message,
              'size',
              contains('10 MB'),
            ),
          ),
        );
        expect(sent, isEmpty);
      },
    );
  });

  for (final entry in bases.entries) {
    final provider = entry.key;
    final base = entry.value;
    group(provider.name, () {
      late AiServiceConfig config;
      late List<http.Request> calls;

      setUp(() {
        config = _config(provider);
        calls = [];
      });

      AiRetouchApi api(Object reply) => AiRetouchApi(
        config,
        client: MockClient((request) async {
          calls.add(request);
          return _json(reply);
        }),
      );

      test('connection check reads the provider model list only', () async {
        final ids = [config.colorModel, config.imageModel];
        final service = api(
          provider == AiProvider.aliyun
              ? {
                  'output': {
                    'models': [
                      for (final id in ids) {'model': id},
                    ],
                  },
                }
              : {
                  'data': [
                    for (final id in ids) {'id': id},
                  ],
                },
        );
        final status = await service.testConnection();
        expect(status.needsConfirmation, isFalse);
        expect(status.message, contains('已找到调色和出图模型'));
        final request = calls.single;
        _verify(
          request,
          'GET',
          provider == AiProvider.aliyun
              ? 'https://dashscope.aliyuncs.com/api/v1/models'
              : '$base/models',
        );
        expect(request.bodyBytes, isEmpty);
      });

      test(
        'vision request uses only the provider’s thinking controls',
        () async {
          final service = api({
            'choices': [
              {
                'message': {'content': jsonEncode(_adjustments)},
              },
            ],
          });
          expect(
            await service.adjust(jpeg: _jpeg, prompt: _prompt),
            _adjustments,
          );
          final request = calls.single;
          _verify(request, 'POST', '$base/chat/completions');
          final body = jsonDecode(utf8.decode(request.bodyBytes));
          expect(body['model'], config.colorModel);
          expect(body['messages'].last['content'], [
            {'type': 'text', 'text': _prompt},
            {
              'type': 'image_url',
              'image_url': {'url': _dataUri},
            },
          ]);
          if (provider == AiProvider.aliyun) {
            expect(body['enable_thinking'], isFalse);
          } else {
            expect(body.containsKey('enable_thinking'), isFalse);
          }
          if (provider == AiProvider.doubao) {
            expect(body['thinking']['type'], 'disabled');
          } else {
            expect(body.containsKey('thinking'), isFalse);
          }
        },
      );

      test(
        'image editing submits the original JPEG in the expected format',
        () async {
          final service = api(
            provider == AiProvider.aliyun
                ? _dashScopeReply('data:image/png;base64,$_png')
                : {
                    'data': [
                      {'b64_json': _png},
                    ],
                  },
          );
          expect(
            await service.generate(jpeg: _jpeg, prompt: _prompt),
            base64Decode(_png),
          );
          final request = calls.single;
          if (provider == AiProvider.openai) {
            _verify(request, 'POST', '$base/images/edits');
            expect(
              request.headers['content-type'],
              startsWith('multipart/form-data;'),
            );
            final body = utf8.decode(request.bodyBytes, allowMalformed: true);
            expect(body, contains('name="image"; filename="photo.jpg"'));
            expect(body, contains(config.imageModel));
            expect(body, contains(_prompt));
            return;
          }
          if (provider == AiProvider.aliyun) {
            _verify(request, 'POST', _dashScopeUrl);
            expect(
              request.headers['content-type'],
              startsWith('application/json'),
            );
            expect(request.headers['x-dashscope-async'], isNull);
            expect(jsonDecode(utf8.decode(request.bodyBytes)), {
              'model': 'qwen-image-2.1-turbo',
              'input': {
                'messages': [
                  {
                    'role': 'user',
                    'content': [
                      {'image': _dataUri},
                      {'text': _prompt},
                    ],
                  },
                ],
              },
              'parameters': {'n': 1, 'response_format': 'b64_json'},
            });
            return;
          }
          _verify(request, 'POST', '$base/images/generations');
          expect(
            request.headers['content-type'],
            startsWith('application/json'),
          );
          final body = jsonDecode(utf8.decode(request.bodyBytes));
          expect(body['model'], config.imageModel);
          expect(body['prompt'], _prompt);
          expect(body['image'], _dataUri);
          expect(body['response_format'], 'b64_json');
        },
      );

      test(
        'mismatched preset hosts fail before sending credentials or photos',
        () async {
          config = _config(provider, baseUrl: 'https://elsewhere.example/v1');
          final service = api({});
          final rejected = throwsA(isA<AiServiceException>());
          await expectLater(service.testConnection(), rejected);
          await expectLater(
            service.adjust(jpeg: _jpeg, prompt: _prompt),
            rejected,
          );
          await expectLater(
            service.generate(jpeg: _jpeg, prompt: _prompt),
            rejected,
          );
          expect(calls, isEmpty);
        },
      );
    });
  }
}
