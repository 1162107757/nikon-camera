import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/portrait_zone_ai.dart';
import 'package:huevia/portrait_zone_ai_pixels.dart';
import 'package:path/path.dart' as p;

Future<Uint8List> _fixture({double shift = 0, bool brighter = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(
    brighter ? const Color(0xff7890a4) : const Color(0xff808f9f),
    ui.BlendMode.src,
  );
  canvas.drawCircle(
    Offset(166 + shift, 166),
    21,
    ui.Paint()..color = const Color(0xff222222),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(336, 336);
  try {
    return Uint8List.sublistView(
      (await image.toByteData(format: ui.ImageByteFormat.png))!,
    );
  } finally {
    image.dispose();
    picture.dispose();
  }
}

const _selection = Rect.fromLTRB(.30, .46, .70, .54);
const _service = AiServiceConfig(
  provider: AiProvider.doubao,
  baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
  imageModel: 'image-model',
  apiKey: 'fixture-only-key',
);

class _Core extends HueviaCore {
  _Core() {
    root = Directory.systemTemp.createTempSync('zone-generation-').path;
  }
  final chart = File('assets/ai-test-chart.jpg').readAsBytesSync();
  final ops = <String>[];
  final inputs = <Uint8List>[];
  late final sha = sha256.convert(chart).toString();
  late final photo = Photo(
    p.join(root, 'private-source.jpg'),
    'secret.jpg',
    const {},
  );
  bool corrupted = false;

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    ops.add(op);
    expect(payload['owner'], 'owner');
    expect(payload['expectedSourceSha'], sha);
    expect(payload['path'], photo.path);
    expect(jobId, startsWith('ai-zone-'));
    final base = p.join(root, 'previews', 'ai-${payload['token']}');
    final file = File('$base.jpg');
    // Native mock stands in for the platform PNG/JPEG codecs. The original
    // and the sanitized test chart have distinct JFIF densities.
    final bytes = Uint8List.fromList(chart);
    if (op == 'media.aiPrepare') {
      inputs.add(File('$base.input').readAsBytesSync());
      bytes[15] = 72;
    } else {
      expect(op, 'media.aiRender');
      expect(payload['recipe'], {
        'values': [1],
      });
    }
    file.writeAsBytesSync(bytes);
    final edge = op == 'media.aiRender' ? 768 : 512;
    return {
      'path': file.path,
      'sourceSha': sha,
      'width': edge,
      'height': edge,
      'bytes': bytes.length,
      'sha256': corrupted && op == 'media.aiPrepare'
          ? 'f' * 64
          : sha256.convert(bytes).toString(),
    };
  }

  @override
  Future<void> cancel(String jobId) async {}
}

class _Session extends AppState {
  _Session(super.core) {
    session = {
      'user': {'id': 'owner'},
    };
  }
  void signOut() {
    session = {};
    notifyListeners();
  }
}

class _Harness {
  final core = _Core();
  late final state = _Session(core);
  final requests = <Json>[];
  final response = Completer<http.Response>();
  AiServiceConfig service = _service;
  http.Client? provider;
  bool finished = false;
  Json? patch;

  Future<void> open(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(() => Directory(core.root).deleteSync(recursive: true));
    final client =
        provider ??
        MockClient((request) async {
          expect(request.method, 'POST');
          requests.add(jsonDecode(utf8.decode(request.bodyBytes)) as Json);
          return response.future;
        });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () async {
                  patch = await requestPortraitZoneAi(
                    context: context,
                    state: state,
                    photo: core.photo,
                    owner: 'owner',
                    recipe: {
                      'values': [1],
                    },
                    sourceSha: core.sha,
                    label: '眼睛',
                    bounds: _selection,
                    otherFaces: const [],
                    isCurrent: () => true,
                    loadConfig: () async => service,
                    createApi: (config) => AiRetouchApi(config, client: client),
                  );
                  finished = true;
                },
                child: const Text('打开'),
              );
            },
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await _wait(t, () => find.byType(TextField).evaluate().isNotEmpty);
    await t.pump(const Duration(milliseconds: 400));
    expect(requests, isEmpty);
    expect(core.ops, ['media.aiRender']);
    await t.enterText(find.byType(TextField), '让眼神更清晰');
    await t.pump();
  }

  Future<void> submit(WidgetTester t) async {
    await t.tap(find.text('确认生成预览'));
    await _wait(t, () => requests.isNotEmpty);
    expect(requests, hasLength(1));
  }

  void succeed() {
    response.complete(
      http.Response(
        jsonEncode({
          'data': [
            {'b64_json': base64Encode(core.chart)},
          ],
        }),
        200,
      ),
    );
  }
}

Future<void> _wait(WidgetTester t, bool Function() condition) async {
  for (int i = 0; i < 80 && !condition(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await t.pump(const Duration(milliseconds: 60));
  }
  expect(condition(), isTrue, reason: '等待分区生成状态超时');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('square crop preserves location, covers bystanders and rejects unsafe selections', () async {
    final bytes = await _fixture();
    final crop = await PortraitZoneCrop.create(bytes, _selection, const [
      Rect.fromLTRB(.47, .26, .53, .36),
    ]);
    try {
      expect(crop.region.center, const Offset(.5, .5));
      expect(crop.region.width, closeTo(.496, .01));
      expect(crop.region.intersect(_selection), _selection);
      expect(crop.image.width, crop.image.height);
      final data = (await crop.image.toByteData())!;
      expect(data.getUint32((50 * crop.image.width + 256) * 4), 0x808080ff);
      expect(data.getUint32((256 * crop.image.width + 256) * 4), 0x222222ff);
    } finally {
      crop.dispose();
    }
    for (final r in [
      Rect.zero,
      const Rect.fromLTRB(0, 0, 1, 1),
      const Rect.fromLTRB(.5, .5, .51, .51),
      const Rect.fromLTRB(-.1, .2, .3, .4),
    ]) {
      await expectLater(
        PortraitZoneCrop.create(bytes, r, const []),
        throwsA(isA<AppFailure>()),
      );
    }
    await expectLater(
      PortraitZoneCrop.create(bytes, _selection, const [_selection]),
      throwsA(isA<AppFailure>()),
    );
  });

  test('bounded RGB888 delta preserves texture, rejects changed geometry and shifted feature', () async {
    final source = await _fixture();
    Future<Json> make(Uint8List result, {int width = 336}) => portraitZonePatch(
      region: _selection,
      referenceJpeg: source,
      resultJpeg: result,
      width: width,
      height: 336,
    );
    final patch = await make(await _fixture(brighter: true));
    expect(patch['left'], _selection.left);
    expect(patch['width'], 168);
    final bytes = base64Decode(patch['rgb']);
    expect(bytes, hasLength(168 * 168 * 3));
    expect(bytes.take(3), [120, 129, 133]);
    expect(bytes.skip((83 * 168 + 83) * 3).take(3), [128, 128, 128]);
    await expectLater(make(source, width: 432), throwsA(isA<AppFailure>()));
    await expectLater(
      make(await _fixture(shift: 30)),
      throwsA(isA<AppFailure>()),
    );
  });

  testWidgets(
    'one confirmed request with exact instruction and sanitized crop, progress and local result',
    (t) async {
      final h = _Harness();
      await h.open(t);
      await t.tap(find.text('查看完整指令'));
      await t.pump();
      final instruction = t.widget<Text>(find.textContaining('不添加物体')).data!;
      expect(instruction, contains('让眼神更清晰'));
      await t.tap(find.text('收起完整指令'));
      await t.pump();
      await h.submit(t);
      expect(find.text('停止等待'), findsOneWidget);
      final sent = h.requests.single;
      expect(sent['prompt'], instruction);
      expect(sent.toString(), isNot(contains('secret.jpg')));
      expect(
        sent['image'],
        isNot('data:image/jpeg;base64,${base64Encode(h.core.chart)}'),
      );
      final header = ByteData.sublistView(h.core.inputs.single);
      expect(header.getUint32(0), 0x89504e47);
      expect(header.getUint32(16), 512);
      expect(header.getUint32(20), 512);
      h.succeed();
      await _wait(t, () => h.finished);
      await t.pumpAndSettle();
      expect(
        h.patch!.keys,
        unorderedEquals([
          'left',
          'top',
          'right',
          'bottom',
          'width',
          'height',
          'rgb',
        ]),
      );
      expect(h.core.ops, [
        'media.aiRender',
        'media.aiPrepare',
        'media.aiPrepare',
      ]);
      expect(Directory(p.join(h.core.root, 'previews')).listSync(), isEmpty);
      expect(h.requests, hasLength(1));
    },
  );

  testWidgets(
    'reject tampering and key-shaped user input before calling the model',
    (t) async {
      final h = _Harness();
      await h.open(t);
      await t.enterText(find.byType(TextField), 'sk-abcdefghijklmn');
      await t.tap(find.text('确认生成预览'));
      await t.pump();
      expect(find.textContaining('请不要在修图要求'), findsOneWidget);
      expect(h.core.inputs, isEmpty);
      h.core.corrupted = true;
      await t.enterText(find.byType(TextField), '淡化阴影');
      await t.tap(find.text('确认生成预览'));
      await _wait(t, () => find.textContaining('校验失败').evaluate().isNotEmpty);
      expect(h.requests, isEmpty);
      await t.tap(find.byTooltip('关闭'));
      await t.pumpAndSettle();
      expect(h.patch, isNull);
    },
  );

  testWidgets(
    'changing a service or key after preview requires a fresh confirmation',
    (t) async {
      final h = _Harness();
      await h.open(t);
      h.service = const AiServiceConfig(
        baseUrl: 'https://new-provider.example/v1',
        apiKey: 'different-key',
        imageModel: 'different-model',
      );
      await t.tap(find.text('确认生成预览'));
      await _wait(
        t,
        () => find.textContaining('服务配置已变更').evaluate().isNotEmpty,
      );
      expect(h.requests, isEmpty);
      await t.tap(find.byTooltip('关闭'));
      await t.pumpAndSettle();
      expect(h.patch, isNull);
    },
  );

  testWidgets(
    'DashScope download failure only retries a GET of the confirmed task',
    (t) async {
      final h = _Harness();
      h.service = const AiServiceConfig(
        provider: AiProvider.aliyun,
        baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        imageModel: 'qwen-image-2.1-turbo',
        apiKey: 'fixture-key',
      );
      final calls = <String>[];
      const bucket = 'dashscope-result-bj.oss-cn-beijing.aliyuncs.com';
      int downloads = 0;
      h.provider = MockClient((request) async {
        calls.add(request.method);
        if (request.url.host == bucket) {
          expect(request.headers.containsKey('Authorization'), isFalse);
          if (++downloads == 1) return http.Response('temporary failure', 503);
          return http.Response.bytes(h.core.chart, 200);
        }
        if (request.method == 'GET') {
          expect(request.url.path, '/api/v1/tasks/same-id');
        }
        return http.Response(
          jsonEncode({
            'output': {
              'task_status': 'SUCCEEDED',
              'task_id': 'same-id',
              'choices': [
                {
                  'message': {
                    'content': [
                      {'image': 'https://$bucket/local-fixture.jpg'},
                    ],
                  },
                },
              ],
            },
          }),
          200,
        );
      });
      await h.open(t);
      expect(calls, isEmpty);
      await t.tap(find.text('确认生成预览'));
      await _wait(t, () => find.text('重新下载').evaluate().isNotEmpty);
      expect(calls, ['POST', 'GET']);
      expect(h.patch, isNull);
      await t.tap(find.text('重新下载'));
      await _wait(t, () => h.finished);
      await t.pumpAndSettle();
      expect(calls, ['POST', 'GET', 'GET', 'GET']);
      expect(h.patch, isNotNull);
    },
  );

  for (final action in ['停止等待', '退出账号', 'HTTP 500']) {
    testWidgets('$action does not retry or apply a late response', (t) async {
      final h = _Harness();
      await h.open(t);
      await h.submit(t);
      if (action == 'HTTP 500') {
        h.response.complete(http.Response('private upstream message', 500));
        await _wait(
          t,
          () => find.textContaining('未重复提交').evaluate().isNotEmpty,
        );
        expect(find.textContaining('private upstream'), findsNothing);
        await t.tap(find.byTooltip('关闭'));
      } else {
        if (action == '退出账号') {
          h.state.signOut();
        } else {
          await t.tap(find.text('停止等待'));
        }
        h.succeed();
      }
      await t.pumpAndSettle();
      expect(h.finished, isTrue);
      expect(h.patch, isNull);
      expect(h.requests, hasLength(1));
      expect(h.core.inputs, hasLength(1));
    });
  }
}
