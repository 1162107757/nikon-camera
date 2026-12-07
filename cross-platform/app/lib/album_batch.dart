import 'dart:async';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'batch_export.dart';
import 'photo_list_navigation.dart';
import 'album_operations.dart';
import 'domain.dart';
import 'export_album.dart';
import 'saved_photo_result.dart';
import 'export_save.dart';
import 'original_files.dart';
import 'photo_grid.dart';
import 'preset_display_name.dart';
import 'theme.dart';
import 'widgets.dart';

/// Reports selection while keeping the album grid and shell navigation mounted.
class AlbumSelectionChanged extends Notification {
  const AlbumSelectionChanged(this.active);
  final bool active;
}

class AlbumSelectionPage extends StatefulWidget {
  const AlbumSelectionPage({
    super.key,
    required this.state,
    required this.rows,
    required this.phone,
  });
  final AppState state;
  final List<Json> rows;
  final bool phone;
  @override
  State<AlbumSelectionPage> createState() => _AlbumSelectionPageState();
}

class _AlbumSelectionPageState extends State<AlbumSelectionPage> {
  final Set<String> selected = {};
  final Set<String> removed = {};
  List<Json> get rows =>
      widget.rows.where((row) => !removed.contains(row['id'])).toList();
  void toggle(List<Json> rows) {
    final ids = rows.map((row) => row['id'] as String).toSet();
    if (ids.every(selected.contains)) {
      setState(() => selected.removeAll(ids));
    } else if (selected.union(ids).length > 100) {
      report(context, '一次最多选择 100 张照片。');
    } else {
      setState(() => selected.addAll(ids));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context);
    return Scaffold(
      appBar: HueHeader(
        title: '已选 ${selected.length} 张',
        compact: MediaQuery.sizeOf(context).height < 480,
        endPadding: 12,
        navigation: HueIconButton(
          kind: HueIconKind.close,
          label: '取消选择',
          disc: false,
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            tooltip: '删除所选照片',
            icon: const Icon(Icons.delete_outline),
            onPressed: selected.isEmpty
                ? null
                : () => hueRootPage<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => AlbumDeletePage(
                        state: widget.state,
                        rows: rows
                            .where((r) => selected.contains(r['id']))
                            .toList(),
                        phone: widget.phone,
                        onDeleted: (ids) {
                          if (mounted) {
                            setState(() {
                              removed.addAll(ids);
                              selected.removeAll(ids);
                            });
                          }
                        },
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 64,
            height: 48,
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: p.secondary,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: const TextStyle(fontSize: 14, height: 1.17),
              ),
              onPressed: () => toggle(rows),
              child: Text(selected.length == rows.length ? '取消全选' : '全选'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: IgnorePointer(
              child: CapsuleSwitch(
                labels: const ['应用相册', '手机相册'],
                selected: widget.phone ? 1 : 0,
                onSelected: (_) {},
                enabled: false,
              ),
            ),
          ),
          SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 24),
                  child: Text(
                    '共 ${rows.length} 张',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: p.secondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: PhotoMasonry(
              rows: rows,
              phone: widget.phone,
              core: widget.state.core,
              selected: selected,
              onGroup: toggle,
              bottomPadding: 16,
              onOpen: (row) async => toggle([row]),
              onLongPress: (row) async => toggle([row]),
            ),
          ),
        ],
      ),
      bottomNavigationBar: AlbumSelectionDock(
        onPressed: selected.isEmpty
            ? null
            : () => hueRootPage<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => BatchExportPage(
                    state: widget.state,
                    phone: widget.phone,
                    rows: rows
                        .where((row) => selected.contains(row['id']))
                        .toList(),
                  ),
                ),
              ),
      ),
    );
  }
}

class AlbumSelectionDock extends StatelessWidget {
  const AlbumSelectionDock({
    super.key,
    required this.onPressed,
    this.onExport,
    this.onDelete,
    this.onCollage,
    this.inline = false,
    this.phone = false,
  });
  final VoidCallback? onPressed;
  final VoidCallback? onExport, onDelete, onCollage;
  final bool inline, phone;
  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context);
    final extra =
        ((MediaQuery.textScalerOf(context).scale(12) / 12 - 1.3).clamp(
                  0,
                  double.infinity,
                ) *
                20)
            .round();
    final compact = MediaQuery.sizeOf(context).height < 480;
    final height = (compact ? 64.0 : 76.0) + extra;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Material(
              color: p.card,
              elevation: 6,
              shadowColor: const Color(0x18000000),
              borderRadius: BorderRadius.circular(24),
              child: SizedBox(
                width: double.infinity,
                height: height,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      for (final action in [
                        (
                          inline && !phone ? '编辑' : '批量编辑',
                          HueIconKind.edit,
                          onPressed,
                        ),
                        if (inline && !phone)
                          ('导出', HueIconKind.download, onExport),
                        if (inline && !phone)
                          ('删除', HueIconKind.delete, onDelete),
                        if (inline) ('拼接', HueIconKind.grid, onCollage),
                      ])
                        Expanded(
                          child: TextButton(
                            onPressed: action.$3,
                            style: TextButton.styleFrom(
                              foregroundColor: p.ink,
                              disabledForegroundColor: p.ink.withValues(
                                alpha: .45,
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: compact ? 0 : 6,
                              ),
                              minimumSize: const Size(0, 48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 12,
                                height: 1.17,
                                letterSpacing: 0,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                HueIcon(
                                  action.$2,
                                  size: 24,
                                  color: action.$3 == null
                                      ? p.ink.withValues(alpha: .45)
                                      : p.ink,
                                ),
                                const SizedBox(height: 6),
                                Text(action.$1),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class BatchExportPage extends StatefulWidget {
  const BatchExportPage({
    super.key,
    required this.state,
    required this.rows,
    required this.phone,
    this.saveToGallery = false,
    this.currentEffects = false,
  });
  final AppState state;
  final List<Json> rows;
  final bool phone;
  final bool saveToGallery;
  final bool currentEffects;
  @override
  State<BatchExportPage> createState() => _BatchExportPageState();
}

enum _BatchDestination { app, album, folder }

class _BatchExportPageState extends State<BatchExportPage> {
  late final BatchExport batch = BatchExport(
    widget.state,
    widget.rows,
    phone: widget.phone,
    currentEffects: widget.currentEffects,
  );
  String preset = '__keep__', size = 'full';
  double strength = 100;
  bool sharing = false, editing = false, choosingTarget = false;
  late _BatchDestination destination;
  String? folderId, folderName;
  String? albumPath;
  @override
  void initState() {
    super.initState();
    destination = widget.saveToGallery
        ? _BatchDestination.album
        : _BatchDestination.app;
    if (batch.locked) {
      preset = batch.preset ?? '__keep__';
      size = batch.size;
      strength = batch.strength.toDouble();
      folderId = batch.targetId;
      folderName = batch.targetName;
      albumPath = batch.albumPath;
      destination = folderId != null
          ? _BatchDestination.folder
          : batch.saveToGallery
          ? _BatchDestination.album
          : _BatchDestination.app;
    }
  }

  @override
  void dispose() {
    batch.dispose();
    super.dispose();
  }

  Future<void> run() async {
    if (choosingTarget) return;
    try {
      await batch.run(
        presetId: preset == '__keep__' ? null : preset,
        amount: strength.round(),
        exportSize: size,
        systemAlbum: destination == _BatchDestination.album,
        targetId: folderId,
        targetName: folderName,
        albumPath: destination == _BatchDestination.album ? albumPath : null,
      );
    } catch (failure) {
      if (mounted) report(context, failure);
    }
  }

  Future<void> selectDestination(_BatchDestination? value) async {
    if (value == null || batch.locked || choosingTarget) return;
    if (value != _BatchDestination.folder) {
      setState(() {
        destination = value;
        folderId = null;
        folderName = null;
      });
      return;
    }
    setState(() => choosingTarget = true);
    try {
      final target = await OriginalFiles.chooseTarget(batch.owner);
      if (target == null || !mounted || batch.accountInvalid) return;
      setState(() {
        destination = value;
        folderId = target['id'] as String;
        folderName = target['name'] as String;
      });
    } catch (failure) {
      if (mounted && !batch.accountInvalid) report(context, failure);
    } finally {
      if (mounted) setState(() => choosingTarget = false);
    }
  }

  Future<void> selectAlbum() async {
    if (batch.locked || choosingTarget) return;
    setState(() => choosingTarget = true);
    try {
      final selected = await chooseExportAlbum(context, widget.state.core);
      if (mounted && !batch.accountInvalid && selected != null) {
        setState(() => albumPath = selected.path);
      }
    } finally {
      if (mounted) setState(() => choosingTarget = false);
    }
  }

  Future<void> edit(BatchPhoto item) async {
    if (batch.busy || batch.locked || editing || batch.accountInvalid) return;
    setState(() => editing = true);
    try {
      batch.stopped = false;
      final visited = <BatchPhoto>{};
      final byId = {
        for (final entry in batch.items) entry.row['id'] as String: entry,
      };
      Future<Photo> prepare(String id) async {
        if (!mounted || batch.accountInvalid) throw const AppFailure('账号已改变。');
        final entry = byId[id]!;
        await batch.prepare(entry);
        if (!mounted || batch.accountInvalid) throw const AppFailure('账号已改变。');
        visited.add(entry);
        return entry.photo!;
      }

      final id = item.row['id'] as String;
      final photo = await prepare(id);
      if (!mounted || batch.accountInvalid) return;
      await openPhotoListEditor(
        context,
        widget.state,
        photo,
        PhotoListLocation(
          PhotoListNavigation(ids: byId.keys, resolve: prepare),
          id,
        ),
      );
      if (mounted && !batch.accountInvalid) {
        for (final entry in visited) {
          batch.invalidateRecipe(entry);
        }
      }
    } catch (failure) {
      if (mounted) report(context, failure);
    } finally {
      if (mounted) setState(() => editing = false);
    }
  }

  Future<void> share() async {
    if (sharing || batch.busy || batch.accountInvalid) return;
    setState(() => sharing = true);
    try {
      final items = batch.items.where((item) => item.output != null).toList();
      final nextNumbers = <String, int>{};
      final names = items.map((item) {
        final originalName =
            item.photo?.name ?? item.row['name'] as String? ?? '照片';
        final key = exportJpegName(originalName).toLowerCase();
        final number = nextNumbers.update(
          key,
          (last) => last + 1,
          ifAbsent: () => 1,
        );
        return exportJpegName(originalName, number: number);
      }).toList();
      await SharePlus.instance.share(
        ShareParams(
          sharePositionOrigin: shareAnchor(context),
          files: items.map((item) => XFile(item.output!)).toList(),
          fileNameOverrides: names,
        ),
      );
    } catch (failure) {
      if (mounted) report(context, failure);
    } finally {
      if (mounted) setState(() => sharing = false);
    }
  }

  Widget _presetPicker() {
    final options = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: '__keep__', child: Text('保留各自编辑')),
      const DropdownMenuItem(value: '', child: Text('无滤镜 · 保留其他调节')),
      for (final item in widget.state.presets)
        DropdownMenuItem(
          value: item.id,
          child: PresetDisplayName(state: widget.state, preset: item),
        ),
    ];
    return DropdownButtonFormField<String>(
      initialValue: preset,
      isExpanded: true,
      itemHeight: widget.state.showPresetCameraNames
          ? null
          : kMinInteractiveDimension,
      decoration: const InputDecoration(labelText: '统一预设'),
      items: options,
      selectedItemBuilder: (_) => selectedPresetDropdownItems(options, preset),
      onChanged: batch.locked
          ? null
          : (value) => setState(() => preset = value!),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: batch,
    builder: (context, _) => PopScope(
      canPop: !batch.busy && !editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && batch.busy) report(context, '请先停止批量处理，再返回。');
      },
      child: Scaffold(
        appBar: HueHeader(
          title: widget.currentEffects ? '导出照片' : '批量编辑',
          back: true,
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            Text(
              '已选 ${batch.items.length} 张',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              widget.currentEffects
                  ? batch.locked
                        ? '继续上次未完成的导出，沿用任务开始时固定的效果和保存位置；之后新增的调整不会替换本次任务。'
                        : '按各张照片当前的调整效果导出，原图保留。开始后会固定本次效果，可停止后继续。'
                  : '点击照片逐张使用完整编辑器，返回后按各自草稿统一导出。任务开始后会冻结全部设置，可停止后继续。',
            ),
            if (widget.rows.any((row) => row['raw'] == true))
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('RAW 使用上次显影设置；首次使用相机白平衡和高光保护，生成 JPEG 工作副本。'),
              ),
            const SizedBox(height: 20),
            if (!widget.currentEffects) _presetPicker(),
            if (!widget.currentEffects &&
                preset != '__keep__' &&
                preset.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('预设强度 ${strength.round()}%'),
              Slider(
                value: strength,
                min: 0,
                max: 100,
                divisions: 100,
                onChanged: batch.locked
                    ? null
                    : (value) => setState(() => strength = value),
              ),
            ],
            const SizedBox(height: 16),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'full', label: Text('完整尺寸')),
                ButtonSegment(value: 'share', label: Text('长边 2048')),
              ],
              selected: {size},
              onSelectionChanged: batch.locked
                  ? null
                  : (value) => setState(() => size = value.single),
            ),
            const SizedBox(height: 20),
            InputDecorator(
              decoration: const InputDecoration(labelText: '保存目标'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<_BatchDestination>(
                  value: destination,
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(
                      value: _BatchDestination.app,
                      child: Text('应用成品'),
                    ),
                    const DropdownMenuItem(
                      value: _BatchDestination.album,
                      child: Text('同时保存手机相册'),
                    ),
                    if (OriginalFiles.canChooseTarget || folderId != null)
                      const DropdownMenuItem(
                        value: _BatchDestination.folder,
                        child: Text('导出到文件夹'),
                      ),
                  ],
                  onChanged: batch.locked || editing || choosingTarget
                      ? null
                      : selectDestination,
                ),
              ),
            ),
            if (destination == _BatchDestination.album &&
                widget.state.core.platform == 'android')
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.photo_album_outlined),
                title: Text(
                  ExportAlbum(albumPath).name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: batch.locked
                    ? null
                    : TextButton(
                        onPressed: editing || choosingTarget
                            ? null
                            : selectAlbum,
                        child: const Text('选择相册'),
                      ),
              ),
            if (folderName != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_outlined),
                title: Text(
                  folderName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: batch.locked
                    ? null
                    : TextButton(
                        onPressed: editing || choosingTarget
                            ? null
                            : () => selectDestination(_BatchDestination.folder),
                        child: const Text('更换文件夹'),
                      ),
              ),
            const SizedBox(height: 16),
            if (batch.busy || editing) const LinearProgressIndicator(),
            if (batch.recoveryError != null)
              Text(
                batch.recoveryError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                batch.accountInvalid
                    ? '账号已改变，任务停止。请重新选择照片。'
                    : '已保存成品 ${batch.completed}/${batch.items.length} 张${batch.targetId != null
                          ? ' · 文件夹 ${batch.published}/${batch.items.length}'
                          : batch.saveToGallery
                          ? ' · 手机相册 ${batch.published}/${batch.items.length}'
                          : ''}${batch.failed > 0 ? ' · ${batch.failed} 张未完成' : ''}${batch.stopped ? ' · 已停止' : ''}',
              ),
            ),
            for (final item in batch.items)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  item.row['name'] as String,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: item.receipt == null
                    ? Text(item.error ?? item.phase)
                    : SavedPhotoResult(
                        core: widget.state.core,
                        receipt: item.receipt!,
                        destination: batch.targetId != null
                            ? batch.targetName ?? '所选文件夹'
                            : systemAlbumLabel(
                                widget.state.core,
                                batch.albumPath,
                              ),
                      ),
                onTap: batch.locked || editing
                    ? null
                    : () => unawaited(edit(item)),
                trailing: item.output != null
                    ? const Icon(Icons.check_circle_outline)
                    : null,
              ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (batch.busy || editing)
                  OutlinedButton(
                    onPressed: batch.stopped
                        ? null
                        : () => unawaited(batch.cancel()),
                    child: Text(batch.stopped ? '正在停止…' : '停止处理'),
                  )
                else if (!batch.done)
                  FilledButton(
                    onPressed: batch.accountInvalid || editing || choosingTarget
                        ? null
                        : run,
                    child: Text(batch.locked ? '继续处理未完成项' : '开始批量导出'),
                  ),
                if (batch.completed > 0 && !batch.busy)
                  OutlinedButton(
                    onPressed: sharing || batch.accountInvalid ? null : share,
                    child: Text('分享已完成的 ${batch.completed} 张'),
                  ),
                if ((batch.done || batch.recoveryError != null) && !batch.busy)
                  TextButton(
                    onPressed: () => unawaited(batch.newTask()),
                    child: const Text('新建一次批量任务'),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
