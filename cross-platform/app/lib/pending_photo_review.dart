import 'dart:async';

import 'package:flutter/material.dart';

import 'creative_workflows.dart';
import 'domain.dart';
import 'editor_details.dart';
import 'photo_grid.dart';
import 'widgets.dart';

/// Reads the existing 321 journal; resolving a record never removes a photo.
class PendingPhotoReview {
  PendingPhotoReview(this.state) : store = CreativeStore(state);
  final AppState state;
  final CreativeStore store;

  Photo? source(String path) {
    final photo = state.photos.where((x) => x.path == path).firstOrNull;
    if (photo == null) return null;
    final original = photo.info['rawSource'];
    return state.photos.where((x) => x.path == original).firstOrNull ?? photo;
  }

  Future<List<Photo>> load() async {
    final data = await store.read();
    final records = data['review'] is Map
        ? object(data['review'])
        : <String, dynamic>{};
    final photos = <String, Photo>{};
    for (final entry in records.entries) {
      if (entry.value != 'pending') continue;
      final photo = source(entry.key);
      if (photo != null) photos[photo.path] = photo;
    }
    return photos.values.toList();
  }

  Future<int> complete(Set<String> paths, {required bool star}) async {
    final pending = await load(),
        selected = pending.where((x) => paths.contains(x.path));
    var done = 0;
    for (final photo in selected) {
      store.check();
      if (star) {
        final result = await state.core.call('photo.star', {
          'path': photo.path,
          'owner': store.owner,
          'starred': true,
        });
        store.check();
        state.acceptPhotoStars(
          store.owner,
          List<String>.from(result['keys'] as List),
        );
      }
      await store.update((data) {
        final records = data['review'] is Map
            ? object(data['review'])
            : <String, dynamic>{};
        records.removeWhere(
          (path, status) =>
              status == 'pending' && source(path)?.path == photo.path,
        );
        data['review'] = records;
      });
      done++;
    }
    return done;
  }
}

class PendingPhotoReviewPage extends StatefulWidget {
  const PendingPhotoReviewPage({super.key, required this.state});
  final AppState state;
  @override
  State<PendingPhotoReviewPage> createState() => _PendingPhotoReviewPageState();
}

class _PendingPhotoReviewPageState extends State<PendingPhotoReviewPage> {
  late final review = PendingPhotoReview(widget.state);
  List<Photo> photos = [];
  final selected = <String>{};
  bool loading = true, busy = false, selecting = false;
  String? error, message;
  bool get current => mounted && review.store.current;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(checkAccount);
    unawaited(load());
  }

  void checkAccount() {
    if (!review.store.current && mounted) {
      setState(() {
        busy = false;
        photos = [];
        selected.clear();
        error = '账号已切换，请返回后重新打开待复核。';
      });
    }
  }

  Future<void> load() async {
    try {
      final result = await review.load();
      if (!current) return;
      setState(() {
        photos = result;
        selected.removeWhere((path) => !photos.any((x) => x.path == path));
        error = null;
      });
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> open(Json row) async {
    if (busy || !current) return;
    if (selecting) {
      toggle(row['id'] as String);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final session = CreativePhotoSession(widget.state, [row], phone: false);
    try {
      final photo = await session.ensure(session.items.single);
      final saved = await session.batch.call('draft.load', {
        'path': photo.path,
        'owner': review.store.owner,
      });
      session.check();
      if (!mounted || !current) return;
      await hueRootPage<void>(
        context,
        MaterialPageRoute(
          builder: (_) => EditorDetailsPage(
            state: widget.state,
            photo: photo,
            owner: review.store.owner,
            recipe: saved['recipe'] is Map
                ? object(saved['recipe'])
                : Recipe().data,
            expectedSourceSha: saved['sourceSha'] as String,
            isCurrent: () => current,
          ),
        ),
      );
    } catch (failure) {
      if (current) setState(() => error = '$failure');
    } finally {
      await session.close();
      if (mounted) setState(() => busy = false);
    }
  }

  void toggle(String path) {
    if (busy || !current) return;
    setState(() {
      selecting = true;
      if (!selected.add(path)) {
        selected.remove(path);
      }
    });
  }

  Future<void> complete(bool star) async {
    if (busy || selected.isEmpty || !current) return;
    setState(() {
      busy = true;
      error = message = null;
    });
    String? failure;
    try {
      final count = await review.complete(Set.of(selected), star: star);
      if (current) {
        message = star ? '已标星保留 $count 张，原片仍在相册。' : '已完成 $count 张复核，原片仍在相册。';
      }
    } catch (value) {
      failure = '$value';
    } finally {
      if (current) {
        await load();
        if (current) {
          setState(() {
            busy = false;
            error = failure ?? error;
          });
        }
      }
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(checkAccount);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('待复核'),
        actions: [
          if (photos.isNotEmpty)
            TextButton(
              onPressed: busy || !current
                  ? null
                  : () => setState(() {
                      selecting = !selecting;
                      selected.clear();
                    }),
              child: Text(selecting ? '取消' : '选择'),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          selecting
                              ? '已选 ${selected.length} 张 · 待复核 ${photos.length} 张'
                              : '${photos.length} 张待复核',
                        ),
                      ),
                      if (selecting)
                        TextButton(
                          onPressed: busy || !current
                              ? null
                              : () => setState(() {
                                  if (selected.length == photos.length) {
                                    selected.clear();
                                  } else {
                                    selected.addAll(photos.map((x) => x.path));
                                  }
                                }),
                          child: Text(
                            selected.length == photos.length ? '取消全选' : '全选',
                          ),
                        ),
                    ],
                  ),
                  const Text(
                    '智能选片中未保留的照片会放在这里。点击照片查看细节，长按选择；完成复核只移除标记，不删除照片。',
                    style: TextStyle(fontSize: 12),
                  ),
                  if (message != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(message!),
                    ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (error != null && current)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () {
                              setState(() => loading = true);
                              unawaited(load());
                            },
                      child: const Text('重新读取'),
                    ),
                ],
              ),
            ),
            if (loading || busy) const LinearProgressIndicator(),
            Expanded(
              child: photos.isEmpty
                  ? Center(child: Text(loading ? '正在读取待复核照片…' : '暂无待复核照片'))
                  : PhotoMasonry(
                      rows: [
                        for (final photo in photos)
                          {
                            'id': photo.path,
                            'name': photo.name,
                            'raw': photo.info['raw'] == true,
                            'date': photo.info['addedAt'] ?? 0,
                          },
                      ],
                      phone: false,
                      core: widget.state.core,
                      state: widget.state,
                      selected: selecting ? selected : null,
                      onOpen: open,
                      onLongPress: (row) async => toggle(row['id'] as String),
                      bottomPadding: 12,
                    ),
            ),
            if (selecting && photos.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: busy || selected.isEmpty || !current
                          ? null
                          : () => complete(true),
                      icon: const Icon(Icons.star_outline),
                      label: const Text('标星保留'),
                    ),
                    OutlinedButton(
                      onPressed: busy || selected.isEmpty || !current
                          ? null
                          : () => complete(false),
                      child: const Text('完成复核'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
