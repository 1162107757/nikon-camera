import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'domain.dart';
import 'recipe_card_library.dart';

class RecipeCardsPage extends StatefulWidget {
  const RecipeCardsPage({super.key, required this.state, this.choose = false});
  final AppState state;
  final bool choose;
  @override
  State<RecipeCardsPage> createState() => _RecipeCardsPageState();
}

class _RecipeCardsPageState extends State<RecipeCardsPage> {
  late final library = RecipeCardLibrary(widget.state);
  List<Json> rows = [];
  bool busy = false;
  String? message;
  @override
  void initState() {
    super.initState();
    widget.state.addListener(checkAccount);
    unawaited(load());
  }

  void checkAccount() {
    if (mounted && !library.archive.store.current) setState(() => rows = []);
  }

  Future<void> load() async {
    try {
      final value = await library.archive.list();
      if (mounted) setState(() => rows = value);
    } catch (e) {
      if (mounted) setState(() => message = '$e');
    }
  }

  Future<void> action(Json row, String value) async {
    if (busy || !library.archive.store.current) return;
    final id = row['id'] as String;
    if (value == 'use') {
      Navigator.pop(context, library.bundle(id).path);
      return;
    }
    setState(() => busy = true);
    try {
      if (value == 'share') {
        final box = context.findRenderObject() as RenderBox?;
        final result = await SharePlus.instance.share(
          ShareParams(
            files: [
              XFile(library.image(id).path),
              XFile(library.bundle(id).path),
            ],
            text: '${row['name']} · Huevia 调色配方',
            sharePositionOrigin: box == null
                ? null
                : box.localToGlobal(Offset.zero) & box.size,
          ),
        );
        if (mounted) {
          setState(
            () => message = result.status == ShareResultStatus.success
                ? '已交给所选应用，配方卡仍保存在这里。'
                : '配方卡已保存在这里，可随时再次分享。',
          );
        }
      } else if (value == 'rename') {
        final text = TextEditingController(
          text: row['name'] as String? ?? '调色配方',
        );
        final name = await showDialog<String>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('修改列表名称'),
            content: TextField(
              controller: text,
              maxLength: 40,
              autofocus: true,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, text.text),
                child: const Text('保存'),
              ),
            ],
          ),
        );
        // Dialog route finishes its exit animation before disposing its text field.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        text.dispose();
        if (name != null) await library.rename(id, name);
      } else if (value == 'delete') {
        final yes = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('删除这张配方卡？'),
            content: const Text(
              '仅删除 Huevia 配方卡记录与配方包。源照片、已保存到手机相册的卡片和已应用的调色会保留。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('删除配方卡'),
              ),
            ],
          ),
        );
        if (yes == true) await library.remove(id);
      }
      await load();
    } catch (e) {
      if (mounted) setState(() => message = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(checkAccount);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('我的配方卡')),
    body: SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('生成的卡片自动保存在当前账号，可再次套用、导出或分享。分享时附带配方包，避免聊天软件压缩图片后丢失配方。'),
          ),
          if (message != null)
            Padding(padding: const EdgeInsets.all(12), child: Text(message!)),
          if (!library.archive.store.current) const Text('账号已改变，请重新进入此页面。'),
          if (busy) const LinearProgressIndicator(),
          Expanded(
            child: rows.isEmpty
                ? const Center(child: Text('暂无配方卡，请在照片编辑中生成。'))
                : ListView.builder(
                    itemCount: rows.length,
                    padding: const EdgeInsets.all(16),
                    itemBuilder: (_, i) {
                      final row = rows[i], id = row['id'] as String;
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              Text(
                                '${row['name']}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(
                                '${DateTime.fromMillisecondsSinceEpoch((row['created'] as num).toInt()).toLocal()}'
                                    .split('.')
                                    .first,
                              ),
                              SizedBox(
                                height: 250,
                                child: Image.file(
                                  File(library.image(id).path),
                                  fit: BoxFit.contain,
                                  errorBuilder: (_, _, _) => const Center(
                                    child: Text('卡片文件已丢失，仍可尝试使用配方包。'),
                                  ),
                                ),
                              ),
                              Wrap(
                                spacing: 8,
                                children: [
                                  if (widget.choose)
                                    FilledButton(
                                      onPressed:
                                          busy || !library.archive.store.current
                                          ? null
                                          : () => action(row, 'use'),
                                      child: const Text('在当前照片预览'),
                                    ),
                                  for (final item in [
                                    ('share', '导出／分享'),
                                    ('rename', '改名'),
                                    ('delete', '删除'),
                                  ])
                                    TextButton(
                                      onPressed:
                                          busy || !library.archive.store.current
                                          ? null
                                          : () => action(row, item.$1),
                                      child: Text(item.$2),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
}
