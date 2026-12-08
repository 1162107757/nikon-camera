import 'dart:async';

import 'package:flutter/material.dart';

import 'domain.dart';
import 'editor.dart';
import 'photo_grid.dart';
import 'widgets.dart';
import 'workflow_archive.dart';

class MatchHistoryPage extends StatefulWidget {
  const MatchHistoryPage({super.key, required this.state});
  final AppState state;
  @override
  State<MatchHistoryPage> createState() => _MatchHistoryPageState();
}

class _MatchHistoryPageState extends State<MatchHistoryPage> {
  late final history = MatchHistory(widget.state);
  List<Json> records = [];
  bool busy = false;
  String? message;
  @override
  void initState() {
    super.initState();
    widget.state.addListener(checkAccount);
    unawaited(load());
  }

  void checkAccount() {
    if (mounted && !history.archive.store.current) setState(() => records = []);
  }

  Future<void> load() async {
    try {
      final value = await history.archive.list();
      if (mounted) setState(() => records = value);
    } catch (e) {
      if (mounted) setState(() => message = '$e');
    }
  }

  Future<void> undo(Json record) async {
    if (busy || !history.archive.store.current) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('撤销这次整组同色？'),
        content: const Text('仅恢复仍保持这次同色结果的照片，后续已修改或已删除的照片会跳过。原片和已导出的成片会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('撤销调色'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted || !history.archive.store.current) return;
    setState(() => busy = true);
    try {
      final count = await history.undo(record['id'] as String);
      if (mounted) {
        setState(() => message = '已恢复 $count 张；已撤销、后续修改和原片变化的照片已跳过。');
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
    appBar: AppBar(title: const Text('同色记录')),
    body: SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('记录保存在当前账号，退出页面后仍可查看和撤销。点击照片可继续编辑或导出。'),
          ),
          if (message != null)
            Padding(padding: const EdgeInsets.all(12), child: Text(message!)),
          if (busy) const LinearProgressIndicator(),
          Expanded(
            child: records.isEmpty
                ? const Center(child: Text('暂无同色记录'))
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: records.length,
                    itemBuilder: (_, index) {
                      final record = records[index],
                          photos = (record['photos'] as List? ?? [])
                              .map(object)
                              .toList();
                      final date = DateTime.fromMillisecondsSinceEpoch(
                        (record['created'] as num).toInt(),
                      ).toLocal();
                      return Card(
                        child: ExpansionTile(
                          title: Text(
                            '${record['reference'] ?? '整组同色'} · ${photos.length} 张',
                          ),
                          subtitle: Text('$date'.split('.').first),
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final row in photos)
                                  SizedBox(
                                    width: 96,
                                    child: Column(
                                      children: [
                                        AspectRatio(
                                          aspectRatio: 1,
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
                                            child: InkWell(
                                              onTap:
                                                  busy ||
                                                      !history
                                                          .archive
                                                          .store
                                                          .current
                                                  ? null
                                                  : () async {
                                                      final photo = widget
                                                          .state
                                                          .photos
                                                          .where(
                                                            (p) =>
                                                                p.path ==
                                                                row['path'],
                                                          )
                                                          .firstOrNull;
                                                      if (photo == null) {
                                                        setState(
                                                          () => message =
                                                              '照片已不在应用相册中。',
                                                        );
                                                        return;
                                                      }
                                                      await hueRootPage<void>(
                                                        context,
                                                        MaterialPageRoute(
                                                          builder: (_) =>
                                                              EditorPage(
                                                                state: widget
                                                                    .state,
                                                                photo: photo,
                                                              ),
                                                        ),
                                                      );
                                                      await load();
                                                    },
                                              child: albumSelectionThumbnail(
                                                widget.state.core,
                                                {
                                                  'id': row['path'],
                                                  'raw': '${row['path']}'
                                                      .toLowerCase()
                                                      .endsWith('.nef'),
                                                },
                                                phone: false,
                                                state: widget.state,
                                              ),
                                            ),
                                          ),
                                        ),
                                        Text(
                                          row['undone'] == true
                                              ? '已撤销'
                                              : '${row['name']}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            TextButton(
                              onPressed:
                                  busy ||
                                      !history.archive.store.current ||
                                      photos.every((p) => p['undone'] == true)
                                  ? null
                                  : () => undo(record),
                              child: const Text('撤销这次同色'),
                            ),
                            TextButton(
                              onPressed: busy || !history.archive.store.current
                                  ? null
                                  : () async {
                                      final yes = await showDialog<bool>(
                                        context: context,
                                        builder: (dialog) => AlertDialog(
                                          title: const Text('清理这条同色记录？'),
                                          content: const Text(
                                            '照片和当前调色会保留；清理后将无法从这条记录撤销。',
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(dialog, false),
                                              child: const Text('取消'),
                                            ),
                                            FilledButton(
                                              onPressed: () =>
                                                  Navigator.pop(dialog, true),
                                              child: const Text('清理记录'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (yes != true ||
                                          !mounted ||
                                          !history.archive.store.current) {
                                        return;
                                      }
                                      setState(() => busy = true);
                                      try {
                                        await history.archive.remove(
                                          record['id'] as String,
                                        );
                                        await load();
                                      } catch (e) {
                                        if (mounted) {
                                          setState(() => message = '$e');
                                        }
                                      } finally {
                                        if (mounted) {
                                          setState(() => busy = false);
                                        }
                                      }
                                    },
                              child: const Text('清理此记录'),
                            ),
                          ],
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
