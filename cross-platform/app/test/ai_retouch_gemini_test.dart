import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';

const _token = 'test-only-gemini-private';
const _vision = 'gemini-3.1-flash-lite';
const _image = 'gemini-3.1-flash-image';
const _prompt = '保留夜空细节';
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
    'AEhQGAhKmMIQAAAABJRU5ErkJggg==';
final _jpeg = Uint8List.fromList([255, 216, 255, 225, 0, 2, 255, 217]);

AiServiceConfig _config({String colorModel = _vision}) => AiServiceConfig(
  provider: AiProvider.gemini,
  baseUrl: AiProvider.gemini.baseUrl,
  apiKey: _token,
  colorModel: colorModel,
  imageModel: _image,
);

http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

Map<String, dynamic> _reply(List<Object> parts, {String finish = 'STOP'}) => {
  'candidates': [
    {
      'finishReason': finish,
      'content': {'parts': parts},
    },
  ],
};

void _verifyRequest(http.Request request, String path) {
  expect(request.url.origin, 'https://generativelanguage.googleapis.com');
  expect(request.url.path, '/v1beta/models$path');
  expect(request.followRedirects, isFalse);
  expect(request.headers['x-goog-api-key'], _token);
  expect(request.headers['authorization'], isNull);
  expect(request.url.toString(), isNot(contains(_token)));
  expect(request.body, isNot(contains(_token)));
}

Map<String, dynamic> _body(http.Request request, String model) {
  _verifyRequest(request, '/$model:generateContent');
  expect(request.method, 'POST');
  final body =
      jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
  expect(body['contents'].single['parts'], [
    {
      'inlineData': {'mimeType': 'image/jpeg', 'data': base64Encode(_jpeg)},
    },
    {'text': _prompt},
  ]);
  return body;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'model lookup handles the Gemini models/ prefix without a photo',
    () async {
      late http.Request captured;
      final api = AiRetouchApi(
        _config(),
        client: MockClient((request) async {
          captured = request;
          return _json({
            'models': [
              {'name': 'models/$_vision'},
              {'name': 'models/$_image'},
            ],
          });
        }),
      );
      final note = await api.testConnection();
      _verifyRequest(captured, '');
      expect(captured.method, 'GET');
      expect(captured.bodyBytes, isEmpty);
      expect(note.needsConfirmation, isFalse);
      expect(note.message, contains('已找到调色和出图模型'));
    },
  );

  test(
    'adjust requests structured JSON and ignores intermediate parts',
    () async {
      late http.Request captured;
      final api = AiRetouchApi(
        _config(),
        client: MockClient((request) async {
          captured = request;
          return _json(
            _reply([
              {'thought': true, 'text': 'ignore this'},
              {'text': '{"HIGHLIGHTS":-15,"SHADOWS":7,'},
              {'text': '"VIBRANCE":3,"TEMPERATURE":0}'},
            ]),
          );
        }),
      );
      final result = await api.adjust(jpeg: _jpeg, prompt: _prompt);
      final body = _body(captured, _vision);
      expect(body['generationConfig']['responseMimeType'], 'application/json');
      expect(
        body['systemInstruction']['parts'].single['text'],
        contains('SHADOWS'),
      );
      expect(result, {
        'HIGHLIGHTS': -15,
        'SHADOWS': 7,
        'VIBRANCE': 3,
        'TEMPERATURE': 0,
      });
    },
  );

  const photo = {
    'inlineData': {'mimeType': 'image/png', 'data': _png},
  };
  test(
    'editing returns the finished inline image and omits the color prompt',
    () async {
      late http.Request captured;
      final api = AiRetouchApi(
        _config(),
        client: MockClient((request) async {
          captured = request;
          return _json(
            _reply([
              {
                'thought': true,
                'inlineData': {'mimeType': 'image/png', 'data': 'draft'},
              },
              {'text': 'edited'},
              photo,
            ]),
          );
        }),
      );
      expect(
        await api.generate(jpeg: _jpeg, prompt: _prompt),
        base64Decode(_png),
      );
      final body = _body(captured, _image);
      expect(body.containsKey('systemInstruction'), isFalse);
      expect(body['generationConfig']['responseModalities'], contains('IMAGE'));
    },
  );

  test(
    'blocked outputs, links and invalid images never trigger a second fetch',
    () async {
      final replies = [
        {
          'promptFeedback': {'blockReason': 'SAFETY', 'detail': _token},
        },
        _reply([photo], finish: 'IMAGE_SAFETY'),
        _reply([
          {'thought': true, ...photo},
        ]),
        _reply([
          {
            'fileData': {'fileUri': 'https://example.org/$_token'},
          },
        ]),
        _reply([
          {
            'inlineData': {
              'mimeType': 'image/png',
              'data': base64Encode(utf8.encode(_token)),
            },
          },
        ]),
      ];
      for (final reply in replies) {
        var calls = 0;
        final api = AiRetouchApi(
          _config(),
          client: MockClient((request) async {
            calls++;
            return _json(reply);
          }),
        );
        await expectLater(
          api.generate(jpeg: _jpeg, prompt: _prompt),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.message,
              'safe message',
              isNot(contains(_token)),
            ),
          ),
        );
        expect(calls, 1);
      }
    },
  );

  test('a model ID cannot change the Gemini endpoint', () async {
    var calls = 0;
    for (final id in ['../bad', 'model:countTokens', 'bad?key=other']) {
      final api = AiRetouchApi(
        _config(colorModel: id),
        client: MockClient((request) async {
          calls++;
          return _json({});
        }),
      );
      await expectLater(
        api.adjust(jpeg: _jpeg, prompt: _prompt),
        throwsA(isA<AiServiceException>()),
      );
    }
    expect(calls, 0);
  });
}
