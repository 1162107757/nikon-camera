import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';

const _token = 'unit-test-private-token';
const _base = 'https://studio.example/custom/v1/';
const _prompt = '降低高光，调整雨夜照片';
final _jpeg = Uint8List.fromList([255, 216, 255, 225, 0, 2, 255, 217]);
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
    'AEhQGAhKmMIQAAAABJRU5ErkJggg==';

AiServiceConfig _config({
  String base = _base,
  String key = _token,
  String path = '/billing/balance',
  String field = 'data.balance',
  AiBillingMode billing = AiBillingMode.balance,
}) => AiServiceConfig(
  baseUrl: base,
  apiKey: key,
  colorModel: 'vision-model',
  imageModel: 'image-model',
  billingMode: billing,
  billingPath: path,
  billingField: field,
  currency: 'USD',
);

http.Response _json(Object obj) =>
    http.Response.bytes(utf8.encode(jsonEncode(obj)), 200);
http.Response _chat(String content) => _json({
  'choices': [
    {
      'message': {'content': content},
    },
  ],
});

final _safeError = throwsA(
  isA<AiServiceException>().having(
    (e) => e.toString(),
    'safe message',
    isNot(contains(_token)),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('image progress counts real response bytes with or without a declared total', () async {
    final bytes = _json({
      'data': [
        {'b64_json': _png},
      ],
    }).bodyBytes;
    for (final total in [bytes.length, null]) {
      final events = <(int, int?)>[];
      final client = MockClient.streaming(
        (r, body) async => http.StreamedResponse(
          Stream.fromIterable([bytes.sublist(0, 5), <int>[], bytes.sublist(5)]),
          200,
          contentLength: total,
        ),
      );
      final image = await AiRetouchApi(_config(), client: client).generate(
        jpeg: _jpeg,
        prompt: _prompt,
        onReceive: (received, length) => events.add((received, length)),
      );
      expect(image, base64Decode(_png));
      expect(events, [(5, total), (bytes.length, total)]);
    }
  });

  test('legacy settings keep their custom protocol and key after a preset is saved', () async {
    const store = AiServiceStore(owner: 'upgraded');
    const p = AiProvider.openai;
    final key = 'huevia.ai.v1.${sha256.convert(utf8.encode(store.owner))}';
    final old = jsonEncode({
      'baseUrl': p.baseUrl,
      'apiKey': 'previous-secret',
      'colorModel': 'custom-vision',
      'imageModel': 'custom-edit',
      'billingMode': 'balance',
      'billingPath': '/balance',
      'billingField': 'data.balance',
      'currency': 'USD',
    });
    FlutterSecureStorage.setMockInitialValues({key: old});
    final original = await store.load();
    expect(original.provider, AiProvider.custom);
    expect(original.canQuery, isTrue);
    expect(await const FlutterSecureStorage().read(key: key), old);
    final preset = AiServiceConfig(
      provider: p,
      baseUrl: p.baseUrl,
      apiKey: 'preset-only',
      colorModel: p.colorModels.keys.first,
      imageModel: p.imageModels.keys.first,
    );
    await store.save(preset);
    expect((await store.load()).apiKey, 'preset-only');
    final custom = (await store.loadProfiles()).saved[AiProvider.custom]!;
    expect(custom.apiKey, 'previous-secret');
    expect(custom.colorModel, 'custom-vision');
    expect(custom.currency, 'USD');
    await store.save(custom);
    await store.save(preset.withoutKey(), activate: false);
    expect((await store.load()).apiKey, 'previous-secret');
    expect((await store.loadProfiles()).saved[p]!.hasKey, isFalse);
    expect(
      (await const AiServiceStore(owner: 'other').loadProfiles()).saved,
      isEmpty,
    );
    await store.clear();
    expect((await store.loadProfiles()).saved, isEmpty);
  });

  test('secure profile is per account and removing just the key leaves service settings', () async {
    const one = AiServiceStore(owner: 'one');
    const two = AiServiceStore(owner: 'two');
    expect((await one.load()).hasKey, isFalse);
    await one.save(_config());
    final config = await one.load();
    expect(config.host, 'studio.example');
    expect(config.apiKey, _token);
    expect(config.toString(), isNot(contains(_token)));
    expect(config.canQuery && config.canGenerate && config.canColor, isTrue);
    expect((await two.load()).hasKey, isFalse);
    await expectLater(
      one.save(_config(base: 'http://invalid.example')),
      _safeError,
    );
    expect((await one.load()).apiKey, _token);
    await one.save(_config(key: ''));
    final removed = await one.load();
    expect(
      removed.canGenerate || removed.canQuery || removed.canColor,
      isFalse,
    );
    expect(removed.currency, 'USD');
    expect(removed.billingPath, '/billing/balance');
    await one.clear();
    expect((await one.load()).baseUrl, isEmpty);
  });

  test(
    'invalid endpoints and credential injection are rejected before connecting',
    () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return _json({});
      });
      for (final config in [
        _config(base: 'http://studio.example'),
        _config(base: 'https://$_token@studio.example'),
        _config(base: 'https://studio.example/?key=$_token'),
        _config(base: 'https://studio.example:99999'),
        _config(base: 'https://studio.example/#token'),
        _config(key: '$_token\r\nHeader: bad'),
        _config(key: ''),
        _config(path: 'https://other.example/billing'),
        _config(path: 'https://studio.example:8443/billing'),
        _config(path: '//other.example'),
        _config(path: '/%2E%2E/balance'),
        _config(path: '/../balance'),
        _config(path: '/billing?key=$_token'),
        _config(path: ''),
        _config(field: 'data..balance'),
        _config(billing: AiBillingMode.none),
      ]) {
        await expectLater(
          AiRetouchApi(config, client: client).queryBalance(),
          _safeError,
        );
      }
      expect(calls, 0);
    },
  );

  test(
    'connection check only sends a models GET and discloses missing models',
    () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return _json({
          'data': [
            {'id': 'vision-model'},
          ],
        });
      });
      final note = await AiRetouchApi(
        _config(),
        client: client,
      ).testConnection();
      expect(captured.method, 'GET');
      expect(captured.url.toString(), '${_base}models');
      expect(captured.bodyBytes, isEmpty);
      expect(captured.headers['authorization'], 'Bearer $_token');
      expect(captured.followRedirects, isFalse);
      expect(note.needsConfirmation, isTrue);
      expect(note.message, contains('已找到调色模型'));
      expect(note.message, contains('未找到出图模型'));
      expect(note.message, isNot(contains(_token)));
    },
  );

  test('balance path relative to base and same-origin absolute URL support numeric strings and zero', () async {
    final seen = <String>[];
    final client = MockClient((request) async {
      seen.add(request.url.toString());
      return _json({
        'data': {
          'balance': '42.36',
          'usage': [0],
        },
      });
    });
    expect(await AiRetouchApi(_config(), client: client).queryBalance(), 42.36);
    final usage = _config(
      path: 'https://studio.example/usage',
      field: 'data.usage.0',
      billing: AiBillingMode.usage,
    );
    expect(await AiRetouchApi(usage, client: client).queryBalance(), 0);
    expect(seen, ['${_base}billing/balance', 'https://studio.example/usage']);
  });

  test(
    'missing, ambiguous, nonfinite, and failed balances never become zero',
    () async {
      for (final value in [
        null,
        'NaN',
        'Infinity',
        '',
        '1.2 USD',
        true,
        [],
        {},
      ]) {
        final client = MockClient(
          (r) async => _json({
            'data': {'balance': value},
          }),
        );
        await expectLater(
          AiRetouchApi(_config(), client: client).queryBalance(),
          _safeError,
        );
      }
      final failed = MockClient(
        (r) async => _json({
          'success': false,
          'data': {'balance': 0},
        }),
      );
      await expectLater(
        AiRetouchApi(_config(), client: failed).queryBalance(),
        _safeError,
      );
    },
  );

  test('JSON multimodal request contains the selected text and only the supplied JPEG', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return _chat(
        '```json\n{"highlights":-30,"shadows":12,"temperature":5,"vibrance":0}\n```',
      );
    });
    final api = AiRetouchApi(_config(), client: client);
    final result = await api.adjust(jpeg: _jpeg, prompt: _prompt);
    expect(result, {
      'HIGHLIGHTS': -30,
      'SHADOWS': 12,
      'TEMPERATURE': 5,
      'VIBRANCE': 0,
    });
    expect(captured.method, 'POST');
    expect(captured.url.toString(), '${_base}chat/completions');
    expect(captured.followRedirects, isFalse);
    expect(captured.headers['authorization'], 'Bearer $_token');
    expect(captured.body, isNot(contains(_token)));
    final obj = jsonDecode(utf8.decode(captured.bodyBytes));
    expect(obj['model'], 'vision-model');
    expect(obj['messages'][1]['content'], [
      {'type': 'text', 'text': _prompt},
      {
        'type': 'image_url',
        'image_url': {'url': 'data:image/jpeg;base64,${base64Encode(_jpeg)}'},
      },
    ]);
  });

  test(
    'invalid, extra or noninteger deltas are rejected before editing',
    () async {
      for (final text in [
        'bad $_token',
        '{"highlights":0}',
        '{"highlights":0,"shadows":0,"temperature":0,"vibrance":101}',
        '{"highlights":0,"shadows":0,"temperature":0,"vibrance":1.1}',
        '{"highlights":0,"shadows":0,"temperature":0,"vibrance":0,"export":1}',
        '{"highlights":0,"shadows":0,"temperature":0,"HIGHLIGHTS":0}',
      ]) {
        final api = AiRetouchApi(
          _config(),
          client: MockClient((r) async => _chat(text)),
        );
        await expectLater(api.adjust(jpeg: _jpeg, prompt: _prompt), _safeError);
      }
    },
  );

  test(
    'edits submits a named JPEG multipart field, one result and a UTF-8 prompt',
    () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return _json({
          // Ensure the large reply decoding path runs in a worker isolate.
          'padding': ' ' * (513 * 1024),
          'data': [
            {'b64_json': _png},
          ],
        });
      });
      final api = AiRetouchApi(_config(), client: client);
      expect(
        await api.generate(jpeg: _jpeg, prompt: _prompt),
        base64Decode(_png),
      );
      expect(captured.url.toString(), '${_base}images/edits');
      expect(captured.followRedirects, isFalse);
      expect(
        captured.headers['content-type'],
        startsWith('multipart/form-data;'),
      );
      expect(captured.headers['authorization'], 'Bearer $_token');
      final payload = utf8.decode(captured.bodyBytes, allowMalformed: true);
      expect(payload, contains('name="image"; filename="photo.jpg"'));
      expect(payload, contains('image/jpeg'));
      expect(payload, contains(_prompt));
      expect(payload, contains('image-model'));
      expect(payload, isNot(contains(_token)));
      expect(payload, isNot(contains('NEF')));
    },
  );

  test(
    'rejects image URLs, bad base64 and markup without a secondary fetch',
    () async {
      var calls = 0;
      for (final image in [
        {'url': 'https://media.example/$_token'},
        {'b64_json': 'invalid^$_token'},
        {'b64_json': base64Encode(utf8.encode('<script>$_token</script>'))},
      ]) {
        final client = MockClient((r) async {
          calls++;
          return _json({
            'data': [image],
          });
        });
        await expectLater(
          AiRetouchApi(
            _config(),
            client: client,
          ).generate(jpeg: _jpeg, prompt: _prompt),
          _safeError,
        );
      }
      expect(calls, 3);
    },
  );

  test(
    'no redirects or retries and no credential reflection from remote errors',
    () async {
      for (final code in [301, 307, 400, 401, 403, 429, 500]) {
        var calls = 0;
        final client = MockClient((request) async {
          calls++;
          return http.Response(
            _token,
            code,
            headers: {'location': 'https://other.example/$_token'},
          );
        });
        await expectLater(
          AiRetouchApi(
            _config(),
            client: client,
          ).generate(jpeg: _jpeg, prompt: _prompt),
          _safeError,
        );
        expect(calls, 1);
      }
    },
  );

  test(
    'rejects oversized streaming replies even without Content-Length',
    () async {
      final client = MockClient.streaming(
        (r, b) async => http.StreamedResponse(
          Stream.fromIterable([
            Uint8List(256 * 1024),
            [1],
          ]),
          200,
        ),
      );
      await expectLater(
        AiRetouchApi(_config(), client: client).queryBalance(),
        throwsA(
          isA<AiServiceException>().having(
            (e) => e.message,
            'message',
            contains('过大'),
          ),
        ),
      );
    },
  );

  test(
    'cancel and timeout stop waiting without retrying a paid request',
    () async {
      int calls = 0;
      final wait = Completer<http.Response>();
      final client = MockClient((_) async {
        calls++;
        return wait.future;
      });
      final api = AiRetouchApi(_config(), client: client);
      final result = api.adjust(jpeg: _jpeg, prompt: _prompt);
      await Future<void>.delayed(Duration.zero);
      api.cancel();
      await expectLater(result, _safeError);
      await expectLater(api.queryBalance(), _safeError);
      final deadline = AiRetouchApi(
        _config(),
        client: client,
        timeout: const Duration(milliseconds: 25),
      );
      await expectLater(
        deadline.generate(jpeg: _jpeg, prompt: _prompt),
        throwsA(
          isA<AiServiceException>().having(
            (e) => e.message,
            'message',
            contains('计费'),
          ),
        ),
      );
      expect(calls, 2);
      wait.complete(_json({'ignored': true}));
    },
  );
}
