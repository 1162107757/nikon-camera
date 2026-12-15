import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_recipe_actions.dart';
import 'package:huevia/ai_recipe_store.dart';
import 'package:huevia/ai_retouch_templates.dart';
import 'package:huevia/domain.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Server extends HueviaCore {
  int writes = 0;
  Json data = {
    'items': [],
    'revision': 0,
    'favorites': {'color': [], 'image': []},
    'cleared': false,
  };
  bool offline = false;
  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    if (offline) throw const AppFailure('offline');
    expect(payload['ownerId'], 'alice');
    expect(payload['path'], '/ai-recipes/sync');
    if (op == 'community.write') {
      final body = object(payload['body']);
      expect(body['expectedRevision'], data['revision']);
      writes++;
      final clear = payload['method'] == 'DELETE';
      data = {
        'items': clear ? [] : body['items'],
        'revision': writes,
        'cleared': clear,
        'favorites': clear ? {'color': [], 'image': []} : body['favorites'],
      };
    }
    return object(jsonDecode(jsonEncode(data)));
  }
}

AiRecipeStore _device(_Server server) {
  SharedPreferences.setMockInitialValues({});
  return AiRecipeStore.of(
    AppState(server)
      ..session = {
        'user': {'id': 'alice'},
      },
  );
}

void main() {
  test(
    'merge by stable id does not overwrite conflicting updates or deletion',
    () async {
      final server = _Server(), first = _device(server);
      await first.load();
      final shelf = first.library.shelves[AiEditMode.color]!;
      shelf.save(name: '暖夜', prompt: '暖一点', tags: ['路灯'], category: '夜景');
      shelf.useOnce('仅本次');
      await first.persist();
      expect(server.writes, 0);
      await first.setSync(true);
      expect(server.writes, 1);
      expect(jsonEncode(server.data), isNot(contains('仅本次')));
      final second = _device(server);
      await second.setSync(true);
      expect(second.mine.single.category, '夜景');
      expect(server.writes, 1);
      shelf.save(name: '暖夜', prompt: '提亮', updating: first.mine.single);
      await first.sync();
      final other = second.library.shelves[AiEditMode.color]!;
      other.save(name: '暖夜', prompt: '降噪', updating: second.mine.single);
      await second.sync();
      expect(second.conflict, isNotNull);
      expect(server.writes, 2);
      await second.sync(choice: AiConflictChoice.both);
      expect(second.mine.map((r) => r.prompt).toSet(), {'提亮', '降噪'});
      await first.sync();
      expect(first.mine, hasLength(2));
      other.remove(second.mine.firstWhere((r) => r.prompt == '降噪'));
      await second.sync();
      await first.sync();
      expect(first.mine.single.prompt, '提亮');
      await second.clearCloud();
      final count = server.writes;
      await first.sync();
      expect(first.enabled, false);
      expect(server.writes, count);
      expect(first.mine.single.prompt, '提亮');
      expect((server.data['items'] as List), isEmpty);
    },
  );
  test(
    'offline edits survive and changing accounts rejects stale requests',
    () async {
      final server = _Server(), store = _device(server);
      await store.setSync(true);
      server.offline = true;
      store.library.shelves[AiEditMode.image]!.save(name: '冬夜', prompt: '暖光');
      await store.sync();
      expect(store.syncError, isNotEmpty);
      expect(store.mine.single.mode, AiEditMode.image);
      server.offline = false;
      await store.sync();
      expect(store.syncError, isEmpty);
      expect((server.data['items'] as List).single['prompt'], '暖光');
      store.state.session = {
        'user': {'id': 'bob'},
      };
      final other = AiRecipeStore.of(store.state);
      await other.load();
      expect(other.mine, isEmpty);
      expect(other.enabled, false);
      await expectLater(store.write('/shares', {}), throwsA(isA<AppFailure>()));
    },
  );
  test('catalog updates preserve active prompt but remove withdrawn works in next session', () {
    final s = AiTemplateShelf(AiEditMode.color)..editing = true;
    final prior = s.selected;
    final replacement = AiEditTemplate.parse({
      ...prior.toJson(),
      'prompt': '新版',
      'version': 2,
    });
    s.replaceCatalog([replacement]);
    expect(s.prompt, prior.prompt);
    expect(s.hasUpdate, true);
    s.select(replacement);
    expect(s.prompt, '新版');
    s.useOnce('本次');
    s.replaceCatalog([aiTemplates[AiEditMode.color]![1]]);
    expect(s.prompt, '本次');
    s.clearTemporary();
    expect(s.selected.id, 'warm');
    expect(s.strip, hasLength(1));
  });
  test('private DTO omits settings, sample URLs, author identity, credentials and history', () {
    final r = AiEditTemplate.parse({
      ...aiTemplates[AiEditMode.color]!.first.toJson(),
      'apiKey': 'must-not-sync',
      'url': 'https://example.invalid',
      'beforeUrl': 'https://example.invalid/photo',
      'userId': '123',
      'history': ['text'],
    });
    expect(r.beforeUrl, '');
    expect(r.toJson().keys.toSet(), {
      'id',
      'name',
      'prompt',
      'mode',
      'category',
      'tags',
      'style',
    });
    expect(
      () =>
          AiTemplateShelf(AiEditMode.color)
              .save(name: '标签', prompt: '自然', tags: ['a', 'b', 'c', 'd']),
      throwsA(isA<AppFailure>()),
    );
    expect(
      () =>
          AiTemplateShelf(AiEditMode.image)
              .save(name: '标签', prompt: '自然', tags: ['sk-abcdefghijklmnop']),
      throwsA(isA<AppFailure>()),
    );
  });
  test(
    'legacy shelf migrates by mode, guest items require explicit import',
    () async {
      SharedPreferences.setMockInitialValues({
        'editor.ai.templates.v1.""': jsonEncode({
          'image': {
            'mine': [
              {'id': 'u1', 'style': 2, 'prompt': '冷色', 'name': '游客配方'},
            ],
            'favorites': ['u1'],
            'selected': 'u1',
          },
        }),
      });
      final guest = AiTemplateLibrary(''), signed = AiTemplateLibrary('alice');
      await guest.load();
      await signed.load();
      final private = signed.shelves[AiEditMode.image]!,
          item = guest.shelves[AiEditMode.image]!.selected;
      expect(private.mine, isEmpty);
      expect(item.mode, AiEditMode.image);
      private.importGuest(item);
      private.importGuest(item);
      expect(private.mine.single.name, '游客配方');
      expect(item.category, '');
    },
  );
  test('friend URL is parsed as code and no arbitrary host is fetched', () {
    expect(
      aiShareCode(
        'https://example.invalid/preset-library/ai-recipes/s/hv-0abc-1234-5678',
      ),
      'HV-0ABC-1234-5678',
    );
    expect(
      () => aiShareCode('https://example.invalid/'),
      throwsA(isA<AppFailure>()),
    );
  });
  test('sample strips APP metadata and rejects malformed input', () {
    final bytes = Uint8List.fromList([
      255,
      216,
      255,
      225,
      0,
      5,
      71,
      80,
      83,
      255,
      254,
      0,
      3,
      1,
      255,
      218,
      0,
      2,
      14,
      15,
      255,
      217,
    ]);
    expect(aiSampleJpeg(bytes), [255, 216, 255, 218, 0, 2, 14, 15, 255, 217]);
    expect(() => aiSampleJpeg(Uint8List(8)), throwsA(isA<AppFailure>()));
  });
}
