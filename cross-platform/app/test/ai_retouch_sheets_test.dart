import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_image_diagnostics.dart';
import 'package:huevia/ai_retouch_api.dart';
import 'package:huevia/ai_retouch_sheets.dart';
import 'package:huevia/domain.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _owner = 'sheet-user';

class _Session extends AppState {
  _Session() : super(HueviaCore()) {
    session = {
      'user': {'id': _owner},
    };
  }
  void switchTo(String id, {bool pending = false}) {
    session = {
      'user': {'id': id},
      'logoutPending': pending,
    };
    notifyListeners();
  }
}

const _store = AiServiceStore(owner: _owner);
const _service = AiServiceConfig(
  baseUrl: 'https://ai.example/v1',
  apiKey: 'secret-do-not-display',
  colorModel: 'vision-model',
  imageModel: 'image-model',
  billingMode: AiBillingMode.balance,
  billingPath: '/billing/balance',
  billingField: 'data.amount',
);

Future<void> _mount(
  WidgetTester tester,
  http.Client client, {
  AppState? state,
  double scale = 1,
  Size size = const Size(320, 568),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  AiRetouchApi create(AiServiceConfig config) =>
      AiRetouchApi(config, client: client);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Column(
            children: [
              TextButton(
                onPressed: () => showAiServiceSettings(
                  context,
                  owner: _owner,
                  state: state,
                  createApi: create,
                ),
                child: const Text('settings'),
              ),
              TextButton(
                onPressed: () => showAiUsage(
                  context,
                  owner: _owner,
                  state: state,
                  createApi: create,
                ),
                child: const Text('billing'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> _tap(WidgetTester t, String name) async {
  await t.pumpAndSettle();
  final finder = find.text(name).last;
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await t.tap(finder);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Finder _field(String name) => find.byKey(ValueKey('ai-field-$name'));

Future<void> _select(WidgetTester t, String label, String option) async {
  final field = _field(label);
  await t.ensureVisible(field);
  await t.pumpAndSettle();
  await t.tap(field);
  await t.pumpAndSettle();
  await _tap(t, option);
}

http.Response _colorReply([String content = '{"values":{"SHADOWS":5}}']) =>
    http.Response(
      jsonEncode({
        'choices': [
          {
            'message': {'content': content},
          },
        ],
      }),
      200,
    );

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR4nGMQWm3yHx9mGBkKAKq5fAFPbl0bAAAAAElFTkSuQmCC';

http.Response _imageReply([String image = _png]) => http.Response(
  jsonEncode({
    'data': [
      {'b64_json': image},
    ],
  }),
  200,
);

// Bundled assets and the native image decoder finish outside the fake clock.
Future<void> _waitFor(WidgetTester t, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
  expect(ready(), isTrue);
  expect(t.takeException(), isNull);
}

Future<void> _probe(WidgetTester t, String label) async {
  await _tap(t, '测试$label');
  await _waitFor(t, () => find.text('$label测试中…').evaluate().isEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    final prior = SharedPreferencesAsyncPlatform.instance;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    addTearDown(() => SharedPreferencesAsyncPlatform.instance = prior);
  });

  testWidgets(
    'color test stays visible after keyboard dismissal and clears only on a relevant edit',
    (tester) async {
      await _store.save(_service);
      final reply = Completer<http.Response>();
      final calls = <http.Request>[];
      await _mount(
        tester,
        MockClient((request) {
          calls.add(request);
          return reply.future;
        }),
        scale: 1.35,
      );
      await _tap(tester, 'settings');
      expect(find.textContaining('可能产生费用'), findsOneWidget);
      expect(calls, isEmpty);
      tester.view.viewInsets = const FakeViewPadding(bottom: 245);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await _tap(tester, '测试调色');
      await _waitFor(tester, () => calls.isNotEmpty);
      expect(find.text('调色测试中…').hitTestable(), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '测试出图'))
            .onPressed,
        isNull,
      );
      reply.complete(_colorReply());
      await tester.pumpAndSettle();
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('调色测试成功').hitTestable(), findsOneWidget);
      expect(find.textContaining('可用于修图的调色参数'), findsOneWidget);
      await tester.enterText(_field('出图模型'), 'another-model');
      await tester.pumpAndSettle();
      expect(find.text('调色测试成功'), findsOneWidget);
      await tester.enterText(_field('调色模型'), 'new-model');
      await tester.pumpAndSettle();
      expect(find.text('调色测试成功'), findsNothing);
      expect(calls, hasLength(1));
    },
  );

  testWidgets(
    'separate test buttons send one edit each with the bundled chart and show independent results',
    (tester) async {
      await _store.save(_service);
      final requests = <http.Request>[];
      await _mount(
        tester,
        MockClient((r) async {
          requests.add(r);
          return switch (requests.length) {
            1 => http.Response('secret-server-error', 401),
            2 => _imageReply(),
            3 => _colorReply(),
            4 => _imageReply(
              base64Encode([255, 216, 255, ...List.filled(17, 0)]),
            ),
            _ => _colorReply('{"unknown":"invalid"}'),
          };
        }),
      );
      await _tap(tester, 'settings');
      await tester.enterText(_field('返回字段'), '');
      await tester.enterText(_field('调色模型'), 'draft-vision');
      await tester.enterText(_field('出图模型'), 'draft-image');
      await _probe(tester, '调色');
      expect(find.text('调色测试失败').hitTestable(), findsOneWidget);
      expect(find.textContaining('密钥无效').hitTestable(), findsOneWidget);
      expect(find.textContaining('secret-server-error'), findsNothing);
      expect(requests.single.method, 'POST');
      expect(requests.single.url.path, '/v1/chat/completions');
      final body = jsonDecode(utf8.decode(requests.single.bodyBytes));
      expect(body['model'], 'draft-vision');
      final chart = await tester.runAsync(
        () => rootBundle.load('assets/ai-test-chart.jpg'),
      );
      final jpeg = Uint8List.sublistView(chart!);
      expect(
        body['messages'].last['content'].last['image_url']['url'],
        'data:image/jpeg;base64,${base64Encode(jpeg)}',
      );

      await _probe(tester, '出图');
      expect(requests, hasLength(2));
      expect(requests.last.method, 'POST');
      expect(requests.last.url.path, '/v1/images/edits');
      final form = latin1.decode(requests.last.bodyBytes);
      expect(form, contains('draft-image'));
      expect(form, contains(latin1.decode(jpeg)));
      expect(find.text('出图测试成功').hitTestable(), findsOneWidget);
      expect(find.textContaining('8 × 8'), findsOneWidget);
      expect(find.text('调色测试失败'), findsOneWidget);
      final latest = aiModelTests(_owner).last;
      expect(latest['type'], 'image');
      expect(latest['model'], 'custom');
      expect(latest['result'], 'success');
      await _probe(tester, '调色');
      expect(find.text('调色测试成功'), findsOneWidget);
      expect(find.text('出图测试成功'), findsOneWidget);
      expect(find.text('调色测试失败'), findsNothing);
      await _probe(tester, '出图');
      expect(find.text('出图测试失败').hitTestable(), findsOneWidget);
      expect(find.textContaining('无法解码'), findsOneWidget);
      expect(find.text('出图测试成功'), findsNothing);
      expect(find.text('调色测试成功'), findsOneWidget);
      await _probe(tester, '调色');
      expect(find.text('调色测试失败'), findsOneWidget);
      expect(find.textContaining('有效的调色参数'), findsOneWidget);
      expect(find.text('出图测试失败'), findsOneWidget);
      expect(requests, hasLength(5));
      expect((await _store.load()).imageModel, _service.imageModel);
      await tester.enterText(_field('API Key'), 'other-key');
      await tester.pumpAndSettle();
      expect(find.textContaining('测试失败'), findsNothing);
      await _tap(tester, '余额与用量');
      expect(find.text('调色测试'), findsNWidgets(3));
      expect(find.text('出图测试'), findsNWidgets(2));
      expect(requests, hasLength(5));
    },
  );

  testWidgets(
    'Ark model tests record separate safe color 404 and image 429 diagnostics',
    (tester) async {
      const provider = AiProvider.doubao;
      final config = AiServiceConfig(
        provider: provider,
        baseUrl: provider.baseUrl,
        apiKey: 'private-local-key',
        colorModel: 'doubao-seed-2-1-pro-260628',
        imageModel: 'doubao-seedream-5-0-flash-260915',
      );
      await _store.save(config);
      const id = '20261214223012A12233445566778899ABCD';
      var calls = 0;
      await _mount(
        tester,
        MockClient((request) async {
          calls++;
          final color = request.url.path.endsWith('/chat/completions');
          expect(
            jsonDecode(utf8.decode(request.bodyBytes))['model'],
            color ? config.colorModel : config.imageModel,
          );
          return http.Response(
            jsonEncode({
              'error': {
                'code': color
                    ? 'InvalidEndpointOrModel.NotFound'
                    : 'ModelAccountIpmRateLimitExceeded',
                'message': 'private-error-content',
              },
              'request_id': id,
            }),
            color ? 404 : 429,
            headers: {'x-request-id': id},
          );
        }),
      );
      await _tap(tester, 'settings');
      await _probe(tester, '调色');
      await _probe(tester, '出图');
      expect(calls, 2);
      expect(
        find.textContaining('HTTP 404 · InvalidEndpointOrModel.NotFound'),
        findsOneWidget,
      );
      expect(
        find.textContaining('HTTP 429 · ModelAccountIpmRateLimitExceeded'),
        findsOneWidget,
      );
      expect(find.textContaining('每分钟的出图上限'), findsOneWidget);
      expect(find.textContaining('请求 ID  $id'), findsNWidgets(2));
      expect(find.textContaining('private-error-content'), findsNothing);
      final history = aiModelTests(_owner);
      final rows = history.sublist(history.length - 2);
      expect(rows.map((r) => r['type']), ['color', 'image']);
      expect(rows.map((r) => r['model']), [
        config.colorModel,
        config.imageModel,
      ]);
      expect(rows.map((r) => r['httpStatus']), [404, 429]);
      expect(rows.map((r) => r['errorCode']), [
        'InvalidEndpointOrModel.NotFound',
        'ModelAccountIpmRateLimitExceeded',
      ]);
      for (final row in rows) {
        expect(row['provider'], 'doubao');
        expect(row['result'], 'failed');
        expect(row['requestId'], id);
        expect(jsonEncode(row), isNot(contains('private')));
      }
    },
  );

  testWidgets(
    'saved Qwen Image Turbo tests use native DashScope, preserve the key and explain 404s',
    (tester) async {
      const config = AiServiceConfig(
        provider: AiProvider.aliyun,
        baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        apiKey: 'local-test-only',
        colorModel: 'qwen3-vl-plus',
        imageModel: 'qwen-image-2.1-turbo',
      );
      await _store.save(config);
      final requests = <http.Request>[];
      await _mount(
        tester,
        MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) {
            return http.Response(
              '{"code":"ModelNotFound","message":"local-test-only"}',
              404,
            );
          }
          if (request.url.host != 'dashscope.aliyuncs.com') {
            return http.Response.bytes(base64Decode(_png), 200);
          }
          return http.Response(
            jsonEncode({
              'output': {
                'task_id': 'c34883a3-755f-4466-8735-050309529fbe',
                'task_status': 'SUCCEEDED',
                'choices': [
                  {
                    'finish_reason': 'stop',
                    'message': {
                      'role': 'assistant',
                      'content': [
                        {
                          'image': 'https://dashscope-result-sz.oss-cn-shenzhen.aliyuncs.com/test.png?Expires=123',
                        },
                      ],
                    },
                  },
                ],
              },
            }),
            200,
          );
        }),
      );
      await _tap(tester, 'settings');
      expect(find.text('Qwen Image 2.1 Turbo'), findsOneWidget);
      expect(find.text('Qwen3 VL Plus'), findsOneWidget);
      await _probe(tester, '出图');
      expect(find.text('出图测试失败').hitTestable(), findsOneWidget);
      expect(find.textContaining('HTTP 404 · ModelNotFound'), findsOneWidget);
      expect(find.textContaining(config.apiKey), findsNothing);
      expect(requests, hasLength(1));
      await _probe(tester, '出图');
      expect(find.text('出图测试成功').hitTestable(), findsOneWidget);
      expect(find.textContaining('8 × 8'), findsOneWidget);
      expect(find.textContaining('ModelNotFound'), findsNothing);
      expect(requests, hasLength(3));
      expect(requests.last.method, 'GET');
      expect(requests.last.headers['authorization'], isNull);
      for (final r in requests.take(2)) {
        expect(r.method, 'POST');
        expect(
          r.url.toString(),
          'https://dashscope.aliyuncs.com/api/v1/services/aigc/image-generation/generation',
        );
        expect(r.headers['authorization'], 'Bearer ${config.apiKey}');
        final body = jsonDecode(utf8.decode(r.bodyBytes));
        expect(body['model'], config.imageModel);
        expect(
          body['input']['messages'].single['content'].first['image'],
          startsWith('data:image/jpeg;base64,/9j/'),
        );
        expect(body['parameters']['n'], 1);
      }
      expect((await _store.load()).apiKey, config.apiKey);
    },
  );

  testWidgets('stopping an image test does not retry or report late success', (
    tester,
  ) async {
    await _store.save(_service);
    final reply = Completer<http.Response>();
    var calls = 0;
    await _mount(
      tester,
      MockClient((request) {
        calls++;
        return reply.future;
      }),
    );
    await _tap(tester, 'settings');
    await tester.enterText(_field('调色模型'), '');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '测试调色'))
          .onPressed,
      isNull,
    );
    await _tap(tester, '测试出图');
    await _waitFor(tester, () => calls == 1);
    expect(find.text('出图测试中…'), findsOneWidget);
    expect(find.text('等待模型出图').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('已用 00:06'), findsOneWidget);
    expect(find.text('约 25%'), findsOneWidget);
    await _tap(tester, '停止等待');
    expect(find.text('出图测试已停止等待'), findsOneWidget);
    expect(find.textContaining('已用 '), findsNothing);
    reply.complete(_imageReply());
    await tester.pumpAndSettle();
    expect(find.text('出图测试成功'), findsNothing);
    expect(aiModelTests(_owner).last['result'], 'stopped');
    expect(calls, 1);
  });

  testWidgets(
    'provider changes never reuse a custom key, billing settings or typed secret',
    (tester) async {
      await _store.save(_service);
      final calls = <http.Request>[];
      await _mount(
        tester,
        MockClient((r) async {
          calls.add(r);
          return _colorReply();
        }),
      );
      await _tap(tester, 'settings');
      await tester.enterText(_field('API Key'), 'unsaved-secret');
      await _select(tester, '服务商', 'OpenAI · ChatGPT 图像');
      expect(_field('服务地址'), findsNothing);
      expect(_field('账单接口'), findsNothing);
      expect(
        tester.widget<TextField>(_field('API Key')).controller!.text,
        isEmpty,
      );
      await _probe(tester, '调色');
      expect(calls, isEmpty);
      expect(find.text('请先填写 API Key。'), findsOneWidget);
      await tester.enterText(_field('API Key'), 'separate-key');
      await _select(tester, '调色模型', 'GPT-5.5');
      await _select(tester, '出图模型', '手动填写 ID');
      await tester.enterText(_field('出图模型 ID'), 'new-image-id');
      await _probe(tester, '调色');
      expect(calls.single.url.host, 'api.openai.com');
      expect(calls.single.headers['authorization'], 'Bearer separate-key');
      expect((await _store.load()).apiKey, _service.apiKey);
      await _tap(tester, '保存设置');
      final current = await _store.load();
      expect(current.provider, AiProvider.openai);
      expect(current.colorModel, 'gpt-5.5');
      expect(current.imageModel, 'new-image-id');
      expect(current.canQuery, isFalse);
      await _tap(tester, 'settings');
      expect(find.text('new-image-id'), findsOneWidget);
      await _select(tester, '服务商', '自定义');
      expect(find.text(_service.baseUrl), findsOneWidget);
      expect(find.text(_service.billingField), findsOneWidget);
      await _tap(tester, '保存设置');
      expect((await _store.load()).apiKey, _service.apiKey);
      expect((await _store.load()).canQuery, isTrue);
      await _tap(tester, 'settings');
      await _select(tester, '服务商', 'OpenAI · ChatGPT 图像');
      await _tap(tester, '移除本机密钥');
      await _tap(tester, '确认移除');
      expect(
        (await _store.loadProfiles()).saved[AiProvider.openai]!.hasKey,
        isFalse,
      );
      expect((await _store.load()).apiKey, _service.apiKey);
      expect(calls, hasLength(1));
    },
  );

  testWidgets(
    'ChatGPT image settings test and save each preset without sending a photo',
    (tester) async {
      final requests = <http.Request>[];
      await _mount(
        tester,
        MockClient((request) async {
          requests.add(request);
          return _imageReply();
        }),
      );
      await _tap(tester, 'settings');
      await _select(tester, '服务商', 'OpenAI · ChatGPT 图像');
      expect(find.textContaining('ChatGPT 订阅分开计费'), findsOneWidget);
      expect(find.textContaining('Sunburst 更注重细节'), findsOneWidget);
      await tester.enterText(_field('API Key'), 'test-openai-key');
      await _select(tester, '调色模型', '不启用');
      for (final entry in AiProvider.openai.imageModels.entries) {
        if (entry.key != AiProvider.openai.imageModels.keys.first) {
          await _select(tester, '出图模型', entry.value);
        }
        await _probe(tester, '出图');
        expect(find.text('出图测试成功'), findsOneWidget);
        expect(
          requests.last.url.toString(),
          'https://api.openai.com/v1/images/edits',
        );
        final body = latin1.decode(requests.last.bodyBytes);
        expect(body, contains(entry.key));
        expect(body, contains('name="output_format"\r\n\r\njpeg'));
        expect(body, contains('name="output_compression"\r\n\r\n95'));
        expect(body, isNot(contains('name="response_format"')));
        expect(aiModelTests(_owner).last['model'], entry.key);
        await _tap(tester, '保存设置');
        expect((await _store.load()).imageModel, entry.key);
        await _tap(tester, 'settings');
        expect(find.text(entry.value), findsOneWidget);
      }
      await _select(tester, '出图模型', '手动填写 ID');
      await tester.enterText(_field('出图模型 ID'), 'chatgpt-image-latest');
      await _probe(tester, '出图');
      expect(find.textContaining('已停用 chatgpt-image-latest'), findsOneWidget);
      expect(requests, hasLength(2));
    },
  );

  testWidgets(
    'fresh presets and manual IDs fit narrow large text without sending a request',
    (tester) async {
      var calls = 0;
      await _mount(
        tester,
        MockClient((r) async {
          ++calls;
          return http.Response('{}', 200);
        }),
        scale: 1.6,
      );
      await _tap(tester, 'settings');
      expect(find.text('火山方舟 · 豆包'), findsOneWidget);
      for (final p in [
        AiProvider.aliyun,
        AiProvider.openai,
        AiProvider.gemini,
      ]) {
        await _select(tester, '服务商', p.label);
        expect(find.text(p.colorModels.values.first), findsOneWidget);
        expect(find.text(p.imageModels.values.first), findsOneWidget);
      }
      await _select(tester, '调色模型', '不启用');
      await tester.enterText(_field('API Key'), 'gemini-key');
      await _tap(tester, '保存设置');
      final config = await _store.load();
      expect(config.provider, AiProvider.gemini);
      expect(config.canColor, isFalse);
      expect(config.canGenerate, isTrue);
      expect(calls, 0);
    },
  );

  testWidgets(
    'logout pending retires the usage, settings and key removal routes only',
    (tester) async {
      await _store.save(_service);
      final session = _Session();
      await _mount(
        tester,
        MockClient((r) async => http.Response('{}', 200)),
        state: session,
      );
      await _tap(tester, 'billing');
      await _tap(tester, '服务设置');
      await _tap(tester, '移除本机密钥');
      expect(find.text('确认移除'), findsOneWidget);
      session.switchTo(_owner, pending: true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('确认移除'), findsNothing);
      expect(find.text('AI 服务设置'), findsNothing);
      expect(find.text('余额与用量'), findsNothing);
      expect((await _store.load()).apiKey, _service.apiKey);
      await _tap(tester, 'settings');
      expect(find.text('AI 服务设置'), findsNothing);
      expect(find.text('billing').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'late balance response cannot restore a dismissed account sheet after a switch',
    (tester) async {
      await _store.save(_service);
      final session = _Session();
      final reply = Completer<http.Response>();
      await _mount(tester, MockClient((r) => reply.future), state: session);
      await _tap(tester, 'billing');
      await _tap(tester, '刷新余额');
      expect(find.text('查询中…'), findsOneWidget);
      session.switchTo('new owner');
      await tester.pumpAndSettle();
      reply.complete(http.Response('{"data":{"amount":39}}', 200));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(await aiUsageSummary(owner: _owner), '余额');
      expect(find.text('余额与用量'), findsNothing);
      expect(find.text('billing').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'billing opens from service settings and returns to the same draft',
    (tester) async {
      await _store.save(_service);
      final requests = <http.Request>[];
      await _mount(
        tester,
        MockClient((r) async {
          requests.add(r);
          return http.Response('{"data":{"amount":15}}', 200);
        }),
      );
      await _tap(tester, 'settings');
      await tester.enterText(_field('调色模型'), 'draft-model');
      await _tap(tester, '余额与用量');
      expect(requests, isEmpty);
      await _tap(tester, '刷新余额');
      expect(find.text('¥15.00'), findsOneWidget);
      expect(requests.single.url.path, '/v1/billing/balance');
      await _tap(tester, '返回设置');
      expect(find.text('AI 服务设置'), findsOneWidget);
      expect(
        tester.widget<TextField>(_field('调色模型')).controller!.text,
        'draft-model',
      );
      expect((await _store.load()).colorModel, _service.colorModel);
    },
  );

  testWidgets(
    'changing address drops the hidden credential before any model query',
    (tester) async {
      await _store.save(_service);
      final requests = <http.Request>[];
      await _mount(
        tester,
        MockClient((request) async {
          requests.add(request);
          return _colorReply();
        }),
      );
      await _tap(tester, 'settings');
      final secret = tester.widget<TextField>(_field('API Key'));
      expect(secret.controller!.text, isEmpty);
      expect(secret.obscureText, isTrue);
      await _probe(tester, '调色');
      expect(requests.single.method, 'POST');
      expect(requests.single.url.path, '/v1/chat/completions');
      expect(find.text('调色测试成功'), findsOneWidget);
      expect(
        requests.single.headers['authorization'],
        'Bearer ${_service.apiKey}',
      );
      await tester.enterText(_field('API Key'), 'new-draft');
      await tester.enterText(_field('服务地址'), 'https://next.example/v1');
      expect(secret.controller!.text, isEmpty);
      final before = aiModelTests(_owner);
      await _probe(tester, '调色');
      expect(requests, hasLength(1));
      expect(aiModelTests(_owner), before);
      expect(find.textContaining('重新填写 API Key'), findsOneWidget);
      await tester.enterText(_field('API Key'), 'new-secret');
      await _tap(tester, '保存设置');
      final saved = await _store.load();
      expect(saved.apiKey, 'new-secret');
      expect(saved.host, 'next.example');
      expect(requests, hasLength(1));
      expect(find.text('AI 服务设置'), findsNothing);
      await _tap(tester, 'settings');
      await _tap(tester, '移除本机密钥');
      await _tap(tester, '确认移除');
      expect((await _store.load()).hasKey, isFalse);
      expect((await _store.load()).imageModel, _service.imageModel);
      expect(await aiUsageSummary(owner: _owner), '接入');
    },
  );

  testWidgets(
    'balance refresh keeps the last result on malformed reply and isolates owners',
    (tester) async {
      await _store.save(_service);
      await const AiServiceStore(owner: 'another-user').save(_service);
      await recordAiCall(owner: _owner, generated: true, success: true);
      await recordAiCall(
        owner: 'another-user',
        generated: false,
        success: false,
      );
      int requests = 0;
      await _mount(
        tester,
        MockClient((request) async {
          requests++;
          expect(
            request.url.toString(),
            'https://ai.example/v1/billing/balance',
          );
          return http.Response(
            requests == 1 ? '{"data":{"amount":12.5}}' : '{"data":{"other":0}}',
            200,
          );
        }),
      );
      await _tap(tester, 'billing');
      expect(requests, 0);
      expect(find.text('生成新图'), findsOneWidget);
      expect(find.text('参数调色'), findsNothing);
      await _tap(tester, '刷新余额');
      expect(await aiUsageSummary(owner: _owner), '¥12.50');
      expect(await aiUsageSummary(owner: 'another-user'), '余额');
      await _tap(tester, '刷新余额');
      expect(find.textContaining('上次结果'), findsOneWidget);
      expect(find.text('¥12.50'), findsOneWidget);
      expect(find.text('¥0.00'), findsNothing);
      expect(requests, 2);
      await _tap(tester, '服务设置');
      expect(find.text('AI 服务设置'), findsOneWidget);
      await tester.tap(find.byTooltip('收起').last);
      await tester.pumpAndSettle();
      expect(find.text('余额与用量'), findsOneWidget);
    },
  );

  testWidgets(
    'unsupported billing does not poll; narrow text scale and keyboard keep form reachable',
    (tester) async {
      await _store.save(
        const AiServiceConfig(
          baseUrl: 'https://service.example/v1',
          apiKey: 'my-key',
          colorModel: 'vision',
        ),
      );
      var attempts = 0;
      await _mount(
        tester,
        MockClient((r) async {
          ++attempts;
          return http.Response('{}', 200);
        }),
        scale: 2,
      );
      await _tap(tester, 'billing');
      expect(find.text('不支持查询'), findsOneWidget);
      expect(find.text('刷新余额'), findsNothing);
      await _tap(tester, '服务设置');
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.enterText(_field('调色模型'), 'custom-vision');
      await _tap(tester, '保存设置');
      expect(attempts, 0);
      expect((await _store.load()).colorModel, 'custom-vision');
    },
  );

  testWidgets(
    'usage without price is displayed verbatim, including a genuine zero',
    (tester) async {
      await _store.save(
        const AiServiceConfig(
          baseUrl: 'https://service.example/v1',
          apiKey: 'token',
          imageModel: 'image',
          billingMode: AiBillingMode.usage,
          billingPath: 'usage',
          billingField: 'requests',
        ),
      );
      await _mount(
        tester,
        MockClient((r) async => http.Response('{"requests":0}', 200)),
        size: const Size(568, 320),
      );
      await _tap(tester, 'billing');
      await _tap(tester, '刷新用量');
      expect(find.text('用量 0'), findsOneWidget);
      expect(await aiUsageSummary(owner: _owner), '用量 0');
    },
  );

  test('recent calls are bounded, serialized and contain only time and outcome flags', () async {
    await Future.wait([
      for (int i = 0; i < 23; ++i)
        recordAiCall(owner: _owner, generated: i.isOdd, success: i != 22),
    ]);
    final prefs = await SharedPreferencesAsync().getAll();
    expect(prefs.keys.single, isNot(contains(_owner)));
    final rows = prefs.values.single as List<String>;
    expect(rows, hasLength(20));
    expect(jsonDecode(rows.first), [isA<int>(), false, false]);
    for (final row in rows) {
      expect(jsonDecode(row), [isA<int>(), isA<bool>(), isA<bool>()]);
    }
  });
}
