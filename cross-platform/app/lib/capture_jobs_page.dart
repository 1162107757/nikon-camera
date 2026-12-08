import 'dart:async';

import 'package:flutter/material.dart';

import 'capture_plans.dart';
import 'creative_workflows.dart';
import 'domain.dart';
import 'editor.dart';
import 'photo_grid.dart';
import 'widgets.dart';

class CaptureJobsPage extends StatefulWidget {
  const CaptureJobsPage({super.key, required this.state});
  final AppState state;
  @override
  State<CaptureJobsPage> createState() => _CaptureJobsPageState();
}

class _CaptureJobsPageState extends State<CaptureJobsPage> {
  late final store = CreativeStore(widget.state);
  List<MapEntry<String, dynamic>> rows = [];
  Timer? timer;
  bool loading = false, busy = false;
  String? message;
  @override
  void initState() {
    super.initState();
    widget.state.addListener(checkAccount);
    unawaited(load());
    timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(load()),
    );
  }

  void checkAccount() {
    if (mounted && !store.current) setState(() => rows = []);
  }

  Future<void> load() async {
    if (loading || !store.current) return;
    loading = true;
    try {
      final jobs = object((await store.read())['captureJobs'] ?? {}).entries
          .toList();
      jobs.sort(
        (a, b) => ((b.value is Map ? b.value['created'] as num? : null) ?? 0)
            .compareTo(
              (a.value is Map ? a.value['created'] as num? : null) ?? 0,
            ),
      );
      if (mounted) setState(() => rows = jobs);
    } catch (e) {
      if (mounted) setState(() => message = '$e');
    } finally {
      loading = false;
    }
  }

  Future<void> change(String key, bool retry) async {
    if (busy || !store.current) return;
    if (!retry) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('停止这张照片的出片？'),
          content: const Text('原片、已生成的照片和相机连接会保留。之后可单独重试此任务。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('返回'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('停止出片'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted || !store.current) return;
    }
    setState(() => busy = true);
    try {
      await changeCaptureJob(widget.state, key, retry: retry);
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
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('出片任务'),
      actions: [
        TextButton(
          onPressed: busy || !store.current
              ? null
              : () async {
                  final yes = await showDialog<bool>(
                    context: context,
                    builder: (dialog) => AlertDialog(
                      title: const Text('清理已结束的记录？'),
                      content: const Text('只清理已完成和已停止的任务记录，原片和成片均会保留。'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialog, false),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(dialog, true),
                          child: const Text('清理记录'),
                        ),
                      ],
                    ),
                  );
                  if (yes != true || !mounted || !store.current) return;
                  setState(() => busy = true);
                  try {
                    await store.update((data) {
                      final jobs = object(data['captureJobs'] ?? {});
                      jobs.removeWhere(
                        (_, value) =>
                            value is Map &&
                            ['complete', 'canceled'].contains(value['phase']),
                      );
                      data['captureJobs'] = jobs;
                    });
                    await load();
                  } catch (e) {
                    if (mounted) setState(() => message = '$e');
                  } finally {
                    if (mounted) setState(() => busy = false);
                  }
                },
          child: const Text('清理记录'),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('出片任务与相机接收独立。停止出片不会停止边拍边传，也不会断开相机。'),
          ),
          if (message != null)
            Padding(padding: const EdgeInsets.all(12), child: Text(message!)),
          if (!store.current) const Text('账号已改变，请重新进入此页面。'),
          Expanded(
            child: rows.isEmpty
                ? const Center(child: Text('暂无出片任务'))
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final entry = rows[i],
                          data = entry.value is Map
                              ? object(entry.value)
                              : <String, dynamic>{};
                      final photo = data['photo'] is Map
                              ? object(data['photo'])
                              : <String, dynamic>{},
                          plan = data['plan'] is Map
                              ? object(data['plan'])
                              : <String, dynamic>{};
                      final phase = data['phase'];
                      final outputExists = widget.state.photos.any(
                        (photo) => photo.path == data['output'],
                      );
                      final label =
                          const {
                            'queued': '等待出片',
                            'processing': '正在出片',
                            'complete': '已完成',
                            'failed': '未完成',
                            'canceled': '已停止',
                          }[phase] ??
                          '待处理';
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${photo['name'] ?? '照片'}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text('${plan['name'] ?? '拍摄方案'} · $label'),
                              if (data['error'] != null)
                                Text(
                                  '${data['error']}',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              if (phase == 'complete') ...[
                                if (outputExists)
                                  SizedBox(
                                    height: 120,
                                    child: albumSelectionThumbnail(
                                      widget.state.core,
                                      {'id': data['output']},
                                      phone: false,
                                      state: widget.state,
                                    ),
                                  ),
                                TextButton.icon(
                                  onPressed: busy || !store.current
                                      ? null
                                      : () async {
                                          final output = widget.state.photos
                                              .where(
                                                (p) => p.path == data['output'],
                                              )
                                              .firstOrNull;
                                          if (output == null) {
                                            setState(
                                              () => message =
                                                  '成片已不在应用相册中，原片仍可重新出片。',
                                            );
                                            return;
                                          }
                                          await hueRootPage<void>(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) => EditorPage(
                                                state: widget.state,
                                                photo: output,
                                              ),
                                            ),
                                          );
                                        },
                                  icon: const Icon(Icons.photo_outlined),
                                  label: const Text('查看成片'),
                                ),
                                if (!outputExists)
                                  TextButton(
                                    onPressed: busy || !store.current
                                        ? null
                                        : () => change(entry.key, true),
                                    child: const Text('成片已移除，重新出片'),
                                  ),
                              ] else
                                Wrap(
                                  spacing: 12,
                                  children: [
                                    if (phase == 'failed' ||
                                        phase == 'canceled')
                                      TextButton(
                                        onPressed: busy || !store.current
                                            ? null
                                            : () => change(entry.key, true),
                                        child: const Text('重试这张'),
                                      ),
                                    if (phase != 'canceled')
                                      TextButton(
                                        onPressed: busy || !store.current
                                            ? null
                                            : () => change(entry.key, false),
                                        child: const Text('停止这张出片'),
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
