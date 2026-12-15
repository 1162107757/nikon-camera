import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'ai_recipe_feed.dart' show pickAiRecipePhoto;
import 'ai_recipe_store.dart';
import 'ai_retouch_templates.dart';
import 'domain.dart';

String _problem(Object e) => e is AppFailure ? e.message : '操作未完成，请检查网络后重试。';
void _note(BuildContext c, String message) {
  if (!c.mounted) return;
  ScaffoldMessenger.of(c)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String body,
  String ok,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(ok),
          ),
        ],
      ),
    ) ??
    false;

Future<void> _guestImport(BuildContext context, AiRecipeStore store) async {
  try {
    store.check(login: true);
    final guest = AiTemplateLibrary('');
    await guest.load();
    store.check(login: true);
    final mine = store.mine.map((r) => r.id).toSet();
    final rows = guest.shelves.values
        .expand((s) => s.mine)
        .where((r) => !mine.contains(r.id))
        .toList();
    if (!context.mounted) return;
    final chosen = <AiEditTemplate>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('选择本机游客配方'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (rows.isEmpty)
                const Text('没有待加入的游客配方。')
              else
                Text(
                  store.enabled
                      ? '仅勾选的配方会加入当前账号并同步。'
                      : '仅勾选的配方会加入当前账号。开启同步后才会上传。',
                ),
              for (final r in rows)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: chosen.contains(r),
                  onChanged: (v) => set(() {
                    if (v == true) {
                      chosen.add(r);
                    } else {
                      chosen.remove(r);
                    }
                  }),
                  title: Text(r.name),
                  subtitle: Text(r.mode.label),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('关闭'),
            ),
            if (rows.isNotEmpty)
              FilledButton(
                onPressed: chosen.isEmpty ? null : () => Navigator.pop(c, true),
                child: const Text('加入我的配方'),
              ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    store.check(login: true);
    for (final r in chosen) {
      store.library.shelves[r.mode]!.importGuest(r);
    }
    await store.persist();
    if (context.mounted) _note(context, '已加入 ${chosen.length} 份配方。');
  } catch (e) {
    if (context.mounted) _note(context, _problem(e));
  }
}

Future<void> showAiSync(BuildContext context, AiRecipeStore store) async {
  if (store.owner.isEmpty) {
    _note(context, '请登录后再开启同步。游客配方仅留在本机。');
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (c) => ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final conflict = store.conflict;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('个人配方同步'),
                  value: store.enabled,
                  onChanged: store.syncing
                      ? null
                      : (value) async {
                          if (await _confirm(
                            context,
                            value ? '开启个人配方同步？' : '关闭这台设备的同步？',
                            value
                                ? '将本账号的 ${store.mine.length} 份个人配方和常用顺序与云端合并，仅本人可见。不会自动分享或投稿。'
                                : '本机和云端副本都将保留。',
                            value ? '开启同步' : '关闭同步',
                          )) {
                            try {
                              await store.setSync(value);
                            } catch (e) {
                              if (context.mounted) _note(context, _problem(e));
                            }
                          }
                        },
                ),
                const Text(
                  '同步已保存的修图要求、分类、标签和常用顺序。照片、临时修改、API 地址、Key、模型和账单设置均不上传。',
                ),
                TextButton(
                  onPressed: store.syncing
                      ? null
                      : () => _guestImport(context, store),
                  child: const Text('从本机选择游客配方'),
                ),
                if (store.syncing) const LinearProgressIndicator(),
                if (store.syncError.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(store.syncError),
                  ),
                if (conflict != null) ...[
                  Text('本机 · ${conflict.device?.prompt ?? "已删除"}'),
                  Text('云端 · ${conflict.cloud?.prompt ?? "已删除"}'),
                  Wrap(
                    children: [
                      for (final pair in [
                        (AiConflictChoice.device, '用本机'),
                        (AiConflictChoice.cloud, '用云端'),
                        (AiConflictChoice.both, '保留双方'),
                      ])
                        TextButton(
                          onPressed: () => store.sync(choice: pair.$1),
                          child: Text(pair.$2),
                        ),
                    ],
                  ),
                ],
                if (store.enabled)
                  FilledButton(
                    onPressed: store.syncing ? null : () => store.sync(),
                    child: const Text('立即同步'),
                  ),
                TextButton(
                  onPressed: store.syncing
                      ? null
                      : () async {
                          if (await _confirm(
                            context,
                            '清除云端配方？',
                            '将关闭本机同步并删除本账号的云端配方和常用顺序。本机副本、社区投稿和好友分享仍保留。',
                            '确认清除',
                          )) {
                            try {
                              await store.clearCloud();
                              if (context.mounted) _note(context, '已清除云端配方。');
                            } catch (e) {
                              if (context.mounted) _note(context, _problem(e));
                            }
                          }
                        },
                  child: const Text('清除云端配方'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

String _info(AiEditTemplate r) => [
  r.mode.label,
  if (r.category.isNotEmpty) r.category,
  ...r.tags,
  if (r.originAuthor.isNotEmpty)
    '原作 ${r.originAuthor} · 第 ${r.originVersion} 版'
  else if (!r.custom && r.author.isNotEmpty)
    '${r.author} · 第 ${r.version} 版',
].join(' · ');

Future<void> shareAiRecipe(
  BuildContext context,
  AppState state,
  AiEditTemplate recipe,
) async {
  final store = AiRecipeStore.of(state);
  try {
    store.check(login: true);
    final link = await showDialog<Json>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _FriendShare(store, recipe),
    );
    if (context.mounted && link != null && store.active) {
      await _showLink(context, link);
    }
  } catch (e) {
    if (context.mounted) _note(context, _problem(e));
  }
}

class _FriendShare extends StatefulWidget {
  const _FriendShare(this.store, this.recipe);
  final AiRecipeStore store;
  final AiEditTemplate recipe;

  @override
  State<_FriendShare> createState() => _FriendShareState();
}

class _FriendShareState extends State<_FriendShare> {
  Uint8List? sample;
  bool choosing = false, sending = false, consent = false;
  String? error;
  AiRecipeStore get store => widget.store;
  bool get busy => choosing || sending;
  bool get active =>
      store.active && store.state.session['logoutPending'] != true;

  Future<void> pick() async {
    if (busy || !active) return;
    setState(() {
      choosing = true;
      error = null;
    });
    try {
      final photo = await pickAiRecipePhoto(
        context,
        store.state,
        title: '选择效果样例图',
      );
      if (!mounted || !active || photo == null) return;
      consent = false;
      sample = null;
      final bytes = await _renderSample(store, photo, true);
      if (mounted && active) sample = bytes;
    } catch (e) {
      error = _problem(e);
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<void> send() async {
    final bytes = sample;
    if (busy || !consent || bytes == null || !active) return;
    setState(() {
      sending = true;
      error = null;
    });
    try {
      // Older servers accept text-only shares and silently ignore extra
      // fields. Check support without disclosing the photo or the recipe.
      final support = await store.read('/share-capabilities', login: false);
      if (!mounted || !active) return;
      if (support['sampleRequired'] != true) {
        throw const AppFailure('服务暂不支持带图分享，未上传样例图。');
      }
      final link = await store.write('/shares', {
        'recipe': widget.recipe.toJson(),
        'afterBase64': base64Encode(bytes),
        'consent': true,
      });
      if (link['hasSample'] != true) {
        throw const AppFailure('未能确认样例图上传结果，请检查好友分享管理。');
      }
      if (mounted && active) Navigator.pop(context, link);
    } catch (e) {
      error = _problem(e);
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store.state,
    builder: (context, _) {
      if (!active) {
        return AlertDialog(
          content: const Text('账号已改变，请重新打开分享。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        );
      }
      final recipe = widget.recipe;
      final bytes = sample;
      return PopScope(
        canPop: !sending,
        child: AlertDialog(
          scrollable: true,
          title: Text('分享「${recipe.name}」'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _info(recipe),
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 8),
              Text(recipe.prompt),
              const SizedBox(height: 14),
              Text('效果样例图（必选）', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              if (bytes != null)
                _SamplePreview(bytes, key: const Key('ai-share-sample')),
              OutlinedButton.icon(
                key: const Key('ai-share-pick-sample'),
                onPressed: busy ? null : pick,
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: Text(bytes == null ? '选择样例图' : '更换样例图'),
              ),
              if (busy) const LinearProgressIndicator(),
              const SizedBox(height: 8),
              const Text('确认后只上传配方和去除元数据的样例图。持码人可查看和转发，7 天有效，不发布到社区。'),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: consent,
                onChanged: busy || bytes == null
                    ? null
                    : (v) => setState(() => consent = v == true),
                title: const Text('我有权分享此配方及图中内容'),
              ),
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: sending ? null : () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: busy || bytes == null || !consent ? null : send,
              child: const Text('生成链接和配方码'),
            ),
          ],
        ),
      );
    },
  );
}

class _SamplePreview extends StatelessWidget {
  const _SamplePreview(this.bytes, {super.key});
  final Uint8List bytes;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.memory(
        bytes,
        height: 158,
        fit: BoxFit.contain,
        semanticLabel: '效果样例图',
        errorBuilder: (_, _, _) => const Text('无法显示样例图'),
      ),
    ),
  );
}

Future<void> _showLink(BuildContext context, Json link) async {
  final message =
      'Huevia · ${link["name"]}\n${link["url"]}\n配方码 ${link["code"]}\n在「AI 修图 → 全部配方」输入配方码。';
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('分享给朋友'),
      scrollable: true,
      content: SelectableText(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('完成')),
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: message));
            if (c.mounted) {
              Navigator.pop(c);
              _note(context, '链接和配方码已复制。');
            }
          },
          child: const Text('复制'),
        ),
        FilledButton(
          onPressed: () async {
            final box = c.findRenderObject() as RenderBox?;
            try {
              await SharePlus.instance.share(
                ShareParams(
                  text: message,
                  sharePositionOrigin: box == null
                      ? null
                      : box.localToGlobal(Offset.zero) & box.size,
                ),
              );
            } catch (_) {
              if (c.mounted) _note(c, '未能打开分享面板，可复制后发送。');
            }
          },
          child: const Text('系统分享'),
        ),
      ],
    ),
  );
}

Future<void> manageAiShares(BuildContext context, AiRecipeStore store) async {
  try {
    final data = await store.read('/shares');
    if (!context.mounted) return;
    final links = (data['items'] as List).map(object).toList();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(14),
            children: [
              const ListTile(
                title: Text('好友分享管理'),
                subtitle: Text('撤销后链接和配方码同时失效。已领取的副本和社区作品不受影响。'),
              ),
              if (links.isEmpty) const ListTile(title: Text('暂无有效分享')),
              for (final link in links)
                ListTile(
                  title: Text('${link["name"]}'),
                  subtitle: Text('${link["code"]}\n${_expiry(link)} 到期'),
                  onTap: () => _showLink(c, link),
                  trailing: TextButton(
                    onPressed: () async {
                      if (!await _confirm(
                        c,
                        '撤销好友分享？',
                        '「${link["name"]}」将无法再通过此码领取。',
                        '撤销分享',
                      )) {
                        return;
                      }
                      try {
                        await store.write(
                          '/shares/${link["code"]}',
                          {},
                          method: 'DELETE',
                        );
                        if (c.mounted) set(() => links.remove(link));
                      } catch (e) {
                        if (c.mounted) _note(c, _problem(e));
                      }
                    },
                    child: const Text('撤销'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) _note(context, _problem(e));
  }
}

String _expiry(Json link) =>
    DateTime.tryParse('${link["expiresAt"]}')
        ?.toLocal()
        .toString()
        .split('.')
        .first ??
    '7 天后';
String aiShareCode(String value) {
  final match = RegExp(r'\bHV-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}\b')
      .firstMatch(value.toUpperCase());
  if (match == null) throw const AppFailure('请填写完整的好友配方码或链接。');
  return match[0]!;
}

Future<AiEditTemplate?> receiveAiRecipe(
  BuildContext context,
  AppState state,
) async {
  final store = AiRecipeStore.of(state);
  String input = '', error = '';
  bool busy = false;
  AiEditTemplate? pending;
  Uint8List? sample;
  return showDialog<AiEditTemplate>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final item = pending;
        return AlertDialog(
          scrollable: true,
          title: Text(item?.name ?? '输入配方码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item == null)
                TextField(
                  autofocus: true,
                  decoration: const InputDecoration(hintText: '粘贴链接或 HV- 配方码'),
                  onChanged: (v) => input = v,
                )
              else ...[
                Text(_info(item)),
                const SizedBox(height: 12),
                if (sample != null)
                  _SamplePreview(sample!, key: const Key('ai-received-sample')),
                Text(item.prompt),
                const SizedBox(height: 12),
                const Text('选用后可修改，确认前不会发送照片或调用 AI。'),
              ],
              if (busy) const LinearProgressIndicator(),
              if (error.isNotEmpty) Text(error),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            if (item == null)
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        set(() {
                          busy = true;
                          error = '';
                        });
                        try {
                          final code = aiShareCode(input);
                          await store.load();
                          final payload = await store.read(
                            '/shares/$code',
                            login: false,
                          );
                          final raw = object(payload['recipe']);
                          final encoded = payload['afterBase64'];
                          if (encoded != null) {
                            if (encoded is! String ||
                                encoded.length > 1398104) {
                              throw const AppFailure('分享样例图无效。');
                            }
                            sample = aiSampleJpeg(base64Decode(encoded));
                          } else {
                            sample = null; // Text-only codes issued before sample support.
                          }
                          pending = AiEditTemplate.parse({
                            ...raw,
                            'id': payload['snapshotId'],
                            'author': raw['originAuthor'] ?? '朋友分享',
                            'source': 'community',
                          });
                        } catch (e) {
                          error = _problem(e);
                        }
                        if (c.mounted) set(() => busy = false);
                      },
                child: const Text('查看配方'),
              )
            else ...[
              TextButton(
                onPressed: busy || store.saved(item)
                    ? null
                    : () async {
                        set(() => busy = true);
                        try {
                          await store.saveCopy(item);
                          if (c.mounted) _note(c, '已存入我的配方。');
                        } catch (e) {
                          error = _problem(e);
                        }
                        if (c.mounted) set(() => busy = false);
                      },
                child: Text(store.saved(item) ? '已保存' : '存为我的配方'),
              ),
              FilledButton(
                onPressed: !store.active ? null : () => Navigator.pop(c, item),
                child: const Text('用这份配方'),
              ),
            ],
          ],
        );
      },
    ),
  );
}

// Only accept app-rendered previews. Remove APP and comment blocks before
// showing the exact bytes the user will be asked to publish.
Uint8List aiSampleJpeg(Uint8List bytes) {
  const invalid = AppFailure('样片不是有效的 JPEG，请重新选择。');
  if (bytes.length < 12 ||
      bytes[0] != 255 ||
      bytes[1] != 216 ||
      bytes[bytes.length - 2] != 255 ||
      bytes.last != 217) {
    throw invalid;
  }
  final output = BytesBuilder(copy: false)..add([255, 216]);
  int pos = 2;
  while (pos + 4 < bytes.length) {
    final start = pos;
    if (bytes[pos++] != 255) throw invalid;
    final marker = bytes[pos++];
    final length = bytes[pos] * 256 + bytes[pos + 1];
    if (length < 2 || pos + length > bytes.length - 2) throw invalid;
    if (marker == 218) {
      output.add(Uint8List.sublistView(bytes, start));
      if (output.length > 1048576) throw const AppFailure('样片过大，请换一张照片。');
      return output.takeBytes();
    }
    pos += length;
    if ((marker < 224 || marker > 239) && marker != 254) {
      output.add(Uint8List.sublistView(bytes, start, pos));
    }
  }
  throw invalid;
}

Future<Uint8List> _renderSample(
  AiRecipeStore store,
  Photo photo,
  bool after,
) async {
  store.check(login: true);
  final core = store.state.core;
  // The album keeps AI replacements in the original slot. Use that slot's
  // current version for the effect sample, and the source for the before shot.
  final selected = after
      ? store.state.activeAiResult(photo, store.owner) ?? photo
      : photo;
  final args = <String, dynamic>{'path': selected.path, 'owner': store.owner};
  final draft = after ? await core.call('draft.load', args) : null;
  store.check(login: true);
  final useDraft = draft?['recipe'] is Map;
  final rendered = await core.call(
    useDraft ? 'media.reviewPreview' : 'media.originalPreview',
    {...args, 'maxEdge': 896, if (useDraft) 'recipe': draft!['recipe']},
  );
  final path = rendered['path'] as String;
  if (!p.isAbsolute(core.root) ||
      !p.isWithin(p.join(core.root, 'previews'), path) ||
      await FileSystemEntity.isLink(path)) {
    throw const AppFailure('样片预览位置无效。');
  }
  final file = File(path);
  try {
    store.check(login: true);
    if (await file.length() > 4 << 20) throw const AppFailure('样片过大。');
    return aiSampleJpeg(await file.readAsBytes());
  } finally {
    try {
      await file.delete();
    } on FileSystemException {
      /* Cache can also be cleaned by the host. */
    }
  }
}

Future<void> showAiSubmissions(
  BuildContext context,
  AppState state, {
  AiEditTemplate? recipe,
}) async {
  final store = AiRecipeStore.of(state);
  try {
    store.check(login: true);
    await store.load();
    if (!context.mounted) return;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => _Submissions(store: store, initial: recipe),
      ),
    );
  } catch (e) {
    if (context.mounted) _note(context, _problem(e));
  }
}

class _Submissions extends StatefulWidget {
  const _Submissions({required this.store, this.initial});
  final AiRecipeStore store;
  final AiEditTemplate? initial;
  @override
  State<_Submissions> createState() => _SubmissionState();
}

class _SubmissionState extends State<_Submissions> {
  AiRecipeStore get store => widget.store;
  AiEditTemplate? selected;
  final samples = <Uint8List?>[null, null];
  List<Json> records = [];
  bool preview = false, consent = false, busy = false, loaded = false;
  String error = '', category = '';
  final description = TextEditingController();
  @override
  void initState() {
    super.initState();
    store.state.addListener(ownerChanged);
    choose(widget.initial ?? store.mine.firstOrNull);
    load();
  }

  @override
  void dispose() {
    store.state.removeListener(ownerChanged);
    description.dispose();
    super.dispose();
  }

  void ownerChanged() {
    if (!store.active && mounted) Navigator.maybePop(context);
  }

  void choose(AiEditTemplate? r) {
    selected = r;
    preview = consent = false;
    samples[0] = samples[1] = null;
    category = store.categories.contains(r?.category) ? r!.category : '';
    description.clear();
    error = '';
  }

  Json? submission(AiEditTemplate r) =>
      records.where((v) => v['recipeId'] == r.id).firstOrNull;
  Future<void> run(Future<void> Function() fn) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      store.check(login: true);
      await fn();
    } catch (e) {
      error = _problem(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> fetch() async {
    final rows = await store.read('/submissions');
    records = (rows['items'] as List).map(object).toList();
    loaded = true;
  }

  Future<void> load() => run(fetch);
  Future<void> sample(int i) => run(() async {
    final photo = await pickAiRecipePhoto(
      context,
      store.state,
      title: i == 0 ? '选择原图' : '选择效果图',
    );
    if (!mounted || photo == null) return;
    samples[i] = await _renderSample(store, photo, i == 1);
    consent = false;
  });
  Future<void> withdraw(Json row) async {
    if (!await _confirm(
      context,
      '撤下「${row["name"]}」？',
      '社区展示和待审版本都将撤下。已保存的个人副本和好友分享不受影响。',
      '确认撤下',
    )) {
      return;
    }
    if (!mounted) return;
    await run(() async {
      await store.write(
        '/submissions/${row["id"]}?expectedRevision=${row["revision"]}',
        {},
        method: 'DELETE',
      );
      await fetch();
      await store.refresh();
    });
  }

  Future<void> submit(AiEditTemplate item) => run(() async {
    if (!consent || !preview || !loaded) return;
    final row = submission(item);
    await store.write('/submissions', {
      'recipe': {
        ...item.toJson(),
        'category': category,
        'description': description.text.trim(),
      },
      'beforeBase64': base64Encode(samples[0]!),
      'afterBase64': base64Encode(samples[1]!),
      'consent': true,
      if (row != null) ...{
        'submissionId': row['id'],
        'expectedRevision': row['revision'],
      },
    });
    if (!mounted) return;
    choose(null);
    loaded = false;
    _note(context, '已提交审核，通过后将在「预设 → AI 配方」展示。');
    await fetch();
  });
  String status(Json v) =>
      const {
        'pending': '待审核',
        'published': '已发布',
        'rejected': '已退回',
        'withdrawn': '已撤下',
      }[v['status']] ??
      '处理中';
  @override
  Widget build(BuildContext context) {
    final item = selected, me = store.state.session['user'];
    final author = me?['nickname'] ?? me?['username'] ?? '账号昵称';
    final mine = store.mine;
    final previous = item == null ? null : submission(item);
    final ready =
        loaded &&
        category.isNotEmpty &&
        samples.every((v) => v != null) &&
        previous?['status'] != 'pending';
    return Scaffold(
      appBar: AppBar(
        title: Text(preview ? '预览公开内容' : '发布到社区'),
        leading: BackButton(
          onPressed: () => preview
              ? setState(() {
                  preview = consent = false;
                })
              : Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (error.isNotEmpty) ...[
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              if (!loaded)
                TextButton(onPressed: load, child: const Text('重新加载')),
            ],
            if (!preview) ...[
              if (mine.isEmpty)
                const Text('在「调节 → AI 修图」点编辑，存为我的配方后即可投稿。')
              else
                DropdownButtonFormField<String>(
                  key: ValueKey(item?.id),
                  isExpanded: true,
                  initialValue: mine.any((r) => r.id == item?.id)
                      ? item?.id
                      : null,
                  decoration: const InputDecoration(labelText: '选择我的配方'),
                  items: [
                    for (final r in mine)
                      DropdownMenuItem(
                        value: r.id,
                        child: Text(r.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (id) => setState(
                          () => choose(mine.firstWhere((r) => r.id == id)),
                        ),
                ),
            ],
            if (item != null) ...[
              const SizedBox(height: 16),
              Text(item.name, style: Theme.of(context).textTheme.titleLarge),
              Text(
                '$author · ${item.mode.label}${preview ? " · $category" : ""}',
              ),
              if (item.originAuthor.isNotEmpty)
                Text('原作 · ${item.originAuthor} · 第 ${item.originVersion} 版'),
              if (item.tags.isNotEmpty) Text(item.tags.join(' · ')),
              if (!preview) ...[
                DropdownButtonFormField<String>(
                  key: ValueKey('cat-${item.id}'),
                  isExpanded: true,
                  initialValue: category.isEmpty ? null : category,
                  decoration: const InputDecoration(labelText: '主分类（必选）'),
                  items: [
                    for (final label in store.categories)
                      DropdownMenuItem(value: label, child: Text(label)),
                  ],
                  onChanged: busy
                      ? null
                      : (v) => setState(() => category = v ?? ''),
                ),
                TextField(
                  controller: description,
                  enabled: !busy,
                  maxLength: 500,
                  decoration: const InputDecoration(labelText: '简介（可选）'),
                ),
              ] else if (description.text.trim().isNotEmpty)
                Text(description.text.trim()),
              const SizedBox(height: 12),
              Text('公开的修图要求', style: Theme.of(context).textTheme.titleSmall),
              SelectableText(item.prompt),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final i in [0, 1])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Column(
                          children: [
                            AspectRatio(
                              aspectRatio: 1.2,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: busy || preview
                                    ? null
                                    : () => sample(i),
                                child: samples[i] == null
                                    ? const Icon(
                                        Icons.add_photo_alternate_outlined,
                                      )
                                    : Image.memory(
                                        samples[i]!,
                                        fit: BoxFit.contain,
                                      ),
                              ),
                            ),
                            Text(i == 0 ? '原图' : '效果图 · 列表封面'),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (!preview)
                const Text(
                  '原图和效果图均为必选。请选择同一张照片的修图前后样例，效果图可使用已替换的 AI 成片或已保存的调色草稿。',
                ),
              const Text(
                '只会提交上面的配方、署名和两张去除元数据的样片。画面中的人脸和文字仍可见。不会上传 API Key 或开启个人同步。',
              ),
              if (previous != null)
                Text(
                  '上次投稿 · ${status(previous)}${previous["status"] == "published" ? "，新版通过审核前保留上一版。" : ""}',
                ),
              if (preview) ...[
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: consent,
                  onChanged: busy
                      ? null
                      : (v) => setState(() => consent = v == true),
                  title: const Text('我有权公开此配方和两张样片，同意审核通过后展示全文，并允许其他人保存使用。'),
                ),
                FilledButton(
                  onPressed: busy || !consent ? null : () => submit(item),
                  child: const Text('确认提交审核'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          preview = consent = false;
                        }),
                  child: const Text('返回修改'),
                ),
              ] else
                FilledButton(
                  onPressed: busy || !ready
                      ? null
                      : () => setState(() => preview = true),
                  child: const Text('预览公开内容'),
                ),
            ],
            if (!preview) ...[
              const Divider(height: 32),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '我的投稿',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新投稿状态',
                    onPressed: busy ? null : load,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (loaded && records.isEmpty) const Text('还没有投稿。'),
              for (final row in records)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${row["name"]} · ${status(row)}'),
                  subtitle: Text(
                    [
                      '第 ${row["version"] ?? row["revision"]} 版',
                      if ((row['reason'] ?? '') != '') row['reason'],
                    ].join(' · '),
                  ),
                  onTap: busy
                      ? null
                      : () {
                          final r = mine
                              .where((r) => r.id == row['recipeId'])
                              .firstOrNull;
                          if (r != null) setState(() => choose(r));
                        },
                  trailing: row['status'] == 'withdrawn'
                      ? null
                      : TextButton(
                          onPressed: busy ? null : () => withdraw(row),
                          child: const Text('撤下'),
                        ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
