import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';
import 'theme.dart';

String _operation() => List.generate(
  16,
  (_) => Random.secure().nextInt(256),
).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Future<void> confirmAlbumPhotoDeletion(
  BuildContext context, {
  required AppState state,
  required List<Json> rows,
  ValueChanged<Set<String>>? onDeleted,
  String? confirmationMessage,
}) async {
  if (rows.isEmpty) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlbumDeletePage(
      state: state,
      rows: rows,
      phone: false,
      selectionOnly: true,
      onDeleted: onDeleted,
      confirmationMessage: confirmationMessage,
    ),
  );
}

class AlbumDeletePage extends StatefulWidget {
  const AlbumDeletePage({
    super.key,
    required this.state,
    required this.rows,
    required this.phone,
    this.selectionOnly = false,
    this.scopedPhone = false,
    this.onDeleted,
    this.confirmationMessage,
  }) : assert(!selectionOnly || !phone),
       assert(!scopedPhone || phone);
  final AppState state;
  final List<Json> rows;
  final bool phone;
  final bool selectionOnly;
  final bool scopedPhone;
  final ValueChanged<Set<String>>? onDeleted;
  final String? confirmationMessage;
  @override
  State<AlbumDeletePage> createState() => _AlbumDeletePageState();
}

class _AlbumDeletePageState extends State<AlbumDeletePage> {
  late final String owner =
      widget.state.session['user']?['id'] as String? ?? '';
  late final List<Json> items = widget.rows
      .map(
        (r) => <String, dynamic>{
          'id': r['id'],
          'name': r['name'],
          'systemOperation': _operation(),
          'versionOperation': _operation(),
          'originalOperation': _operation(),
          'done': false,
        },
      )
      .toList();
  bool originals = false,
      versions = false,
      system = false,
      locked = false,
      busy = false,
      stopped = false,
      invalid = false;
  String? job, error;
  late final String journalName =
      '${sha256.convert(utf8.encode(jsonEncode([owner, widget.phone, widget.rows.map((row) => row['id']).toList()])))}.json';
  late final Directory journalDirectory = Directory(
    p.join(widget.state.core.root, 'album-delete-tasks'),
  );
  late final File journal = File(
    p.join(
      journalDirectory.path,
      widget.scopedPhone
          ? 'phone-selection-$journalName'
          : widget.selectionOnly
          ? 'selection-$journalName'
          : journalName,
    ),
  );
  int get completed => items.where((i) => i['done'] == true).length;
  @override
  void initState() {
    super.initState();
    originals = !widget.phone;
    system = widget.phone;
    restore();
    widget.state.addListener(accountChanged);
  }

  void accountChanged() {
    if ((widget.state.session['user']?['id'] as String? ?? '') != owner ||
        widget.state.session['logoutPending'] == true) {
      invalid = true;
      unawaited(stop());
      if (mounted) setState(() {});
    }
  }

  void restore() {
    try {
      final savedJournal = widget.selectionOnly && !journal.existsSync()
          ? File(p.join(journalDirectory.path, journalName))
          : journal;
      if (!savedJournal.existsSync() ||
          savedJournal.lengthSync() > 512 * 1024) {
        return;
      }
      final value = object(jsonDecode(savedJournal.readAsStringSync()));
      if (value['owner'] != owner ||
          value['phone'] != widget.phone ||
          value['locked'] != true) {
        return;
      }
      // A legacy task can supply receipts only if it was limited to the
      // same selected originals.
      if (widget.selectionOnly &&
          (value['originals'] != true ||
              value['versions'] == true ||
              value['system'] == true)) {
        return;
      }
      if (widget.scopedPhone &&
          (value['originals'] == true ||
              value['versions'] == true ||
              value['system'] != true)) {
        return;
      }
      final saved = (value['items'] as List).map(object).toList();
      if (saved.length != items.length ||
          saved.every((item) => item['done'] == true) ||
          List.generate(
            items.length,
            (i) => saved[i]['id'] == items[i]['id'],
          ).contains(false)) {
        return;
      }
      for (var i = 0; i < items.length; i++) {
        items[i].addAll(saved[i]);
      }
      originals =
          !widget.scopedPhone &&
          (widget.selectionOnly || value['originals'] == true);
      versions =
          !widget.selectionOnly &&
          !widget.scopedPhone &&
          value['versions'] == true;
      system =
          widget.scopedPhone ||
          !widget.selectionOnly && value['system'] == true;
      locked = true;
    } catch (_) {
      /* Unreadable records cannot authorize a delete. */
    }
  }

  Future<void> persist() async {
    await journal.parent.create(recursive: true);
    final temp = File('${journal.path}.part');
    await temp.writeAsString(
      jsonEncode({
        'owner': owner,
        'phone': widget.phone,
        'locked': locked,
        'originals': originals,
        'versions': versions,
        'system': system,
        'items': items,
      }),
      flush: true,
    );
    await temp.rename(journal.path);
  }

  void check() {
    if (!mounted || invalid || stopped) throw const AppFailure('删除任务已停止。');
  }

  Future<Json> call(String op, Json payload) async {
    check();
    final id = 'album-delete-${DateTime.now().microsecondsSinceEpoch}';
    job = id;
    try {
      final result = await widget.state.core.call(op, {
        'owner': owner,
        ...payload,
      }, id);
      check();
      return result;
    } finally {
      if (job == id) job = null;
    }
  }

  Future<void> stop() async {
    stopped = true;
    if (job != null) {
      try {
        await widget.state.core.cancel(job!);
      } catch (_) {
        /* The next transaction boundary also checks stopped. */
      }
    }
  }

  Future<void> start() async {
    if (busy || invalid || (!originals && !versions && !system)) return;
    if (!locked && !widget.selectionOnly && !widget.scopedPhone) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text('删除选中的 ${items.length} 张照片？'),
          content: Text(
            [
              if (originals) '应用内原图',
              if (versions) '应用内成品版本',
              if (system) widget.phone ? '选中的系统相册照片' : '有保存记录的系统相册副本',
            ].join('、'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('按所选范围删除'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted) return;
    }
    locked = true;
    setState(() {
      busy = true;
      stopped = false;
      error = null;
    });
    try {
      await persist();
      // Freeze every source and selected version before the first destructive call.
      for (final item in items.where(
        (i) => i['done'] != true && i['prepared'] != true,
      )) {
        check();
        if (!widget.phone) {
          final draft = await call('draft.load', {'path': item['id']});
          item['sourceSha'] = draft['sourceSha'];
          if (versions || system) {
            final saved = await call('version.list', {'path': item['id']});
            item['versionIds'] = (saved['items'] as List)
                .map((v) => object(v)['id'])
                .toList();
          }
          if (system) {
            final copies = await call('gallery.publishedCopies', {
              'versionIds': item['versionIds'],
              'path': item['id'],
              'sourceSha': item['sourceSha'],
            });
            item['systemIds'] = copies['ids'] ?? [];
          }
        } else {
          item['systemIds'] = [item['id']];
        }
        item['prepared'] = true;
        await persist();
      }
      for (final item in items.where((i) => i['done'] != true)) {
        check();
        item.remove('error');
        try {
          if (system && item['systemDone'] != true) {
            final ids = item['systemIds'] as List;
            for (var offset = 0; offset < ids.length; offset += 100) {
              final range = ids.sublist(offset, min(offset + 100, ids.length));
              final base = item['systemOperation'] as String;
              final op = offset == 0
                  ? base
                  : sha256
                        .convert(utf8.encode('$base-$offset'))
                        .toString()
                        .substring(0, 32);
              await call('gallery.delete', {'ids': range, 'operationId': op});
            }
            item['systemDone'] = true;
            await persist();
          }
          if (versions && item['versionsDone'] != true) {
            await call('album.deleteVersions', {
              'path': item['id'],
              'expectedSourceSha': item['sourceSha'],
              'versionIds': item['versionIds'],
              'operationId': item['versionOperation'],
            });
            item['versionsDone'] = true;
            await persist();
          }
          if (originals) {
            // A retry may already have a native receipt while the album index
            // still needs to be updated. The same ID verifies the path is still
            // absent before the index entry is removed.
            await widget.state.removePhotos(
              {item['id'] as String},
              deleteOriginals: () async {
                await call('album.deleteOriginal', {
                  'path': item['id'],
                  'expectedSourceSha': item['sourceSha'],
                  'operationId': item['originalOperation'],
                });
              },
            );
          }
          item['done'] = true;
          if (originals || widget.phone && system) {
            widget.onDeleted?.call({item['id'] as String});
          }
          await persist();
          if (mounted) setState(() {});
        } catch (failure) {
          if (stopped || invalid || !mounted) break;
          item['error'] = '$failure';
          await persist();
          if (mounted) setState(() {});
        }
      }
    } catch (failure) {
      if (mounted && !stopped) setState(() => error = '$failure');
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if ((widget.selectionOnly || widget.scopedPhone) &&
            completed == items.length &&
            !invalid) {
          Navigator.of(context).pop();
        }
      }
    }
  }

  Future<void> newScope() async {
    if (busy) return;
    for (final item in items) {
      final id = item['id'], name = item['name'];
      item.clear();
      item.addAll({
        'id': id,
        'name': name,
        'systemOperation': _operation(),
        'versionOperation': _operation(),
        'originalOperation': _operation(),
        'done': false,
      });
    }
    locked = false;
    stopped = false;
    originals = !widget.phone;
    versions = false;
    system = widget.phone;
    error = null;
    await persist();
    if (mounted) setState(() {});
  }

  Widget selectionDialog(BuildContext context) {
    final remaining = items.length - completed;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(
          busy
              ? '正在删除照片…'
              : locked
              ? '未完成删除'
              : '删除选中的 $remaining 张照片？',
        ),
        content: busy
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: completed / items.length),
                  const SizedBox(height: 12),
                  Text('已删除 $completed / ${items.length} 张'),
                ],
              )
            : Text(
                invalid
                    ? '账号已改变，请返回重新选择。'
                    : locked
                    ? '还有 $remaining 张未完成，可以重试。'
                    : widget.confirmationMessage ?? '将删除选中的应用相册照片。',
              ),
        actions: [
          if (!busy)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(locked || invalid ? '关闭' : '取消'),
            ),
          if (!busy && !invalid && remaining > 0)
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => unawaited(start()),
              child: Text(locked ? '重试未完成项' : '删除'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      widget.selectionOnly || widget.scopedPhone
      ? selectionDialog(context)
      : PopScope(
          canPop: !busy,
          child: Scaffold(
            appBar: const HueHeader(title: '删除范围', back: true),
            body: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  '已选择 ${items.length} 张',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                const Text('每张按系统副本、成品版本、原图的顺序处理。某一步失败时，后续范围会保留；重试沿用原任务。'),
                if (!widget.phone) ...[
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('应用内原图'),
                    value: originals,
                    onChanged: locked
                        ? null
                        : (v) => setState(() => originals = v!),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('应用内成品版本'),
                    value: versions,
                    onChanged: locked
                        ? null
                        : (v) => setState(() => versions = v!),
                  ),
                ],
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(widget.phone ? '选中的系统相册照片' : '有保存记录的系统相册副本'),
                  subtitle: const Text('系统可能再次要求确认或相册授权。'),
                  value: system,
                  onChanged: locked || widget.phone
                      ? null
                      : (v) => setState(() => system = v!),
                ),
                if (busy) const LinearProgressIndicator(),
                Text(
                  '已完成 $completed/${items.length}${stopped ? ' · 已停止' : ''}',
                ),
                if (invalid) const Text('账号已改变，请返回重新选择。'),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                for (final item in items)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(item['name'] as String),
                    subtitle: Text(
                      item['error'] as String? ??
                          (item['done'] == true ? '已按所选范围删除' : '等待处理'),
                    ),
                    trailing: item['done'] == true
                        ? const Icon(Icons.check_circle_outline)
                        : null,
                  ),
              ],
            ),
            bottomNavigationBar: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: busy
                    ? OutlinedButton(
                        onPressed: stopped ? null : () => unawaited(stop()),
                        child: Text(stopped ? '正在停止…' : '停止后续删除'),
                      )
                    : completed == items.length && !widget.phone && !originals
                    ? OutlinedButton(
                        onPressed: () => unawaited(newScope()),
                        child: const Text('选择新的删除范围'),
                      )
                    : FilledButton(
                        onPressed:
                            invalid ||
                                completed == items.length ||
                                (!originals && !versions && !system)
                            ? null
                            : () => unawaited(start()),
                        child: Text(locked ? '重试未完成项' : '删除所选范围'),
                      ),
              ),
            ),
          ),
        );
  @override
  void dispose() {
    widget.state.removeListener(accountChanged);
    unawaited(stop());
    super.dispose();
  }
}
