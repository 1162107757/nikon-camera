import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'domain.dart';

enum AiEditMode {
  color('参数调色', 1280),
  image('生成新图', 2048);

  const AiEditMode(this.label, this.edge);
  final String label;
  final int edge;
}

const aiCategories = ['人像', '夜景', '街拍', '风景', '胶片', '日常', '创意'];
const aiRecipeBase =
    'https://nikon-d8girdjsr252fd90e-1252602548.ap-shanghai.app.tcloudbase.com/preset-library';
const _defaultCategory = {
  'rain': '夜景',
  'gold': '夜景',
  'warm': '胶片',
  'portrait': '人像',
  'street': '街拍',
  'soft': '日常',
  'nature': '风景',
  'muted': '日常',
  'snow': '创意',
  'neon': '夜景',
  'mono': '胶片',
  'sunset': '风景',
  'fog': '风景',
  'blue': '街拍',
  'leak': '胶片',
  'bokeh': '人像',
};

String _sample(Object? url) {
  if (url is! String || url.isEmpty) return '';
  final uri = Uri.tryParse(url);
  if (uri == null) return '';
  final resolved = uri.hasScheme
      ? uri
      : Uri.parse('$aiRecipeBase/')
            .resolve(url.startsWith('/ai-recipes/') ? url.substring(1) : url);
  if (resolved.userInfo.isNotEmpty ||
      resolved.scheme != 'https' ||
      resolved.port != 443 ||
      ![Uri.parse(aiRecipeBase).host, 'huevia.cc'].contains(resolved.host) ||
      !resolved.path.startsWith('/preset-library/ai-recipes/')) {
    return '';
  }
  return resolved.toString();
}

class AiEditTemplate {
  const AiEditTemplate(
    this.id,
    this.name,
    this.prompt,
    this.style, {
    this.custom = false,
    this.mode = AiEditMode.color,
    this.categoryName = '',
    this.tags = const [],
    this.author = '',
    this.description = '',
    this.recommended = false,
    this.beforeUrl = '',
    this.afterUrl = '',
    this.updatedAt = '',
    this.favoriteCount = 0,
    this.version = 1,
    this.originId = '',
    this.originAuthor = '',
    this.originVersion = 0,
    this.community = false,
  });
  final String id,
      name,
      prompt,
      categoryName,
      author,
      beforeUrl,
      afterUrl,
      updatedAt,
      originId,
      originAuthor;
  final int style, favoriteCount, version, originVersion;
  final bool custom, community, recommended;
  final String description;
  final AiEditMode mode;
  final List<String> tags;
  String get category =>
      categoryName.isNotEmpty ? categoryName : (_defaultCategory[id] ?? '');
  String get source => custom
      ? 'mine'
      : community
      ? 'community'
      : 'official';

  factory AiEditTemplate.parse(
    Json row, {
    bool mine = false,
    AiEditMode? fallback,
  }) {
    final mode = fallback ?? AiEditMode.values.byName(row['mode'] as String);
    final id = row['id'] as String,
        name = row['name'] as String,
        prompt = row['prompt'] as String;
    final style = (row['style'] ?? 0) as int;
    final category = (row['category'] ?? '') as String;
    final tags = List<String>.from(row['tags'] ?? const []);
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,96}$').hasMatch(id) ||
        mine && !id.startsWith('u') ||
        style < 0 ||
        style > 7 ||
        category.runes.length > 24 ||
        tags.length > 3 ||
        tags.any((t) => t.runes.length > 24) ||
        name.trim().isEmpty ||
        name.runes.length > 24) {
      throw const FormatException('配方格式无效');
    }
    for (final value in [
      name,
      prompt,
      if (category.isNotEmpty) category,
      ...tags,
    ]) {
      AiTemplateShelf.validatePrompt(value);
    }
    return AiEditTemplate(
      id,
      name,
      prompt,
      style,
      custom: mine,
      mode: mode,
      categoryName: category,
      tags: tags,
      description: row['description'] as String? ?? '',
      recommended: row['recommended'] == true,
      community: row['source'] == 'community',
      author: row['author'] as String? ?? '',
      beforeUrl: _sample(row['beforeUrl']),
      afterUrl: _sample(row['afterUrl']),
      updatedAt: row['updatedAt'] as String? ?? '',
      favoriteCount: row['favoriteCount'] as int? ?? 0,
      version: row['version'] as int? ?? 1,
      originId: row['originId'] as String? ?? '',
      originAuthor: row['originAuthor'] as String? ?? '',
      originVersion: row['originVersion'] as int? ?? 0,
    );
  }
  // Explicit allowlist shared by private sync, friend snapshots and submissions.
  Json toJson() => {
    'id': id,
    'name': name,
    'prompt': prompt,
    'style': style,
    'mode': mode.name,
    'category': category,
    'tags': tags,
    if (originId.isNotEmpty) ...{
      'originId': originId,
      'originVersion': originVersion,
      'originAuthor': originAuthor,
    },
  };
}

const aiTemplates = <AiEditMode, List<AiEditTemplate>>{
  AiEditMode.color: [
    AiEditTemplate('rain', '雨夜电影', '压低灯牌高光，暗部带青蓝，保留街灯的暖色。', 0),
    AiEditTemplate('warm', '暖调胶片', '让肤色和灯光偏暖，抬一点暗部，减淡杂色。', 1),
    AiEditTemplate('portrait', '清透人像', '提亮面部阴影，压住额头高光，肤色自然，保留皮肤纹理。', 2),
    AiEditTemplate('gold', '黑金夜色', '保留金色灯光，压暗背景，让夜景更有层次。', 3),
    AiEditTemplate('street', '冷调街拍', '整体偏冷，抬起街道暗部，蓝色克制，灯光不过曝。', 4),
    AiEditTemplate('soft', '日系柔光', '柔化强光和深色阴影，降低饱和度，画面轻盈明亮。', 5),
    AiEditTemplate('nature', '浓郁风光', '保留云层高光，压深树木与天空的颜色，增强自然层次。', 6),
    AiEditTemplate('muted', '低饱和', '降低整体饱和度，柔化亮部，留下淡淡的冷灰色调。', 7),
  ],
  AiEditMode.image: [
    AiEditTemplate(
      'snow',
      '冬夜飘雪',
      '让街道飘起细雪，近处雪花轻微虚化。保留行人、招牌文字与原始构图。',
      0,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'neon',
      '霓虹街头',
      '为街道加入青紫色霓虹反光，保留人物轮廓和招牌文字。',
      1,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'mono',
      '黑白电影',
      '转成黑白电影剧照，突出路人的剪影和地面倒影，保持原构图。',
      2,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'sunset',
      '日落暖光',
      '从画面右上方引入金色落日光晕，保留街景和人物位置。',
      3,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'fog',
      '薄雾清晨',
      '为远处街道添加一层浅蓝晨雾，近景清楚，保留主体和透视。',
      4,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'blue',
      '蓝调时刻',
      '把环境改成日落后的蓝调时刻，压暗天光，保留店铺暖光。',
      5,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'leak',
      '复古漏光',
      '模拟胶片相机的橙红色边缘漏光，保留原片人物和背景细节。',
      6,
      mode: AiEditMode.image,
    ),
    AiEditTemplate(
      'bokeh',
      '灯影散景',
      '在背景加入细小的金色散景光斑，不遮挡主体，不改动人物五官。',
      7,
      mode: AiEditMode.image,
    ),
  ],
};

/// Each shelf belongs to one local account and one kind of model.
/// One-off instructions remain in memory for the current photo only.
class AiTemplateShelf {
  AiTemplateShelf(this.mode)
    : _favorites = aiTemplates[mode]!.take(2).map((t) => t.id).toList(),
      _selected = aiTemplates[mode]!.first.id;
  final AiEditMode mode;
  final List<String> _favorites;
  final _mine = <AiEditTemplate>[];
  final _drafts = <String, String>{};
  String _selected;
  late List<AiEditTemplate> _public = aiTemplates[mode]!;
  AiEditTemplate? _held;
  bool editing = false;
  String selectedCategory = '全部';
  List<AiEditTemplate> get mine => List.unmodifiable(_mine);
  List<String> get favorites => List.unmodifiable(_favorites);
  List<AiEditTemplate> get all => [..._public, ..._mine];
  void clearTemporary() {
    _drafts.clear();
    editing = false;
    _held = null;
    _ensureSelection();
  }

  void _ensureSelection() {
    if (_held == null && all.isNotEmpty && !all.any((r) => r.id == _selected)) {
      _selected = all.first.id;
    }
  }

  void replaceCatalog(List<AiEditTemplate> items) {
    final prior = selected;
    _public = items.where((r) => r.mode == mode).toList();
    if (editing &&
        !prior.custom &&
        !all.any(
          (r) =>
              r.id == prior.id &&
              r.version == prior.version &&
              r.prompt == prior.prompt,
        )) {
      _held = prior;
    }
    _ensureSelection();
  }

  void replaceMine(List<AiEditTemplate> items, List<String> favorites) {
    final prior = selected;
    _mine
      ..clear()
      ..addAll(items.where((r) => r.mode == mode));
    _favorites
      ..clear()
      ..addAll(favorites.toSet());
    if (editing &&
        prior.custom &&
        !_mine.any((r) => r.id == prior.id && r.prompt == prior.prompt)) {
      _held = prior;
    }
    _ensureSelection();
  }

  bool get hasUpdate => _held != null && !_selected.startsWith('friend-');
  void chooseForSession(AiEditTemplate item) {
    _selected = item.id;
    _held = item;
    _drafts.remove(_selected);
  }

  List<AiEditTemplate> get strip => [
    for (final r in ordered)
      if (!r.community || pinned(r) || r.id == _selected)
        (r.id == _selected ? selected : r),
    if (!all.any((r) => r.id == _selected)) selected,
  ];

  bool pinned(AiEditTemplate t) => _favorites.contains(t.id);
  List<AiEditTemplate> get ordered {
    final items = {for (final t in all) t.id: t};
    return [
      for (final id in _favorites)
        if (items.containsKey(id)) items[id]!,
      for (final t in items.values)
        if (!pinned(t) && t.recommended) t,
      for (final t in items.values)
        if (!pinned(t) && !t.recommended) t,
    ];
  }

  AiEditTemplate get selected =>
      _held ??
      all.firstWhere(
        (t) => t.id == _selected,
        orElse: () => all.isNotEmpty ? all.first : aiTemplates[mode]!.first,
      );
  String get prompt => _drafts[_selected] ?? selected.prompt;

  void select(AiEditTemplate item) {
    if (all.any((t) => t.id == item.id)) {
      _selected = item.id;
      _held = null;
    }
  }

  void toggle(AiEditTemplate item) {
    if (!_favorites.remove(item.id)) _favorites.insert(0, item.id);
  }

  static void validatePrompt(String value) {
    if (value.trim().isEmpty || value.length > 500) {
      throw const AppFailure('请输入 1 到 500 个字符的修图要求。');
    }
    if (RegExp(
      r'(sk-[a-z0-9_-]{12,}|bearer\s+\S{8,})',
      caseSensitive: false,
    ).hasMatch(value)) {
      throw const AppFailure('请不要在修图要求中填写密钥。');
    }
  }

  void useOnce(String value) {
    validatePrompt(value);
    _drafts[_selected] = value.trim();
  }

  void save({
    required String name,
    required String prompt,
    AiEditTemplate? updating,
    AiEditTemplate? source,
    String? category,
    List<String>? tags,
    bool selectAfter = true,
  }) {
    name = name.trim();
    validatePrompt(prompt);
    if (name.isEmpty || name.length > 24) {
      throw const AppFailure('请输入 1 到 24 个字符的配方名。');
    }
    validatePrompt(name);
    if ((tags?.length ?? 0) > 3 ||
        (tags ?? []).any((t) => t.runes.length > 24)) {
      throw const AppFailure('标签最多三个，每个不超过 24 字。');
    }
    for (final t in tags ?? const <String>[]) {
      validatePrompt(t);
    }
    if (category != null && category.isNotEmpty) validatePrompt(category);
    if (all.any((item) => item.name == name && item.id != updating?.id)) {
      throw const AppFailure('配方名已存在，请换一个名称。');
    }
    final index = _mine.indexWhere((t) => t.id == updating?.id);
    if (updating != null && index < 0) throw const AppFailure('内置配方只能另存。');
    final base = updating ?? source;
    final t = AiEditTemplate(
      updating?.id ?? 'u${DateTime.now().microsecondsSinceEpoch}',
      name,
      prompt.trim(),
      base?.style ?? selected.style,
      custom: true,
      mode: mode,
      categoryName: category ?? base?.category ?? '',
      tags: tags ?? base?.tags ?? const [],
      originId: base == null
          ? ''
          : (base.custom || base.originId.isNotEmpty)
          ? base.originId
          : base.id,
      originAuthor: base == null
          ? ''
          : (base.custom || base.originId.isNotEmpty)
          ? base.originAuthor
          : base.author,
      originVersion: base == null
          ? 0
          : (base.custom || base.originId.isNotEmpty)
          ? base.originVersion
          : base.version,
    );
    if (index < 0) {
      _mine.add(t);
      _favorites.insert(0, t.id);
    } else {
      _mine[index] = t;
    }
    _drafts.remove(t.id);
    if (selectAfter) {
      _selected = t.id;
      _held = null;
    }
  }

  void importGuest(AiEditTemplate t) {
    if (!t.custom || t.mode != mode || all.any((r) => r.id == t.id)) return;
    var name = t.name, n = 1;
    while (all.any((r) => r.name == name)) {
      name = '${String.fromCharCodes(t.name.runes.take(16))}·本机${n++}';
    }
    _mine.add(AiEditTemplate.parse({...t.toJson(), 'name': name}, mine: true));
  }

  void remove(AiEditTemplate t) {
    if (!t.custom) return;
    final index = ordered.indexWhere((o) => o.id == t.id);
    if (index < 0) return;
    _mine.removeWhere((o) => o.id == t.id);
    _favorites.remove(t.id);
    _drafts.remove(t.id);
    if (t.id == _selected) {
      _held = null;
      final remaining = ordered;
      if (remaining.isEmpty) {
        _selected = aiTemplates[mode]!.first.id;
        return;
      }
      _selected = remaining[index.clamp(0, remaining.length - 1)].id;
    }
  }

  Map<String, dynamic> toJson() => {
    'mine': _mine.map((item) => item.toJson()).toList(),
    'favorites': _favorites,
    'selected': _selected,
  };

  void restore(Object? value) {
    if (value is! Map) return;
    _held = null;
    if (value['mine'] case final List rows) {
      for (final r in rows) {
        if (r is! Map) continue;
        try {
          final entry = AiEditTemplate.parse(
            object(r),
            mine: true,
            fallback: mode,
          );
          if (!all.any((t) => t.id == entry.id)) _mine.add(entry);
        } catch (_) {
          continue;
        }
      }
    }
    final ids = all.map((t) => t.id).toSet();
    if (value['favorites'] case final List list) {
      _favorites
        ..clear()
        ..addAll(list.whereType<String>().where(ids.contains).toSet());
    }
    if (ids.contains(value['selected'])) {
      _selected = value['selected'] as String;
    }
  }
}

class AiTemplateLibrary {
  AiTemplateLibrary(String owner)
    : _key = 'editor.ai.templates.v1.${jsonEncode(owner)}';
  final String _key;
  final shelves = {
    for (final mode in AiEditMode.values) mode: AiTemplateShelf(mode),
  };

  Future<void> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return;
    final data = jsonDecode(raw);
    if (data is! Map) return;
    for (final entry in shelves.entries) {
      entry.value.restore(data[entry.key.name]);
    }
  }

  Future<void> persist() async {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(
      _key,
      jsonEncode({
        for (final entry in shelves.entries)
          entry.key.name: entry.value.toJson(),
      }),
    );
    if (!ok) throw const AppFailure('未能保存配方，请重试。');
  }
}
