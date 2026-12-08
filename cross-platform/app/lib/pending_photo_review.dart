import 'dart:async';

import 'package:flutter/material.dart';

import 'creative_workflows.dart';
import 'album_operations.dart';
import 'domain.dart';
import 'editor_details.dart';
import 'photo_grid.dart';
import 'widgets.dart';

/// Reads the existing 321 journal; deletion uses the album's confirmed transaction.
class PendingReviewDeletion {
  PendingReviewDeletion(this.groups, this.aliases);
  final Map<String, List<Photo>> groups;
  final Map<String, Set<String>> aliases;
  List<Photo> get photos => {
    for (final group in groups.values)
      for (final photo in group) photo.path: photo,
  }.values.toList();
  int get workingCopies => photos.length - groups.length;
  Map<String, Json> get phoneSources => {
    for (final photo in photos)
      for (final raw
          in (photo.info['gallerySources'] as List? ?? []).whereType<Map>())
        if (raw['id'] is String && (raw['id'] as String).isNotEmpty)
          raw['id'] as String: object(raw),
  };
  Set<String> phoneIds(List<Photo> group) => {
    for (final photo in group)
      for (final raw
          in (photo.info['gallerySources'] as List? ?? []).whereType<Map>())
        if (raw['id'] is String && (raw['id'] as String).isNotEmpty)
          raw['id'] as String,
  };
}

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

  Future<PendingReviewDeletion> prepareDeletion(Set<String> paths) async {
    final data = await store.read(),
        records = data['review'] is Map
            ? object(data['review'])
            : <String, dynamic>{};
    final selected = <String, Photo>{};
    for (final entry in records.entries) {
      if (entry.value != 'pending') continue;
      final photo = source(entry.key);
      if (photo != null && paths.contains(photo.path)) {
        selected[photo.path] = photo;
      }
    }
    final groups = {
      for (final photo in selected.values)
        photo.path: [
          photo,
          ...state.photos.where(
            (other) =>
                other.info['rawSource'] == photo.path &&
                other.path != photo.path,
          ),
        ],
    };
    final aliases = {
      for (final key in groups.keys)
        key: <String>{
          for (final entry in records.entries)
            if (entry.value == 'pending' && source(entry.key)?.path == key)
              entry.key,
        },
    };
    return PendingReviewDeletion(groups, aliases);
  }

  Future<void> reconcileDeletion(
    PendingReviewDeletion selection,
    Set<String> deleted,
  ) async {
    store.check();
    await store.update((data) {
      final records = data['review'] is Map
          ? object(data['review'])
          : <String, dynamic>{};
      for (final entry in selection.groups.entries) {
        if (!entry.value.any((photo) => deleted.contains(photo.path))) continue;
        final keys = {
          ...selection.aliases[entry.key]!,
          ...entry.value.map((x) => x.path),
        };
        records.removeWhere(
          (path, status) => status == 'pending' && keys.contains(path),
        );
        // A failed working copy must remain reviewable even when its RAW was removed.
        for (final photo in entry.value) {
          if (state.photos.any((current) => current.path == photo.path)) {
            records[photo.path] = 'pending';
          }
        }
      }
      data['review'] = records;
    });
  }

  Future<List<Json>> verifiedPhoneSources(
    PendingReviewDeletion selection,
  ) async {
    store.check();
    var permission = await state.core.call('gallery.access');
    store.check();
    if (permission['access'] != 'full' && permission['access'] != 'limited') {
      permission = await state.core.galleryPermission();
      store.check();
    }
    if (permission['access'] != 'full' && permission['access'] != 'limited') {
      throw const AppFailure('未获得手机相册访问权限，未删除任何应用内照片。');
    }
    final result = <Json>[];
    for (final source in selection.phoneSources.entries) {
      // Import primes the native scoped asset catalog after an app restart.
      await state.core.call('gallery.import', {
        'id': source.key,
        'batchSelection': true,
      });
      store.check();
      final actual = await state.core.call('gallery.identity', {
        'id': source.key,
      });
      store.check();
      final linked = selection.photos
          .where(
            (photo) => (photo.info['gallerySources'] as List? ?? [])
                .whereType<Map>()
                .any((row) => row['id'] == source.key),
          )
          .toList();
      for (final photo in linked) {
        final original = this.source(photo.path) ?? photo;
        final expected = await state.core.call('draft.load', {
          'path': original.path,
          'owner': store.owner,
        });
        store.check();
        if (actual['sourceSha'] is! String ||
            expected['sourceSha'] != actual['sourceSha']) {
          throw const AppFailure('手机相册原片已变化，已停止删除。可重新选片核对，或选择仅删除应用内照片。');
        }
      }
      result.add({'id': source.key, 'name': source.value['name'] ?? '手机原片'});
    }
    return result;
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

  Future<void> deleteSelected() async {
    if (busy || selected.isEmpty || !current) return;
    setState(() {
      busy = true;
      error = message = null;
    });
    final deleted = <String>{};
    Future<void> cleanup = Future<void>.value();
    Object? cleanupFailure;
    try {
      final selection = await review.prepareDeletion(Set.of(selected));
      if (!mounted || !current || selection.photos.isEmpty) return;
      var photos = selection.photos;
      var phoneDeleted = 0;
      if (selection.phoneSources.isNotEmpty) {
        final withPhone = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('选择删除范围'),
            content: Text(
              '所选包含 ${selection.phoneSources.length} 张关联的手机原片。默认只删除 Huevia 内的照片，手机原片和相机原片会保留。\n\n选择同时删除时，将核对手机原片，并由系统再次确认。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('同时删除手机原片'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('仅删除应用内照片'),
              ),
            ],
          ),
        );
        if (withPhone == null || !mounted || !current) return;
        if (withPhone) {
          final rows = await review.verifiedPhoneSources(selection);
          if (!mounted || !current) return;
          final removed = <String>{};
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => AlbumDeletePage(
              state: widget.state,
              rows: rows,
              phone: true,
                scopedPhone: true,
              onDeleted: removed.addAll,
              confirmationMessage:
                  '将删除所选关联的 ${rows.length} 张手机相册原片。此操作不可撤销，随后可继续清理 Huevia 内对应照片。相机中的原片和已导出的成片会保留。',
            ),
          );
          phoneDeleted = removed.length;
          if (!mounted || !current) return;
          if (removed.isEmpty) {
            message = '手机原片未删除，应用内照片和待复核标记均已保留。';
            return;
          }
          photos = [
            for (final group in selection.groups.values)
              if (selection.phoneIds(group).difference(removed).isEmpty)
                ...group,
          ];
          message = '已删除 $phoneDeleted 张手机原片，未确认删除的照片继续保留待复核。';
          if (photos.isEmpty) return;
        }
      }
      final count = photos.length,
          copies = photos.where((p) => p.info['rawSource'] is String).length;
      await confirmAlbumPhotoDeletion(
        context,
        state: widget.state,
        rows: [
          for (final photo in photos) {'id': photo.path, 'name': photo.name},
        ],
        confirmationMessage:
            '将永久删除 $count 张 Huevia 应用相册照片${copies > 0 ? '（含 $copies 张 RAW 显影副本）' : ''}，并移除相应的待复核标记。\n\n${phoneDeleted > 0 ? '已确认删除 $phoneDeleted 张手机原片；其余手机原片' : '手机相册'}、相机中的原片及已导出的成片会保留。此操作不可撤销。',
        onDeleted: (ids) {
          deleted.addAll(ids);
          cleanup = cleanup
              .then((_) => review.reconcileDeletion(selection, ids))
              .catchError((Object failure) {
                cleanupFailure = failure;
              });
        },
      );
      await cleanup;
      if (current && deleted.isNotEmpty) {
        final remaining = count - deleted.length;
        message =
            '${phoneDeleted > 0 ? '已删除 $phoneDeleted 张手机原片；' : ''}已删除 ${deleted.length} 张应用内照片。${remaining > 0
                ? '仍有 $remaining 张未删除，保留待复核。'
                : cleanupFailure == null
                ? '对应待复核记录已清除。'
                : ''}';
      }
      if (current && cleanupFailure != null) {
        error = '照片已删除，但待复核标记未能同步，请重新读取：$cleanupFailure';
      }
    } catch (failure) {
      if (current) error = '$failure';
    } finally {
      final failure = error;
      if (current) {
        await load();
        if (current) {
          setState(() {
            busy = false;
            error = failure ?? error;
          });
        }
      } else if (mounted) {
        setState(() => busy = false);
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
                    '点击照片查看细节，长按选择后可标星保留、完成复核或删除所选。完成复核只移除标记；删除会另行确认范围。',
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
                    OutlinedButton.icon(
                      onPressed: busy || selected.isEmpty || !current
                          ? null
                          : deleteSelected,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.error,
                      ),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('删除所选'),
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
