import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:huevia/ai_retouch_api.dart';
import 'package:huevia/ai_image_diagnostics.dart';
import 'package:huevia/ai_retouch_templates.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/photo_list_navigation.dart';
import 'package:huevia/photo_swipe_surface.dart';
import 'package:huevia/portrait_ai_controls.dart';
import 'package:huevia/split_compare.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'editor_color_workspace_test.dart' show frames;
import 'editor_menu_prototype_test.dart'
    show PrototypeMenuCore, openMenu, untilMenu;
import 'editor_realtime_preview_test.dart' show RealtimeCore, RealtimeState;

const _settings = AiServiceConfig(
  baseUrl: 'https://studio.example/custom/v1',
  apiKey: 'fixture-key',
  colorModel: 'vision',
  imageModel: 'edit',
);

// The editor, secure setting lookup, template persistence, JPEG hand-off,
// transport and draft history are real. Only native codecs and HTTP are fakes.
class _AiMenuCore extends PrototypeMenuCore {
  final photoOps = <(String, Json)>[];
  Iterable<Json> get renders =>
      photoOps.where((op) => op.$1 == 'media.aiRender').map((op) => op.$2);
  final rendered = Uint8List.fromList([
    255,
    216,
    255,
    224,
    0,
    4,
    9,
    9,
    255,
    218,
    0,
    2,
    1,
    2,
    255,
    217,
  ]);
  final sourceSha = sha256.convert(RealtimeCore.png).toString();
  Uint8List? received;
  String? resultPath;

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (op == 'media.info') return {'width': 1, 'height': 1};
    String sourceDigest() => sha256
        .convert(File(payload['path'] as String).readAsBytesSync())
        .toString();
    if (op == 'source.inspect') {
      return {'sourceSha': sourceDigest(), 'path': payload['path']};
    }
    if (op == 'media.retouchChange' && payload['action'] == 'beforeZones') {
      return {
        'localData': payload['localData'] == 'manual-with-zone'
            ? 'manual'
            : payload['localData'],
      };
    }
    if (op == 'draft.load' || op == 'draft.save') {
      return {
        ...await super.call(op, payload, jobId),
        'sourceSha': sourceDigest(),
      };
    }
    if (!op.startsWith('media.ai')) return super.call(op, payload, jobId);
    photoOps.add((op, payload));
    final base = p.join(root, 'previews', 'ai-${payload['token']}');
    final file = File('$base.jpg');
    if (op == 'media.aiRender') {
      file.writeAsBytesSync(rendered);
    } else if (op == 'media.aiPrepare') {
      received = File('$base.input').readAsBytesSync();
      // The provider returns decodable PNG fixtures. Keep different outputs
      // distinct when the local index stores them by content hash.
      file.writeAsBytesSync(received!);
      resultPath = file.path;
    } else if (op != 'media.aiSave') {
      throw AppFailure(op);
    }
    return {
      'width': 1,
      'height': 1,
      'path': file.path,
      'sourceSha': sourceDigest(),
      'sha256': sha256.convert(file.readAsBytesSync()).toString(),
      'bytes': file.lengthSync(),
      if (op == 'media.aiSave') ...{'generated': true, 'id': 'f' * 64},
    };
  }
}

class _Provider {
  final requests = <http.Request>[];
  final replies = <Json>[];
  final images = <Uint8List>[];
  Future<void>? holdResponse;
  http.Client create() => MockClient((request) async {
    requests.add(request);
    if (holdResponse case final wait?) await wait;
    return http.Response.bytes(
      utf8.encode(
        jsonEncode(
          request.url.path.endsWith('/chat/completions')
              ? {
                  'choices': [
                    {
                      'message': {
                        'content': jsonEncode(
                          replies.isNotEmpty
                              ? replies.removeAt(0)
                              : {
                                  'HIGHLIGHTS': -27,
                                  'SHADOWS': 17,
                                  'TEMPERATURE': 9,
                                  'VIBRANCE': 6,
                                },
                        ),
                      },
                    },
                  ],
                }
              : {
                  'data': [
                    {
                      'b64_json': base64Encode(
                        images.isEmpty ? RealtimeCore.png : images.removeAt(0),
                      ),
                    },
                  ],
                },
        ),
      ),
      200,
    );
  });
}

Finder _key(String id) => find.byKey(ValueKey(id));

final _neon = aiTemplates[AiEditMode.image]!.singleWhere((t) => t.id == 'neon');
final _snow = aiTemplates[AiEditMode.image]!.singleWhere((t) => t.id == 'snow');
final _imageOutputs = [
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQ8KgAAAFUANnsm43hAAAAAElFTkSuQmCC',
  ),
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  ),
];

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await untilMenu(
    tester,
    () => finder.evaluate().isNotEmpty,
    reason: 'Missing $finder',
  );
  await tester.ensureVisible(finder);
  await tester.pump();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await frames(tester, count: 2);
  expect(tester.takeException(), isNull);
}

Future<void> _openAi(WidgetTester tester) async {
  await _tap(tester, find.text('调节'));
  await _tap(tester, _key('editor-adjustment-group-ai'));
  await untilMenu(tester, () => _key('ai-request').evaluate().isNotEmpty);
}

Future<void> _openPortraitAi(WidgetTester tester) async {
  final dynamic editor = tester.state(find.byType(EditorPage));
  await _tap(tester, find.text('人像'));
  await untilMenu(tester, () => editor.embeddedMenuCommit != null);
  await _tap(tester, find.text('AI 精修'));
  await untilMenu(
    tester,
    () => _key('portrait-ai-generate').hitTestable().evaluate().isNotEmpty,
  );
}

// openMenu installs the editor as the root. Give it an actual calling route
// so a single Back can be distinguished from returning to the source editor.
Future<dynamic> _openFromPhotoList(
  WidgetTester tester,
  _AiMenuCore core, {
  Photo? registered,
}) async {
  final menu = await openMenu(
    tester,
    suppliedCore: core,
    size: const Size(360, 792),
  );
  final root = menu.state.widget as EditorPage;
  final navigator = Navigator.of(menu.state.context as BuildContext);
  unawaited(
    navigator.pushReplacement<void, void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('入口照片列表'))),
    ),
  );
  await frames(tester);
  expect(find.text('入口照片列表'), findsOneWidget);
  if (registered != null) root.state.photos = [registered];
  return _enterPhoto(tester, root.state, registered ?? root.photo);
}

Future<dynamic> _enterPhoto(
  WidgetTester tester,
  AppState app,
  Photo photo, {
  String? expectedPath,
}) async {
  final navigator = Navigator.of(tester.element(find.text('入口照片列表')));
  unawaited(
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => EditorPage(state: app, photo: photo),
      ),
    ),
  );
  await frames(tester);
  return _waitForPhoto(tester, (p) => p.path == (expectedPath ?? photo.path));
}

Future<dynamic> _waitForPhoto(
  WidgetTester tester,
  bool Function(Photo) matchesPhoto,
) async {
  final editors = find.byType(EditorPage);
  await untilMenu(tester, () {
    if (editors.evaluate().length != 1) return false;
    final dynamic editor = tester.state(editors);
    return matchesPhoto((editor.widget as EditorPage).photo) &&
        editor.restored &&
        editor.preview != null &&
        !editor.rendering;
  });
  return tester.state(editors);
}

List<Photo> _readPhotoIndex(AppState app) {
  final index = File(p.join(app.core.root, 'photos-index.json'));
  final rows = jsonDecode(index.readAsStringSync()) as List;
  return rows.map((r) => app.restorePhoto(object(r))).toList();
}

Future<Photo> _replaceCurrentPhoto(WidgetTester tester) async {
  final page = tester.widget<EditorPage>(find.byType(EditorPage));
  final album = page.state.photos.map((p) => p.path).toList();
  await _tap(tester, find.text('替换当前照片'));
  final dynamic generated = await _waitForPhoto(
    tester,
    (p) => p.path != page.photo.path,
  );
  await frames(tester);
  final result = (generated.widget as EditorPage).photo;
  expect(File(result.path).existsSync(), isTrue);
  expect(_readPhotoIndex(page.state).map((p) => p.path), contains(result.path));
  expect(page.state.photos.map((p) => p.path), album);
  expect(album, isNot(contains(result.path)));
  return result;
}

Future<void> _checkOriginalComparison(
  WidgetTester tester,
  _AiMenuCore core,
  String sourcePath,
) async {
  final dynamic page = tester.state(find.byType(EditorPage));
  final working = page.widget.photo.path as String;
  final edits = (page.recipe as Recipe).clone().data;
  final count = page.undo.length;
  await _tap(tester, _key('editor-compare-toggle'));
  await untilMenu(tester, () => page.comparison != null && !page.rendering);
  await tester.pump();
  final split = tester.widget<SplitCompare>(find.byType(SplitCompare));
  expect(split.enabled, isTrue);
  expect(split.effect, page.preview);
  expect(split.original, page.comparison);
  expect(split.original, isNot(split.effect));
  expect(split.originalDetailController!.sourcePath, sourcePath);
  expect(split.detailController!.sourcePath, working);
  final ref = core.reviews.last;
  expect(ref.payload['path'], sourcePath);
  expect(ref.payload['expectedSourceSha'], core.sourceSha);
  expect(ref.payload['snapshot'], isTrue);
  expect(ref.recipe, Recipe().data);
  expect(
    core.requests
        .lastWhere((r) => r.operation == 'media.preview')
        .payload['path'],
    working,
  );
  await _tap(tester, _key('editor-compare-toggle'));
  await untilMenu(tester, () => page.comparison == null && !page.rendering);
  expect(page.recipe.data, edits);
  expect(page.undo.length, count);
  expect(core.source.readAsBytesSync(), RealtimeCore.png);
}

Future<void> _inspectImagePrompt(WidgetTester tester, String prompt) async {
  expect(find.text(prompt), findsNothing);
  await _tap(tester, find.text('查看指令'));
  await frames(tester);
  expect(find.text(prompt), findsOneWidget);
  await tester.binding.handlePopRoute();
  await frames(tester);
  expect(find.text(prompt), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final prior = SharedPreferencesAsyncPlatform.instance;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    addTearDown(() => SharedPreferencesAsyncPlatform.instance = prior);
    await const AiServiceStore().save(_settings);
  });

  for (final size in const [Size(800, 1280), Size(390, 812), Size(900, 480)]) {
    testWidgets(
      'AI replaces the full adjustment dock without scrolling at $size',
      (tester) async {
        await openMenu(tester, size: size, suppliedCore: _AiMenuCore());
        // Calling ensureVisible here would mask a clipped template or button.
        Future<void> tapVisible(Finder target) async {
          expect(target.hitTestable(), findsOneWidget);
          await tester.tap(target);
          await frames(tester, count: 2);
          expect(tester.takeException(), isNull);
        }

        await tapVisible(find.text('调节'));
        final photo = _key('editor-photo-viewport');
        final original = tester.getRect(photo);
        final exposure = _key('editor-parameter-1-enabled-true');
        expect(exposure, findsOneWidget);
        final ai = _key('editor-adjustment-group-ai');
        await tapVisible(ai);
        final request = _key('ai-request');
        await untilMenu(tester, () => request.evaluate().isNotEmpty);
        expect(find.byType(Slider), findsNothing);
        expect(find.text('曝光'), findsNothing);
        expect(tester.getRect(photo), original);
        final warm = _key('ai-template-warm');
        for (final control in [warm, _key('ai-edit-template'), request]) {
          expect(
            control.hitTestable(at: const Alignment(0, .9)),
            findsOneWidget,
          );
        }
        await tapVisible(warm);
        expect(
          find.text(aiTemplates[AiEditMode.color]![1].prompt),
          findsOneWidget,
        );
        if (size.width == 390) {
          final start = tester.getTopLeft(warm);
          await tester.drag(_key('ai-template-strip'), const Offset(-85, 0));
          await tester.pump();
          final moved = tester.getTopLeft(warm);
          expect(moved.dx, lessThan(start.dx));
          expect(moved.dy, start.dy);
        }
        await tapVisible(_key('editor-adjustment-group-local'));
        expect(find.text('管理范围'), findsOneWidget);
        await tapVisible(ai);
        expect(find.text('管理范围'), findsNothing);
        expect(request.hitTestable(), findsOneWidget);
        expect(tester.getRect(photo), original);
        await tapVisible(_key('editor-adjustment-group-light'));
        expect(request, findsNothing);
        expect(exposure, findsOneWidget);
        expect(tester.getRect(photo), original);
      },
    );
  }

  testWidgets(
    'opening AI without a Key leaves the photo and templates unobstructed',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final core = _AiMenuCore();
      final provider = _Provider();
      await http.runWithClient(() async {
        await openMenu(tester, suppliedCore: core);
        await _openAi(tester);
        expect(find.text('AI 服务设置'), findsNothing);
        expect(find.text('接入服务'), findsNothing);
        expect(find.text('预览调色').hitTestable(), findsOneWidget);
        await tester.tap(_key('ai-request'));
        await untilMenu(
          tester,
          () => find.text('AI 服务设置').evaluate().isNotEmpty,
        );
        await frames(tester, count: 14);
        expect(find.text('余额与用量').hitTestable(), findsOneWidget);
        expect(core.photoOps, isEmpty);
        expect(provider.requests, isEmpty);
        await tester.tap(find.byTooltip('收起'));
        await frames(tester, count: 14);
        expect(_key('ai-request').hitTestable(), findsOneWidget);
      }, provider.create);
    },
  );

  testWidgets(
    'AI color waits for confirmation, edits locally and commits one undo step',
    (tester) async {
      final provider = _Provider();
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final dynamic editor = menu.state;
        List<int> values() => List<int>.from(editor.recipe.values);
        final original = values();
        final originalPath = editor.preview as String;
        final historyCount = editor.undo.length as int;
        final pushes = menu.routes.pushes;
        await _openAi(tester);
        await _tap(tester, _key('ai-template-warm'));
        await _tap(tester, _key('ai-request'));
        expect(find.text('确认获取参数'), findsOneWidget);
        expect(find.textContaining('studio.example'), findsOneWidget);
        expect(core.photoOps, isEmpty);
        expect(provider.requests, isEmpty);
        await _tap(tester, find.text('返回修改'));
        expect(provider.requests, isEmpty);
        await _tap(tester, _key('ai-request'));
        await _tap(tester, find.text('确认获取参数'));
        await untilMenu(
          tester,
          () => find.text('应用并微调').evaluate().isNotEmpty,
          reason: '${editor.aiEdit.problem}',
        );
        expect(provider.requests, hasLength(1));
        final request = provider.requests.single;
        expect(request.url.path, '/custom/v1/chat/completions');
        final content = jsonDecode(
          utf8.decode(request.bodyBytes),
        )['messages'][1]['content'];
        expect(content[0]['text'], aiTemplates[AiEditMode.color]![1].prompt);
        expect(
          content[1]['image_url']['url'],
          'data:image/jpeg;base64,${base64Encode(core.rendered)}',
        );
        expect(core.photoOps.single.$2['maxEdge'], 1280);
        expect(core.photoOps.single.$2['expectedSourceSha'], core.sourceSha);
        expect(core.reviews.last.payload['snapshot'], true);
        final suggested = List<int>.of(original)
          ..[3] = -27
          ..[4] = 17
          ..[7] = 9
          ..[10] = 6;
        await untilMenu(
          tester,
          () =>
              tester.widget<SplitCompare>(find.byType(SplitCompare)).original !=
              null,
        );
        expect(
          core.reviews[core.reviews.length - 2].recipe['values'],
          suggested,
        );
        expect(core.reviews.last.recipe, Recipe().data);
        expect(core.reviews.last.payload['expectedSourceSha'], core.sourceSha);
        expect(values(), original);
        expect(editor.undo.length, historyCount);
        final comparison = tester.widget<SplitCompare>(
          find.byType(SplitCompare),
        );
        expect(comparison.original, core.returnedFrames.last.path);
        expect(comparison.original, isNot(originalPath));
        expect(comparison.effect, isNot(originalPath));
        await _tap(tester, find.text('色温'));
        final slider = _key('ai-adjust-7');
        await _tap(tester, slider);
        await untilMenu(
          tester,
          () => core.reviews.length >= 3 && editor.aiEdit.rendering == false,
        );
        final adjusted = List<int>.from(
          core.reviews.last.recipe['values'] as List,
        );
        expect(adjusted[7], isNot(9));
        expect(provider.requests, hasLength(1));
        await _tap(tester, find.text('应用并微调'));
        expect(editor.parameterIndex, 7);
        expect(editor.undo.length, historyCount + 1);
        expect(values(), adjusted);
        await _tap(tester, find.byTooltip('撤销'));
        expect(values(), original);
        expect(menu.routes.pushes, pushes);
        expect(provider.requests, hasLength(1));
      }, provider.create);
    },
  );

  testWidgets(
    'second analysis sends the manually adjusted version, then applies once',
    (tester) async {
      final provider = _Provider();
      provider.replies.addAll([
        {
          'values': {'EXPOSURE': 8, 'SHADOWS': 12, 'GRAIN': 5},
        },
        {
          'values': {'EXPOSURE': -2},
          'hsl': {
            'blue': [1, 2, -3],
          },
        },
      ]);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(
          tester,
          size: const Size(390, 812),
          suppliedCore: core,
        );
        final dynamic editor = menu.state;
        final original = (editor.recipe as Recipe).clone();
        await _openAi(tester);
        await _tap(tester, _key('ai-request'));
        await _tap(tester, find.text('确认获取参数'));
        await untilMenu(tester, () => find.text('应用并微调').evaluate().isNotEmpty);
        await _tap(tester, find.text('阴影'));
        await _tap(tester, _key('ai-adjust-4'));
        await untilMenu(
          tester,
          () => core.reviews.length >= 3 && editor.aiEdit.rendering == false,
        );
        final adjusted = List<int>.from(
          core.reviews.last.recipe['values'] as List,
        );
        expect(adjusted[4], isNot(12));
        await _tap(tester, find.text('二次分析'));
        expect(provider.requests, hasLength(1));
        await _tap(tester, find.text('返回调色'));
        expect(provider.requests, hasLength(1));
        await _tap(tester, find.text('二次分析'));
        expect(find.textContaining('可能再次计费'), findsOneWidget);
        await _tap(tester, find.text('确认二次分析'));
        await untilMenu(tester, () => find.text('应用并微调').evaluate().isNotEmpty);
        expect(find.text('已复核'), findsOneWidget);
        expect(provider.requests, hasLength(2));
        final body = jsonDecode(utf8.decode(provider.requests.last.bodyBytes));
        expect(body['messages'][0]['content'], contains('二次分析'));
        expect(body['messages'][0]['content'], contains('LUMA_DENOISE'));
        expect(core.photoOps.last.$2['recipe']['values'], adjusted);
        expect(core.photoOps.last.$2['maxEdge'], 1280);
        expect(editor.recipe.data, original.data);
        await _tap(tester, find.text('应用并微调'));
        expect(editor.recipe.values[1], 6);
        expect(editor.recipe.values[4], adjusted[4]);
        expect(editor.recipe.values[15], 5);
        expect(editor.recipe.data['hsl'].sublist(15, 18), [1, 2, -3]);
        await _tap(tester, find.byTooltip('撤销'));
        expect(editor.recipe.data, original.data);
      }, provider.create);
    },
  );

  testWidgets('invalid second response preserves editable first result', (
    tester,
  ) async {
    final provider = _Provider();
    provider.replies.addAll([
      {
        'values': {'CONTRAST': 9},
      },
      {
        'values': {'EXPOSURE': 99},
      },
    ]);
    await http.runWithClient(() async {
      final menu = await openMenu(tester, suppliedCore: _AiMenuCore());
      await _openAi(tester);
      await _tap(tester, _key('ai-request'));
      await _tap(tester, find.text('确认获取参数'));
      await untilMenu(tester, () => find.text('应用并微调').evaluate().isNotEmpty);
      await _tap(tester, find.text('二次分析'));
      await _tap(tester, find.text('确认二次分析'));
      await _tap(tester, find.text('返回第一轮调色'));
      await _tap(tester, find.text('应用并微调'));
      expect(menu.state.recipe.values[2], 9);
      expect(provider.requests, hasLength(2));
    }, provider.create);
  });

  testWidgets(
    'OpenAI portrait and recipe previews each send one JPEG edit and return to their dock',
    (tester) async {
      const models = ['gpt-image-2.6-flare', 'gpt-image-2.6-sunburst'];
      final provider = _Provider()..images.addAll(_imageOutputs);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        for (final (i, model) in models.indexed) {
          const openai = AiProvider.openai;
          expect(openai.imageModels, contains(model));
          await const AiServiceStore().save(
            AiServiceConfig(
              provider: openai,
              baseUrl: openai.baseUrl,
              apiKey: _settings.apiKey,
              imageModel: model,
            ),
          );
          final portrait = i == 0;
          final start = _key(portrait ? 'portrait-ai-generate' : 'ai-request');
          if (portrait) {
            await _openPortraitAi(tester);
          } else {
            await _openAi(tester);
            await _tap(tester, _key('ai-mode-image'));
            await _tap(tester, _key('ai-template-neon'));
          }
          final prompt = portrait
              ? tester
                    .widget<PortraitAiControls>(find.byType(PortraitAiControls))
                    .draft
                    .prompt
              : _neon.prompt;
          await _tap(tester, start);
          expect(provider.requests, hasLength(i));
          await _tap(tester, find.text('确认生成新图'));
          await untilMenu(
            tester,
            () => find.text('替换当前照片').evaluate().isNotEmpty,
          );
          final request = provider.requests.last;
          expect(request.method, 'POST');
          expect(
            request.url.toString(),
            'https://api.openai.com/v1/images/edits',
          );
          final type = ContentType.parse(request.headers['content-type']!);
          expect(type.mimeType, 'multipart/form-data');
          final parts = latin1
              .decode(request.bodyBytes)
              .split('--${type.parameters['boundary']!}');
          String field(String name) => parts
              .singleWhere((part) => part.contains('name="$name"'))
              .split('\r\n\r\n')
              .last
              .trimRight();
          expect(field('model'), model);
          expect(field('n'), '1');
          expect(field('output_format'), 'jpeg');
          expect(field('image'), latin1.decode(core.rendered));
          expect(utf8.decode(latin1.encode(field('prompt'))), prompt);
          expect(core.received, _imageOutputs[i]);
          expect(menu.state.aiEdit.effectPath, core.resultPath);
          await _tap(tester, find.text(portrait ? '返回精修' : '返回配方'));
          expect(start.hitTestable(), findsOneWidget);
          expect(menu.state.aiEdit.effectPath, isNull);
          expect(provider.requests, hasLength(i + 1));
        }
      }, provider.create);
    },
  );

  testWidgets(
    'portrait AI sends the full original without local detection, even after replacing',
    (tester) async {
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final provider = _Provider()
        ..images.addAll(_imageOutputs)
        ..holdResponse = gate.future;
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final portrait = core.portrait.snapshots['start']!['portrait'] as Json;
        portrait['faces'] = [];
        portrait['hasSkinMask'] = false;
        portrait['skinPixels'] = 0;
        final menu = await openMenu(tester, suppliedCore: core);
        final original = menu.state;
        final recipe = (original.recipe as Recipe).clone().data;
        const extra = '只修画面右边的人，保留雀斑。';
        for (final (i, output) in _imageOutputs.indexed) {
          await _openPortraitAi(tester);
          final start = _key('portrait-ai-generate');
          expect(find.text('手动框选人脸'), findsNothing);
          expect(find.text('重新识别人脸'), findsNothing);
          if (i == 1) {
            await _tap(tester, _key('portrait-ai-extra'));
            await frames(tester);
            await tester.enterText(find.byType(TextFormField), extra);
            await _tap(tester, find.text('完成'));
            await frames(tester);
          }
          final prompt = tester
              .widget<PortraitAiControls>(find.byType(PortraitAiControls))
              .draft
              .prompt;
          expect(prompt, allOf(contains('整张'), contains('人像')));
          if (i == 1) expect(prompt, contains(extra));
          await _tap(tester, start);
          expect(find.textContaining('整张原片'), findsOneWidget);
          expect(find.textContaining('可能计费'), findsOneWidget);
          await _inspectImagePrompt(tester, prompt);
          expect(provider.requests, hasLength(i));
          if (i == 0) expect(core.photoOps, isEmpty);
          await _tap(tester, find.text('确认生成新图'));
          if (i == 0) {
            await untilMenu(tester, () => provider.requests.isNotEmpty);
            await tester.pump();
            expect(find.text('等待模型出图'), findsOneWidget);
            expect(find.text('确认生成新图'), findsNothing);
            gate.complete();
          }
          await untilMenu(
            tester,
            () => find.text('替换当前照片').evaluate().isNotEmpty,
          );
          expect(provider.requests, hasLength(i + 1));
          final request = provider.requests.last;
          expect(request.url.path, '/custom/v1/images/edits');
          expect(
            utf8.decode(request.bodyBytes, allowMalformed: true),
            contains(prompt),
          );
          expect(
            latin1.decode(request.bodyBytes),
            contains(latin1.decode(core.rendered)),
          );
          expect(core.renders, isNotEmpty);
          for (final render in core.renders) {
            expect(render['path'], core.source.path);
            expect(render['expectedSourceSha'], core.sourceSha);
            expect(render['recipe'], recipe);
            expect(render['maxEdge'], AiEditMode.image.edge);
          }
          expect(
            core.photoOps.where((op) => op.$1 == 'media.aiPrepare'),
            hasLength(i + 1),
          );
          final result = await _replaceCurrentPhoto(tester);
          expect(File(result.path).readAsBytesSync(), output);
          await _checkOriginalComparison(tester, core, core.source.path);
        }
        await _tap(tester, find.byTooltip('撤销'));
        await frames(tester, count: 25);
        expect(tester.state(find.byType(EditorPage)), same(original));
        expect(original.recipe.data, recipe);
        expect(provider.requests, hasLength(2));
        expect(
          core.portrait.calls.where(
            (call) =>
                call.$1 == 'media.retouchAnalyze' ||
                call.$1 == 'media.retouchPatch' ||
                call.$1 == 'media.retouchChange' &&
                    call.$2['action'] != 'beforeBody',
          ),
          isEmpty,
        );
      }, provider.create);
    },
  );

  testWidgets(
    'replace opens an editable generated photo and undo restores original draft',
    (tester) async {
      final provider = _Provider();
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final dynamic original = menu.state;
        final app = (original.widget as EditorPage).state;
        original.change(() => original.recipe.setValue(3, 11));
        await untilMenu(
          tester,
          () => original.displayedRevision == original.revision,
        );
        await _openAi(tester);
        await _tap(tester, _key('ai-mode-image'));
        await _tap(tester, _key('ai-template-neon'));
        final prompt = find.text(_neon.prompt);
        expect(prompt, findsNothing);
        await _tap(tester, _key('ai-request'));
        expect(prompt, findsNothing);
        await _tap(tester, find.text('确认生成新图'));
        expect(prompt, findsNothing);
        await untilMenu(
          tester,
          () => find.text('替换当前照片').evaluate().isNotEmpty,
        );
        expect(prompt, findsNothing);
        expect(find.text('另存副本'), findsNothing);
        await _replaceCurrentPhoto(tester);
        final dynamic generated = tester.state(find.byType(EditorPage));
        expect(app.photos, isEmpty);
        expect(generated.widget.photo.path, isNot(core.source.path));
        expect(generated.recipe.values[3], 0);
        expect(generated.restored, true);
        await _checkOriginalComparison(tester, core, core.source.path);
        expect(core.source.readAsBytesSync(), RealtimeCore.png);
        expect(provider.requests, hasLength(1));
        await _tap(tester, find.byTooltip('撤销'));
        await frames(tester, count: 25);
        expect(tester.state(find.byType(EditorPage)), same(original));
        expect(original.recipe.values[3], 11);
        expect(app.photos, isEmpty);
      }, provider.create);
    },
  );

  testWidgets(
    'reset an AI replacement shows untouched pixels and undo reselects the same generated file',
    (tester) async {
      final provider = _Provider();
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final dynamic original = menu.state;
        final app = (original.widget as EditorPage).state;
        original.change(() => original.recipe.setValue(3, 11));
        await untilMenu(
          tester,
          () => original.displayedRevision == original.revision,
        );
        await _openAi(tester);
        await _tap(tester, _key('ai-mode-image'));
        await _tap(tester, _key('ai-template-neon'));
        await _tap(tester, _key('ai-request'));
        await _tap(tester, find.text('确认生成新图'));
        await untilMenu(
          tester,
          () => find.text('替换当前照片').evaluate().isNotEmpty,
        );
        final photo = await _replaceCurrentPhoto(tester);
        await _tap(tester, find.byTooltip('恢复原图'));
        await _waitForPhoto(tester, (p) => p.path == core.source.path);
        await untilMenu(
          tester,
          () => !original.managingTools && !original.rendering,
        );
        expect(original.recipe.values[3], 0);
        expect(app.activeAiResult(original.widget.photo, ''), isNull);
        expect(File(photo.path).existsSync(), isTrue);
        await _tap(tester, find.byTooltip('撤销'));
        await _waitForPhoto(tester, (p) => p.path == photo.path);
        expect(app.activeAiResult(original.widget.photo, '')?.path, photo.path);
        expect(original.recipe.values[3], 11);
        expect(provider.requests, hasLength(1));
        expect(core.source.readAsBytesSync(), RealtimeCore.png);
      }, provider.create);
    },
  );

  testWidgets(
    'image previews reuse the reference until a manual edit changes it',
    (tester) async {
      final provider = _Provider()..images.addAll(_imageOutputs);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final dynamic editor = menu.state;
        final before = (editor.recipe as Recipe).clone().data;
        await _openAi(tester);
        await _tap(tester, _key('ai-mode-image'));

        Future<void> preview(AiEditTemplate item, int previous) async {
          await _tap(tester, _key('ai-template-${item.id}'));
          await _tap(tester, _key('ai-request'));
          expect(provider.requests, hasLength(previous));
          await _tap(tester, find.text('确认生成新图'));
          await untilMenu(
            tester,
            () => find.text('替换当前照片').evaluate().isNotEmpty,
          );
          expect(provider.requests, hasLength(previous + 1));
          final body = provider.requests.last.bodyBytes;
          expect(
            utf8.decode(body, allowMalformed: true),
            contains(item.prompt),
          );
          expect(latin1.decode(body), contains(latin1.decode(core.rendered)));
          await _tap(tester, find.text('返回配方'));
          await untilMenu(
            tester,
            () => _key('ai-request').evaluate().isNotEmpty,
          );
          expect(provider.requests, hasLength(previous + 1));
          expect(tester.state(find.byType(EditorPage)), same(editor));
          expect(editor.widget.state.photos, isEmpty);
        }

        await preview(_neon, 0);
        expect(core.renders, hasLength(1));
        await preview(_snow, 1);
        expect(core.renders.single['recipe'], before);
        expect(core.received, _imageOutputs.last);
        final metrics = aiImageDiagnostics(editor.owner as String);
        expect(metrics[metrics.length - 2]['referenceReused'], isFalse);
        expect(metrics.last['referenceReused'], isTrue);
        expect(metrics.last['preparationMs'], isNonNegative);
        expect(metrics.last['responseMs'], isNonNegative);
        expect(metrics.last['verificationMs'], isNonNegative);

        await _tap(tester, _key('editor-adjustment-group-light'));
        editor.change(() => editor.recipe.setValue(3, 11));
        await untilMenu(
          tester,
          () => editor.displayedRevision == editor.revision,
        );
        // Give the edited JPEG distinct scan data to catch a stale upload
        // even if the editor has requested a fresh render.
        core.rendered[core.rendered.length - 3]++;
        await _tap(tester, _key('editor-adjustment-group-ai'));
        await preview(_neon, 2);
        expect(core.renders, hasLength(2));
        expect(
          aiImageDiagnostics(editor.owner as String).last['referenceReused'],
          isFalse,
        );
        expect(core.renders.first['recipe'], before);
        expect(core.renders.last['recipe'], editor.recipe.data);
        expect(core.renders.last['recipe']['values'][3], 11);
        expect(core.renders.last['path'], core.source.path);
        expect(core.renders.last['expectedSourceSha'], core.sourceSha);
      }, provider.create);
    },
  );

  testWidgets(
    'switching image recipes reuses the original edit and one undo restores it',
    (tester) async {
      final provider = _Provider()..images.addAll(_imageOutputs);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final dynamic original = menu.state;
        final app = (original.widget as EditorPage).state;
        original.change(() {
          original.recipe.setValue(3, 11);
          original.recipe.data['localData'] = 'manual-with-zone';
        });
        await untilMenu(
          tester,
          () => original.displayedRevision == original.revision,
        );
        final before = (original.recipe as Recipe).clone().data;
        final paths = <String>[];
        for (final (i, item) in [_neon, _snow].indexed) {
          await _openAi(tester);
          await _tap(tester, _key('ai-mode-image'));
          await _tap(tester, _key('ai-template-${item.id}'));
          await _tap(tester, _key('ai-request'));
          expect(provider.requests, hasLength(i));
          await _tap(tester, find.text('确认生成新图'));
          final path = (await _replaceCurrentPhoto(tester)).path;
          await _checkOriginalComparison(tester, core, core.source.path);
          expect(app.photos, isEmpty);
          expect(path, isNot(core.source.path));
          expect(File(path).readAsBytesSync(), _imageOutputs[i]);
          paths.add(path);
          expect(provider.requests, hasLength(i + 1));
          expect(core.renders, hasLength(1));
          expect(
            latin1.decode(provider.requests[i].bodyBytes),
            contains(latin1.decode(core.rendered)),
          );
          final body = utf8.decode(
            provider.requests[i].bodyBytes,
            allowMalformed: true,
          );
          expect(body, contains(item.prompt));
          if (i == 1) expect(body, isNot(contains(_neon.prompt)));
        }
        expect(paths.toSet(), hasLength(2));
        final rendered = core.renders.single;
        expect(rendered['path'], core.source.path);
        expect(rendered['expectedSourceSha'], core.sourceSha);
        expect(before['localData'], 'manual-with-zone');
        expect(rendered['recipe'], {...before, 'localData': 'manual'});
        await _tap(tester, find.byTooltip('撤销'));
        await frames(tester, count: 25);
        expect(tester.state(find.byType(EditorPage)), same(original));
        expect(original.recipe.data, before);
        expect(app.photos, isEmpty);
        expect(core.source.readAsBytesSync(), RealtimeCore.png);
        expect(provider.requests, hasLength(2));
        expect(core.renders, hasLength(1));
      }, provider.create);
    },
  );

  testWidgets(
    'reopening an original restores its AI image and uses the original for the next recipe',
    (tester) async {
      final provider = _Provider()..images.addAll(_imageOutputs);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final source = File(
          p.join(core.root, 'originals', '${core.sourceSha}.png'),
        );
        source.parent.createSync(recursive: true);
        source.writeAsBytesSync(RealtimeCore.png);
        final original = Photo(source.path, '原图.png', const {
          'width': 1,
          'height': 1,
        });
        final dynamic editor = await _openFromPhotoList(
          tester,
          core,
          registered: original,
        );
        final app = (editor.widget as EditorPage).state;

        Future<void> generate(String id) async {
          await _openAi(tester);
          await _tap(tester, _key('ai-mode-image'));
          await _tap(tester, _key('ai-template-$id'));
          await _tap(tester, _key('ai-request'));
          await _tap(tester, find.text('确认生成新图'));
          await untilMenu(
            tester,
            () => find.text('替换当前照片').evaluate().isNotEmpty,
          );
        }

        await generate('neon');
        final latest = await _replaceCurrentPhoto(tester);
        expect(core.renders.single['path'], source.path);
        expect(app.photos.single.path, source.path);
        expect(File(latest.path).readAsBytesSync(), _imageOutputs.first);
        await _tap(tester, find.byTooltip('返回相册'));
        await frames(tester, count: 25);
        expect(find.byType(EditorPage), findsNothing);
        expect(find.text('入口照片列表'), findsOneWidget);
        expect(app.photos.single.path, source.path);

        // Rebuild the library from disk so no retained editor or in-memory
        // association can supply the generated image on the second visit.
        final restored = RealtimeState(core);
        final indexed = _readPhotoIndex(restored);
        expect(indexed.map((p) => p.path), contains(latest.path));
        restored.photos = indexed;
        final reopened = restored.photos.single;
        expect(reopened.path, source.path);
        await _enterPhoto(
          tester,
          restored,
          reopened,
          expectedPath: latest.path,
        );
        await _checkOriginalComparison(tester, core, source.path);
        expect(provider.requests, hasLength(1));
        expect(core.renders, hasLength(1));
        await generate('snow');
        await untilMenu(
          tester,
          () =>
              tester.widget<SplitCompare>(find.byType(SplitCompare)).original !=
              null,
        );
        expect(core.reviews.last.payload['path'], source.path);
        expect(core.reviews.last.recipe, Recipe().data);
        expect(core.renders, hasLength(2));
        expect(core.renders.last['path'], source.path);
        expect(core.renders.last['expectedSourceSha'], core.sourceSha);
        expect(core.renders.last['recipe'], core.renders.first['recipe']);
        expect(provider.requests, hasLength(2));
        expect(restored.photos.single.path, source.path);
        expect(source.readAsBytesSync(), RealtimeCore.png);
      }, provider.create);
    },
  );

  testWidgets(
    'album route keeps its list across replacements, swipes and undo',
    (tester) async {
      final provider = _Provider()..images.addAll(_imageOutputs);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final app = (menu.state.widget as EditorPage).state;
        Photo register(String name) {
          final file = File(p.join(core.root, 'originals', name));
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(RealtimeCore.png);
          return Photo(file.path, name, const {'width': 1, 'height': 1});
        }

        final source = register('first.png'), next = register('second.png');
        app.photos = [source, next];
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('原列表')),
            ),
            GoRoute(
              path: '/photo/:id',
              builder: (_, route) => PhotoListEditor(
                state: app,
                photo: app.photos.singleWhere(
                  (p) => p.id == route.pathParameters['id'],
                ),
                location: route.extra! as PhotoListLocation,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await frames(tester);
        void expectOriginalsOnly() {
          expect(app.photos.map((p) => p.path), [source.path, next.path]);
          expect(File(source.path).readAsBytesSync(), RealtimeCore.png);
          expect(File(next.path).readAsBytesSync(), RealtimeCore.png);
        }

        Future<void> visibleEditor(Photo photo) async {
          await frames(tester, count: 25);
          await _waitForPhoto(tester, (p) => p.path == photo.path);
          expectOriginalsOnly();
        }

        void open(Photo photo) => unawaited(
          openPhotoList(
            tester.element(find.text('原列表')),
            app,
            app.photos,
            photo,
          ),
        );
        open(source);
        await visibleEditor(source);
        late Photo latest;
        for (final (i, id) in ['neon', 'snow'].indexed) {
          await _openAi(tester);
          await _tap(tester, _key('ai-mode-image'));
          await _tap(tester, _key('ai-template-$id'));
          await _tap(tester, _key('ai-request'));
          await _tap(tester, find.text('确认生成新图'));
          latest = await _replaceCurrentPhoto(tester);
          expect(File(latest.path).readAsBytesSync(), _imageOutputs[i]);
          expectOriginalsOnly();
        }
        await _tap(tester, find.byTooltip('返回相册'));
        await frames(tester, count: 25);
        expect(find.text('原列表'), findsOneWidget);
        expect(find.byType(EditorPage), findsNothing);
        expectOriginalsOnly();
        open(source);
        await visibleEditor(latest);
        final swipe = find.byType(PhotoSwipeSurface);
        expect(tester.widget<PhotoSwipeSurface>(swipe).canSwipe!(), true);
        await tester.drag(swipe, const Offset(-120, 0));
        await visibleEditor(next);
        await tester.binding.handlePopRoute();
        await frames(tester, count: 25);
        expectOriginalsOnly();
        open(source);
        await visibleEditor(latest);
        await _tap(tester, find.byTooltip('撤销'));
        await visibleEditor(source);
        await _tap(tester, find.byTooltip('返回相册'));
        await frames(tester, count: 25);
        open(source);
        await visibleEditor(source);
        expect(provider.requests, hasLength(2));
        await tester.pumpWidget(const SizedBox());
        await frames(tester);
      }, provider.create);
    },
  );

  for (final scenario in [
    'older result',
    'removed source',
    'other owner',
    'legacy image',
  ]) {
    testWidgets('recipe on a saved image resolves original safely: $scenario', (
      tester,
    ) async {
      final provider = _Provider()..images.addAll(_imageOutputs);
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final photo = Photo(core.source.path, 'source.png', const {
          'width': 1,
          'height': 1,
        });
        final file = File(p.join(core.root, 'originals', 'result.jpg'));
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(_imageOutputs.last);
        final digest = sha256.convert(_imageOutputs.last).toString();
        final source = AiPhotoSource(
          photo,
          scenario == 'other owner' ? 'another' : '',
          core.sourceSha,
        );
        final result = Photo(file.path, 'AI-${digest.substring(0, 10)}.jpg', {
          'width': 1,
          'height': 1,
          if (scenario != 'legacy image')
            'aiOriginalV1': {...source.link, 'active': false},
        });
        final dynamic editor = await _openFromPhotoList(
          tester,
          core,
          registered: result,
        );
        final app = (editor.widget as EditorPage).state;
        if (scenario != 'removed source') app.photos = [result, photo];
        if (scenario == 'older result') {
          await _checkOriginalComparison(tester, core, photo.path);
        } else {
          final before = core.reviews.length;
          await _tap(tester, _key('editor-compare-toggle'));
          await untilMenu(tester, () => editor.error != null);
          expect(editor.comparison, isNull);
          expect(editor.preview, isNotNull);
          expect(
            core.reviews
                .skip(before)
                .where(
                  (request) =>
                      request.payload['maxEdge'] == 1280 ||
                      request.payload['path'] == photo.path,
                ),
            isEmpty,
          );
          expect(editor.error, contains('最初的原片'));
          await _tap(tester, _key('editor-compare-toggle'));
          await untilMenu(
            tester,
            () => editor.error == null && !editor.rendering,
          );
        }
        await _openAi(tester);
        await _tap(tester, _key('ai-mode-image'));
        await _tap(tester, _key('ai-template-neon'));
        await _tap(tester, _key('ai-request'));
        await _tap(tester, find.text('确认生成新图'));
        if (scenario == 'older result') {
          await untilMenu(
            tester,
            () => find.text('替换当前照片').evaluate().isNotEmpty,
          );
          expect(provider.requests, hasLength(1));
          expect(core.photoOps.first.$2['path'], photo.path);
          expect(core.photoOps.first.$2['expectedSourceSha'], core.sourceSha);
        } else {
          await untilMenu(
            tester,
            () => find.textContaining('未发送照片').evaluate().isNotEmpty,
          );
          expect(provider.requests, isEmpty);
          expect(core.photoOps, isEmpty);
        }
      }, provider.create);
    });
  }

  for (final history in [true, false]) {
    testWidgets(
      'Qwen recovery after download failure, from history = $history',
      (tester) async {
        const config = AiServiceConfig(
          provider: AiProvider.aliyun,
          baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          apiKey: 'fixture-key',
          imageModel: 'qwen-image-2.1-turbo',
        );
        await const AiServiceStore().save(config);
        const id = 'd8dea022-e25f-408d-88c8-25c3cc5c1bdd';
        const host = 'dashscope-66f3.oss-cn-hangzhou.aliyuncs.com';
        final requests = <http.Request>[];
        final core = _AiMenuCore();
        var downloads = 0;
        await http.runWithClient(
          () async {
            final dynamic editor = await _openFromPhotoList(tester, core);
            final app = (editor.widget as EditorPage).state;
            editor.change(() => editor.recipe.setValue(3, 11));
            await untilMenu(
              tester,
              () => editor.displayedRevision == editor.revision,
            );
            final original = List<int>.from(editor.recipe.values);
            final before = aiImageDiagnostics(editor.owner as String).length;
            await _openAi(tester);
            final photo = _key('editor-photo-viewport');
            final rect = tester.getRect(photo);
            await _tap(tester, _key('ai-mode-image'));
            await _tap(tester, _key('ai-template-neon'));
            await _tap(tester, _key('ai-request'));
            expect(find.textContaining(_neon.name), findsOneWidget);
            expect(find.text('查看指令').hitTestable(), findsOneWidget);
            expect(find.text(_neon.prompt), findsNothing);
            expect(find.text('找回出图').hitTestable(), findsOneWidget);
            expect(requests, isEmpty);
            if (history) {
              await _tap(tester, _key('ai-recover-image'));
              await frames(tester, count: 25);
              expect(requests.single.url.path, '/api/v1/tasks');
              expect(find.textContaining('13:30:35'), findsOneWidget);
              expect(find.textContaining('5c1bdd'), findsOneWidget);
              expect(find.textContaining(id), findsNothing);
              expect(core.photoOps, isEmpty);
              await _tap(tester, find.text('取回预览'));
              await frames(tester, count: 25);
            } else {
              await _tap(tester, find.text('确认生成新图'));
            }
            await untilMenu(
              tester,
              () => find.text('重新下载').evaluate().isNotEmpty,
            );
            expect(downloads, 1);
            expect(find.text('优化参考图'), findsNothing);
            expect(find.text('确认生成新图'), findsNothing);
            expect(tester.getRect(photo), rect);
            await _tap(tester, find.text('重新下载'));
            await untilMenu(
              tester,
              () => find.text('替换当前照片').evaluate().isNotEmpty,
            );
            expect(downloads, 2);
            expect(requests.map((r) => r.method), [
              if (history) ...['GET', 'GET'] else 'POST',
              'GET',
              'GET',
              'GET',
            ]);
            expect(requests[requests.length - 2].url.path, '/api/v1/tasks/$id');
            for (final r in requests.where((r) => r.url.host == host)) {
              expect(r.headers['authorization'], isNull);
              expect(r.followRedirects, isFalse);
            }
            expect(core.photoOps.map((op) => op.$1), [
              if (!history) 'media.aiRender',
              'media.aiPrepare',
            ]);
            expect(core.received, RealtimeCore.png);
            expect(find.text('另存副本'), findsNothing);
            expect(find.text('返回配方').hitTestable(), findsOneWidget);
            expect(find.text(_neon.prompt), findsNothing);
            expect(find.text('查看指令'), history ? findsNothing : findsOneWidget);
            expect(
              aiImageDiagnostics(editor.owner as String).length,
              before + (history ? 0 : 1),
            );
            final sent = requests.length;
            expect(app.photos, isEmpty);
            final result = await _replaceCurrentPhoto(tester);
            final dynamic replacement = tester.state(find.byType(EditorPage));
            expect(app.photos, isEmpty);
            expect(replacement.widget.photo.path, isNot(core.source.path));
            expect(replacement.restored, isTrue);
            expect(replacement.recipe.values[3], 0);
            final draft = core.requests.lastWhere(
              (r) =>
                  r.operation == 'draft.save' &&
                  r.payload['path'] == core.source.path,
            );
            expect(draft.recipe['values'], original);
            final back = find.byTooltip('返回相册');
            expect(back.hitTestable(), findsOneWidget);
            if (history) {
              await _tap(tester, back);
            } else {
              await tester.binding.handlePopRoute();
            }
            await frames(tester, count: 25);
            expect(find.text('入口照片列表'), findsOneWidget);
            expect(find.byType(EditorPage), findsNothing);
            expect(app.photos, isEmpty);
            expect(File(result.path).existsSync(), isTrue);
            expect(
              _readPhotoIndex(app).map((p) => p.path),
              contains(result.path),
            );
            expect(core.photoOps.map((op) => op.$1), [
              if (!history) 'media.aiRender',
              'media.aiPrepare',
            ]);
            expect(requests, hasLength(sent));
            expect(core.source.readAsBytesSync(), RealtimeCore.png);
            expect(
              requests.where((r) => r.method == 'POST').length,
              history ? 0 : 1,
            );
          },
          () => MockClient((req) async {
            requests.add(req);
            if (req.url.host == host) {
              if (++downloads == 1) return http.Response('unavailable', 503);
              return http.Response.bytes(RealtimeCore.png, 200);
            }
            if (req.url.path == '/api/v1/tasks') {
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'task_id': id,
                      'model_name': config.imageModel,
                      'status': 'SUCCEEDED',
                      'gmt_create': DateTime(
                        2026,
                        12,
                        14,
                        13,
                        30,
                        35,
                      ).millisecondsSinceEpoch,
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'output': {
                  'task_id': id,
                  'task_status': 'SUCCEEDED',
                  'choices': [
                    {
                      'message': {
                        'content': [
                          {'image': 'https://$host/one.png?Expires=123'},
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
      },
    );
  }

  for (final (size, bottom, scale) in [
    (const Size(320, 600), 0.0, 1.0),
    (const Size(360, 792), 24.0, 1.0),
    (const Size(390, 844), 48.0, 1.3),
  ]) {
    testWidgets('image confirmation clears bottom navigation at $size', (
      tester,
    ) async {
      tester.view.padding = FakeViewPadding(bottom: bottom);
      tester.view.viewPadding = FakeViewPadding(bottom: bottom);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await const AiServiceStore().save(
        const AiServiceConfig(
          provider: AiProvider.aliyun,
          baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          apiKey: 'fixture-key',
          imageModel: 'qwen-image-2.1-turbo',
        ),
      );
      final core = _AiMenuCore();
      await openMenu(tester, size: size, textScale: scale, suppliedCore: core);
      await _openAi(tester);
      final photo = _key('editor-photo-viewport');
      final before = tester.getRect(photo);
      await _tap(tester, _key('ai-mode-image'));
      await _tap(tester, _key('ai-request'));
      final button = find.widgetWithText(FilledButton, '确认生成新图');
      expect(button.hitTestable(), findsOneWidget);
      final rect = tester.getRect(button);
      expect(size.height - bottom - rect.bottom, greaterThanOrEqualTo(15));
      expect(rect.height, greaterThanOrEqualTo(40));
      expect(find.text('找回出图').hitTestable(), findsOneWidget);
      expect(find.text('查看指令').hitTestable(), findsOneWidget);
      expect(find.textContaining('可能计费'), findsOneWidget);
      expect(find.textContaining(' px'), findsNothing);
      expect(tester.getRect(photo), before);
      expect(core.photoOps, isEmpty);
    });
  }

  testWidgets(
    'Qwen image shows timed stages and reconfirms smaller input after an HTTP 500',
    (tester) async {
      await const AiServiceStore().save(
        const AiServiceConfig(
          provider: AiProvider.aliyun,
          baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          apiKey: 'fixture-key',
          imageModel: 'qwen-image-2.1-turbo',
        ),
      );
      const id = '0fa77201-c534-49c9-86b9-b5f50ff17268';
      final requests = <http.Request>[];
      final first = Completer<http.Response>();
      final core = _AiMenuCore();
      await http.runWithClient(
        () async {
          await openMenu(
            tester,
            size: const Size(360, 792),
            suppliedCore: core,
          );
          await _openAi(tester);
          final photo = _key('editor-photo-viewport');
          final rect = tester.getRect(photo);
          await _tap(tester, _key('ai-mode-image'));
          await _tap(tester, _key('ai-template-neon'));
          await _tap(tester, _key('ai-request'));
          expect(find.textContaining(' px'), findsNothing);
          expect(find.text('参考图长边'), findsNothing);
          expect(find.text('异步'), findsNothing);
          expect(find.text('同步'), findsNothing);
          expect(find.text('找回出图').hitTestable(), findsOneWidget);
          expect(requests, isEmpty);
          await _tap(tester, find.text('确认生成新图'));
          await untilMenu(tester, () => requests.isNotEmpty);
          expect(find.text('正在提交请求').hitTestable(), findsOneWidget);
          expect(find.text('约 15%'), findsOneWidget);
          expect(find.text('停止等待').hitTestable(), findsOneWidget);
          await tester.pump(const Duration(seconds: 5));
          expect(find.text('已用 00:05'), findsOneWidget);
          expect(tester.getRect(photo), rect);
          first.complete(
            http.Response(
              jsonEncode({
                'code': 'InternalError.Algo',
                'message': 'private-text',
                'request_id': id,
              }),
              500,
            ),
          );
          final retry = find.text('优化参考图');
          await untilMenu(tester, () => retry.evaluate().isNotEmpty);
          expect(retry.hitTestable(), findsOneWidget);
          expect(
            find.textContaining('HTTP 500 · InternalError.Algo'),
            findsOneWidget,
          );
          expect(find.textContaining('private-text'), findsNothing);
          expect(find.textContaining(id), findsOneWidget);
          expect(find.textContaining('已用 '), findsNothing);
          expect(tester.getRect(photo), rect);
          expect(core.photoOps.single.$2['maxEdge'], 2048);
          expect(requests.first.headers['x-dashscope-async'], 'enable');
          await _tap(tester, retry);
          expect(find.textContaining('优化后的参考图'), findsOneWidget);
          await tester.pump(const Duration(seconds: 2));
          expect(requests, hasLength(1));
          await _tap(tester, find.text('确认生成新图'));
          await untilMenu(
            tester,
            () => find.text('百炼已接单，正在排队').evaluate().isNotEmpty,
          );
          await tester.pump(const Duration(seconds: 3));
          expect(find.text('百炼正在生成图片'), findsOneWidget);
          await tester.pump(const Duration(seconds: 3));
          await untilMenu(
            tester,
            () => find.text('替换当前照片').evaluate().isNotEmpty,
          );
          expect(requests.map((r) => r.method), [
            'POST',
            'POST',
            'GET',
            'GET',
            'GET',
          ]);
          expect(requests[1].headers['x-dashscope-async'], 'enable');
          expect(requests.last.headers['authorization'], isNull);
          final dynamic editor = tester.state(find.byType(EditorPage));
          final history = aiImageDiagnostics(editor.owner as String);
          expect(history.last['mode'], 'async');
          expect(history.last['maxEdge'], 1280);
          expect(history.last['width'], 1);
          expect(history.last['bytes'], core.rendered.length);
          expect(history.last['success'], isTrue);
          expect(history.last['stage'], 'complete');
          final failed = history[history.length - 2];
          expect(failed['mode'], 'async');
          expect(failed['stage'], 'submit');
          expect(failed['httpStatus'], 500);
          expect(failed['errorCode'], 'InternalError.Algo');
          expect(failed['requestId'], id);
          expect(core.photoOps[1].$2['maxEdge'], 1280);
          expect(
            jsonDecode(
              utf8.decode(requests[1].bodyBytes),
            )['input']['messages'].first['content'].last,
            jsonDecode(
              utf8.decode(requests.first.bodyBytes),
            )['input']['messages'].first['content'].last,
          );
          expect(core.source.readAsBytesSync(), RealtimeCore.png);
        },
        () => MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) return first.future;
          if (requests.length == 5) {
            return http.Response.bytes(RealtimeCore.png, 200);
          }
          return http.Response(
            jsonEncode({
              'output': {
                'task_id': id,
                'task_status': requests.length == 2
                    ? 'PENDING'
                    : requests.length == 3
                    ? 'RUNNING'
                    : 'SUCCEEDED',
                'choices': [
                  {
                    'message': {
                      'content': [
                        {
                          'image': 'https://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/one.png?Expires=123',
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
    },
  );

  testWidgets(
    'AI image shows the sent prompt on demand and cancels without replacing',
    (tester) async {
      final provider = _Provider();
      await http.runWithClient(() async {
        final core = _AiMenuCore();
        final menu = await openMenu(tester, suppliedCore: core);
        final dynamic editor = menu.state;
        final original = List<int>.from(editor.recipe.values);
        final historyCount = editor.undo.length as int;
        await _openAi(tester);
        await _tap(tester, _key('ai-mode-image'));
        await _tap(tester, _key('ai-template-neon'));
        await _tap(tester, _key('ai-request'));
        expect(find.text('确认生成新图'), findsOneWidget);
        expect(find.textContaining(_neon.name), findsOneWidget);
        await _inspectImagePrompt(tester, _neon.prompt);
        await _tap(tester, find.text('返回修改'));
        const custom = '只柔化光线，保留原有背景和人物，不增加花枝。';
        editor.aiEdit.shelf.useOnce(custom);
        await _tap(tester, _key('ai-request'));
        expect(find.text('${_neon.name} · 已修改'), findsOneWidget);
        await _inspectImagePrompt(tester, custom);
        expect(provider.requests, isEmpty);
        expect(core.photoOps, isEmpty);
        await _tap(tester, find.text('确认生成新图'));
        await untilMenu(
          tester,
          () => find.text('替换当前照片').evaluate().isNotEmpty,
          reason: '${editor.aiEdit.problem}',
        );
        expect(provider.requests.single.url.path, '/custom/v1/images/edits');
        expect(
          utf8.decode(provider.requests.single.bodyBytes, allowMalformed: true),
          allOf(contains(custom), isNot(contains(_neon.prompt))),
        );
        expect(core.photoOps.map((op) => op.$1), [
          'media.aiRender',
          'media.aiPrepare',
        ]);
        expect(core.photoOps.first.$2['maxEdge'], 2048);
        expect(core.received, RealtimeCore.png);
        expect(
          tester.widget<SplitCompare>(find.byType(SplitCompare)).effect,
          core.resultPath,
        );
        expect(find.text('另存副本'), findsNothing);
        expect(find.byTooltip('返回生成前的照片').hitTestable(), findsOneWidget);
        await _inspectImagePrompt(tester, custom);
        await _tap(tester, find.text('返回配方'));
        await untilMenu(tester, () => _key('ai-request').evaluate().isNotEmpty);
        expect(tester.state(find.byType(EditorPage)), same(editor));
        expect(editor.widget.photo.path, core.source.path);
        expect(editor.widget.state.photos, isEmpty);
        expect(editor.aiEdit.effectPath, isNull);
        expect(core.photoOps.map((op) => op.$1), [
          'media.aiRender',
          'media.aiPrepare',
        ]);
        expect(provider.requests, hasLength(1));
        expect(editor.recipe.values, original);
        expect(editor.undo.length, historyCount);
        expect(core.source.readAsBytesSync(), RealtimeCore.png);
      }, provider.create);
    },
  );
}
