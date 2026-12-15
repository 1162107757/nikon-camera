import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_retouch_templates.dart';
import 'community_state.dart';
import 'domain.dart';

enum AiConflictChoice { device, cloud, both }

class AiSyncSnapshot {
  AiSyncSnapshot(
    this.revision,
    this.items,
    this.favorites, {
    this.cleared = false,
  });
  final int revision;
  final Map<String, AiEditTemplate> items;
  final Map<AiEditMode, List<String>> favorites;
  final bool cleared;
  factory AiSyncSnapshot.fromJson(Json data) {
    final rows = (data['items'] as List).map(
      (v) => AiEditTemplate.parse(object(v), mine: true),
    );
    final stars = object(data['favorites']);
    final items = {for (final row in rows) row.id: row};
    if (items.length != rows.length) throw const FormatException('配方标识重复');
    return AiSyncSnapshot(data['revision'] as int, items, {
      for (final mode in AiEditMode.values)
        mode: List<String>.from(stars[mode.name] ?? const []),
    }, cleared: data['cleared'] == true);
  }
  factory AiSyncSnapshot.local(AiTemplateLibrary lib) => AiSyncSnapshot(
    0,
    {
      for (final shelf in lib.shelves.values)
        for (final r in shelf.mine) r.id: r,
    },
    {for (final shelf in lib.shelves.values) shelf.mode: shelf.favorites},
  );
  Json get body => {
    'items': [for (final row in items.values) row.toJson()],
    'favorites': {
      for (final entry in favorites.entries) entry.key.name: entry.value,
    },
  };
  Json toJson() => {...body, 'revision': revision, 'cleared': cleared};

  // Three-way merge by stable ID. Missing IDs are deletions, never name matches.
  AiSyncSnapshot merge(
    AiSyncSnapshot? base,
    AiSyncSnapshot cloud, {
    Map<String, AiConflictChoice> choices = const {},
  }) {
    final result = <String, AiEditTemplate>{};
    final ids = {...items.keys, ...cloud.items.keys, ...?base?.items.keys};
    for (final id in ids) {
      final here = items[id], there = cloud.items[id], old = base?.items[id];
      final a = jsonEncode(here?.toJson()),
          b = jsonEncode(there?.toJson()),
          c = jsonEncode(old?.toJson());
      final conflict = AiRecipeConflict(here, there, old);
      final choice = choices[conflict.key];
      AiEditTemplate? use;
      if (a == b || b == c) {
        use = here;
      } else if (a == c) {
        use = there;
      } else if (choice == null) {
        throw conflict;
      } else if (choice == AiConflictChoice.both) {
        use = there ?? here;
        if (here != null && there != null) {
          final copy = AiEditTemplate.parse({
            ...here.toJson(),
            'id': 'u${communityKey()}',
            'name': '${String.fromCharCodes(here.name.runes.take(18))}·本机',
          }, mine: true);
          result[copy.id] = copy;
        }
      } else {
        use = choice == AiConflictChoice.device ? here : there;
      }
      if (use != null) result[id] = use;
    }
    final pins = <AiEditMode, List<String>>{};
    for (final mode in AiEditMode.values) {
      final here = favorites[mode]!,
          there = cloud.favorites[mode]!,
          old = base?.favorites[mode] ?? const <String>[];
      final defaults = aiTemplates[mode]!.take(2).map((r) => r.id).toList();
      final combined =
          (base == null && cloud.revision > 0 && listEquals(here, defaults)) ||
              listEquals(here, old)
          ? there
          : listEquals(there, old)
          ? here
          : <String>{
              ...here.where((id) => !old.contains(id) || there.contains(id)),
              ...there.where((id) => !old.contains(id) || here.contains(id)),
            }.toList();
      pins[mode] = combined
          .where((id) => !ids.contains(id) || result.containsKey(id))
          .toList();
    }
    return AiSyncSnapshot(cloud.revision, result, pins);
  }
}

class AiRecipeConflict implements Exception {
  const AiRecipeConflict(this.device, this.cloud, this.previous);
  final AiEditTemplate? device, cloud, previous;
  String get key =>
      jsonEncode([device?.toJson(), cloud?.toJson(), previous?.toJson()]);
  @override
  String toString() =>
      '「${(device ?? cloud ?? previous)!.name}」两端都有改动，请选择要保留的版本。';
}

class AiRecipeStore extends ChangeNotifier {
  AiRecipeStore._(this.state, this.owner)
    : api = CommunityApi(state),
      library = AiTemplateLibrary(owner);
  static final _stores = Expando<AiRecipeStore>();
  static AiRecipeStore of(AppState state) {
    final current = _stores[state];
    if (current != null && current.owner == state.signedInOwner) return current;
    current?._retire();
    return _stores[state] = AiRecipeStore._(state, state.signedInOwner);
  }

  final AppState state;
  final String owner;
  final CommunityApi api;
  final AiTemplateLibrary library;
  bool _retired = false;
  bool get active => !_retired && owner == state.signedInOwner;
  void _retire() {
    _retired = true;
    _later?.cancel();
    _epoch++;
  }

  void check({bool login = false}) {
    if (!active) throw const AppFailure('账号已改变，请重新打开。');
    if (login && owner.isEmpty) throw const AppFailure('请先登录 Huevia 账号。');
  }

  List<AiEditTemplate> catalog = [
    for (final list in aiTemplates.values) ...list,
  ];
  List<String> categories = aiCategories;
  String error = '', syncError = '';
  bool enabled = false, syncing = false;
  int _epoch = 0;
  Timer? _later;
  AiSyncSnapshot? _base;
  AiRecipeConflict? conflict;
  final _decisions = <String, AiConflictChoice>{};
  String get _key => 'ai.recipes.sync.v1.${jsonEncode(owner)}';
  static const _cache = 'ai.recipes.catalog.v1';
  Future<void>? _init, _fetch;
  Future<void> load() => _init ??= _load();
  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_cache);
    if (cached != null) {
      try {
        _catalog(object(jsonDecode(cached)));
      } catch (_) {
        /* Ignore a damaged cache. */
      }
    }
    await library.load();
    check();
    final saved = prefs.getString(_key);
    if (owner.isNotEmpty && saved != null) {
      final v = object(jsonDecode(saved));
      if (v['base'] is Map) _base = AiSyncSnapshot.fromJson(object(v['base']));
      enabled = v['enabled'] == true;
    }
    notifyListeners();
  }

  void _catalog(Json data) {
    final rows = (data['items'] as List)
        .map((v) => AiEditTemplate.parse(object(v)))
        .toList();
    final names = (data['categories'] as List)
        .map((v) => object(v)['name'] as String)
        .where((v) => v.isNotEmpty)
        .toSet()
        .toList();
    if (rows.map((r) => r.id).toSet().length != rows.length) {
      throw const FormatException('目录重复');
    }
    catalog = rows;
    categories = names;
    for (final s in library.shelves.values) {
      s.replaceCatalog(rows);
    }
  }

  Future<void> refresh() =>
      _fetch ??= _refresh().whenComplete(() => _fetch = null);
  Future<void> _refresh() async {
    try {
      await load();
      check();
      final data = await api.read('/ai-recipes/catalog');
      check();
      _catalog(data);
      error = '';
      await (await SharedPreferences.getInstance()).setString(
        _cache,
        jsonEncode(data),
      );
    } catch (_) {
      error = '在线配方暂不可用，已显示本机内容。';
    }
    if (!active) return;
    notifyListeners();
    if (enabled) await sync();
  }

  List<AiEditTemplate> get mine => [
    for (final s in library.shelves.values) ...s.mine,
  ];
  bool saved(AiEditTemplate r) {
    final origin = r.originId.isNotEmpty && r.id.startsWith('friend-');
    return mine.any(
      (t) =>
          t.originId == (origin ? r.originId : r.id) &&
          t.originVersion == (origin ? r.originVersion : r.version),
    );
  }

  bool pinned(AiEditTemplate r) => library.shelves[r.mode]!.pinned(r);
  Future<void> toggle(AiEditTemplate r) async {
    await load();
    check();
    library.shelves[r.mode]!.toggle(r);
    await persist();
    if (r.community && owner.isNotEmpty && active) {
      try {
        await write('/${r.id}/favorite', {'favorite': pinned(r)});
      } catch (_) {
        /* Local star remains usable offline. */
      }
    }
  }

  Future<void> saveCopy(AiEditTemplate r) async {
    await load();
    check();
    if (saved(r)) return;
    final shelf = library.shelves[r.mode]!;
    var name = r.name, n = 1;
    while (shelf.all.any((item) => item.name == name)) {
      name = '${String.fromCharCodes(r.name.runes.take(16))}·副本${n++}';
    }
    shelf.save(name: name, prompt: r.prompt, source: r, selectAfter: false);
    await persist();
  }

  Future<void> report(AiEditTemplate r, String reason) async {
    await write('/${r.id}/report', {'reason': reason});
  }

  Future<Json> write(String path, Json body, {String method = 'POST'}) async {
    check(login: true);
    final result = await api.write(
      '/ai-recipes$path',
      body,
      owner,
      method: method,
    );
    check();
    return result;
  }

  Future<Json> read(String path, {bool login = true}) async {
    check(login: login);
    final result = await api.read('/ai-recipes$path', login: login);
    check();
    return result;
  }

  Future<void> persist() async {
    check();
    await library.persist();
    check();
    notifyListeners();
    _schedule();
  }

  void _schedule() {
    _later?.cancel();
    if (enabled && active) {
      _later = Timer(const Duration(milliseconds: 700), () {
        if (enabled && active) unawaited(sync());
      });
    }
  }

  Future<void> _saveSync() async {
    final prefs = await SharedPreferences.getInstance();
    check();
    if (!await prefs.setString(
      _key,
      jsonEncode({'enabled': enabled, 'base': _base?.toJson()}),
    )) {
      throw const AppFailure('本机同步状态保存失败。');
    }
  }

  Future<void> setSync(bool value) async {
    await load();
    check(login: true);
    _epoch++;
    _decisions.clear();
    _later?.cancel();
    enabled = value;
    syncError = '';
    conflict = null;
    await _saveSync();
    notifyListeners();
    if (value) await sync();
  }

  Future<void> clearCloud() async {
    check(login: true);
    if (syncing) throw const AppFailure('正在同步，请稍后再试。');
    await setSync(false);
    final cloud = await read('/sync');
    final response = await write('/sync', {
      'expectedRevision': cloud['revision'],
    }, method: 'DELETE');
    _base = AiSyncSnapshot(response['revision'] as int, {}, {
      for (final m in AiEditMode.values) m: [],
    }, cleared: true);
    await _saveSync();
    notifyListeners();
  }

  Future<void> sync({AiConflictChoice? choice}) async {
    if (!active || !enabled || syncing || owner.isEmpty) return;
    if (choice != null && conflict != null) {
      _decisions[conflict!.key] = choice;
    }
    syncing = true;
    syncError = '';
    conflict = null;
    notifyListeners();
    final ticket = _epoch;
    bool current() => active && ticket == _epoch && enabled;
    try {
      final cloud = AiSyncSnapshot.fromJson(await read('/sync'));
      if (!current()) return;
      if (cloud.cleared && _base?.revision != cloud.revision) {
        enabled = false;
        _base = cloud;
        syncError = '云端配方已清除。已暂停同步，重新开启才会上传本机配方。';
        await _saveSync();
        return;
      }
      final local = AiSyncSnapshot.local(library);
      final merged = local.merge(_base, cloud, choices: _decisions);
      final needsWrite = !mapEqualsByJson(merged.body, cloud.body);
      final response = needsWrite
          ? await write('/sync', {
              'expectedRevision': cloud.revision,
              ...merged.body,
            }, method: 'PUT')
          : cloud.toJson();
      if (!current()) return;
      _base = AiSyncSnapshot(
        response['revision'] as int,
        merged.items,
        merged.favorites,
      );
      if (!mapEqualsByJson(local.body, AiSyncSnapshot.local(library).body)) {
        // An edit arrived during the request. Merge again against the previous base.
        _base = local;
        _schedule();
        return;
      }
      for (final shelf in library.shelves.values) {
        shelf.replaceMine(
          merged.items.values.toList(),
          merged.favorites[shelf.mode]!,
        );
      }
      _decisions.clear();
      await library.persist();
      await _saveSync();
    } on AiRecipeConflict catch (e) {
      conflict = e;
      syncError = e.toString();
    } catch (e) {
      if (current()) {
        syncError = e is AppFailure ? e.message : '同步未完成，本机配方已保留。请重试。';
      }
    } finally {
      syncing = false;
      if (active) notifyListeners();
    }
  }
}

bool mapEqualsByJson(Json a, Json b) => jsonEncode(a) == jsonEncode(b);
