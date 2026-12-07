import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'domain.dart';
import 'phone_album_picker.dart';
import 'photo_grid.dart';
import 'theme.dart';

void showCopyReceipt(
  BuildContext context,
  HueviaCore core,
  String owner,
  Json receipt, {
  bool Function()? isCurrent,
}) {
  final messenger = ScaffoldMessenger.of(context);
  final changed = receipt['changed'] as int,
      skipped = receipt['skipped'] as int;
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        '已复制到 $changed 张照片${skipped == 0 ? '' : '，$skipped 张已有相同设置'}',
      ),
      duration: const Duration(seconds: 5),
      persist: false,
      showCloseIcon: true,
      action: changed == 0
          ? null
          : SnackBarAction(
              label: '撤销',
              onPressed: () async {
                if (isCurrent?.call() == false) return;
                try {
                  final result = await core.call('photo.copyUndo', {
                    'owner': owner,
                    'receipt': receipt['receipt'],
                  });
                  if (messenger.mounted && isCurrent?.call() != false) {
                    messenger.showSnackBar(
                      SnackBar(
                        content: Text(
                          '已撤销 ${result['restored']} 张${result['keptNewer'] == 0 ? '' : '，其余照片保留了后续修改'}',
                        ),
                      ),
                    );
                  }
                } catch (failure) {
                  if (messenger.mounted) {
                    messenger.showSnackBar(SnackBar(content: Text('$failure')));
                  }
                }
              },
            ),
    ),
  );
}

class CopyAdjustmentsPage extends StatefulWidget {
  const CopyAdjustmentsPage({
    super.key,
    required this.state,
    required this.source,
    required this.recipe,
    required this.owner,
    this.isCurrent,
  });
  final AppState state;
  final Photo source;
  final Json recipe;
  final String owner;
  final bool Function()? isCurrent;
  @override
  State<CopyAdjustmentsPage> createState() => _CopyAdjustmentsPageState();
}

class _CopyAdjustmentsPageState extends State<CopyAdjustmentsPage>
    with WidgetsBindingObserver {
  late final List<Photo> targets = widget.state.photos
      .where(
        (photo) =>
            photo.path != widget.source.path && photo.info['raw'] != true,
      )
      .toList();
  final Set<String> selected = {};
  final Map<String, Json> phoneSelected = {};
  final ScrollController scroll = ScrollController();
  final GlobalKey albumAnchor = GlobalKey();
  List<Json> phonePhotos = [], albums = [];
  bool phone = false, loadingPhone = false, morePhone = false;
  bool stopped = false, canAsk = true;
  String access = 'none', album = '';
  String? phoneError;
  int phoneGeneration = 0, nextOffset = 0;
  int get selectedCount => selected.length + phoneSelected.length;
  List<String> get visibleIds => phone
      ? phonePhotos.map((row) => row['id'] as String).toList()
      : targets.map((photo) => photo.path).toList();
  bool get allVisibleSelected =>
      visibleIds.isNotEmpty &&
      visibleIds.every(
        (id) => phone ? phoneSelected.containsKey(id) : selected.contains(id),
      );
  String phase = '正在复制调色';
  bool basic = true, curves = true, colour = true, busy = false;
  late bool preset = hasPreset;
  bool get hasPreset => (widget.recipe['presetId'] as String? ?? '').isNotEmpty;
  bool get hasScope => preset || basic || curves || colour;
  String get presetSummary {
    if (!hasPreset) return '未使用预设';
    final id = widget.recipe['presetId'];
    final matches = widget.state.presets.where((item) => item.id == id);
    final name = matches.isEmpty ? '当前预设' : matches.first.name;
    return '$name · ${widget.recipe['strength'] ?? 100}%';
  }

  String? error, job;
  double progress = 0;
  StreamSubscription<dynamic>? events;
  bool get current =>
      mounted &&
      widget.isCurrent?.call() != false &&
      widget.state.session['logoutPending'] != true &&
      (widget.state.session['user']?['id'] as String? ?? '') == widget.owner;

  void ownerChanged() {
    if (current || !mounted) return;
    if (job != null) unawaited(widget.state.core.cancel(job!));
    setState(() {
      selected.clear();
      phoneSelected.clear();
      phoneGeneration++;
      targets.clear();
      busy = false;
      error = '照片或账号已变化，请返回重新打开。';
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scroll.addListener(loadNearEnd);
    widget.state.addListener(ownerChanged);
    events = HueviaCore.progress.listen((event) {
      final value = object(event);
      if (mounted &&
          job != null &&
          value['jobId'] == job &&
          value['progress'] is num) {
        setState(() => progress = (value['progress'] as num).toDouble());
      }
    }, onError: (_) {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scroll.dispose();
    phoneGeneration++;
    widget.state.removeListener(ownerChanged);
    unawaited(events?.cancel());
    if (job != null) unawaited(widget.state.core.cancel(job!));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && phone && !busy && current) {
      unawaited(readPhoneAccess());
    }
  }

  void loadNearEnd() {
    if (phone &&
        scroll.hasClients &&
        scroll.position.extentAfter < 400 &&
        morePhone &&
        !loadingPhone &&
        phoneError == null &&
        !busy &&
        current) {
      unawaited(loadPhone(next: true));
    }
  }

  Future<void> readPhoneAccess({bool request = false}) async {
    final token = ++phoneGeneration;
    setState(() {
      loadingPhone = true;
      phoneError = null;
    });
    try {
      final result = request
          ? await widget.state.core.galleryPermission()
          : await widget.state.core.call('gallery.access');
      if (!current || token != phoneGeneration) return;
      setState(() {
        access = result['access'] as String? ?? 'none';
        canAsk = result['canAsk'] != false;
        loadingPhone = false;
        if (access == 'none') {
          phonePhotos.clear();
          phoneSelected.clear();
          morePhone = false;
        }
      });
      if (access != 'none') await loadPhone();
    } catch (failure) {
      if (current && token == phoneGeneration) {
        setState(() {
          loadingPhone = false;
          phoneError = '$failure';
        });
      }
    }
  }

  Future<void> loadPhone({bool next = false}) async {
    if (!current ||
        busy ||
        loadingPhone ||
        access == 'none' ||
        (next && !morePhone)) {
      return;
    }
    final token = ++phoneGeneration;
    final offset = next ? nextOffset : 0;
    setState(() {
      loadingPhone = true;
      phoneError = null;
    });
    try {
      final result = await widget.state.core.call('gallery.page', {
        'offset': offset,
        'added': true,
        'oldest': false,
        'refresh': !next,
        'category': 'image',
        'album': album,
        'query': '',
      });
      if (!current || token != phoneGeneration) return;
      final rows = (result['items'] as List? ?? const [])
          .map(object)
          .where(
            (row) =>
                row['id'] is String &&
                row['raw'] != true &&
                row['mediaType'] != 'video' &&
                !widget.state.phonePhotoMatches(widget.source, row),
          );
      setState(() {
        phonePhotos = {
          if (next)
            for (final row in phonePhotos) row['id'] as String: row,
          for (final row in rows) row['id'] as String: row,
        }.values.toList();
        albums = (result['albums'] as List? ?? const []).map(object).toList();
        nextOffset = result['nextOffset'] as int? ?? offset;
        morePhone = result['hasMore'] == true && nextOffset > offset;
        loadingPhone = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) loadNearEnd();
      });
    } catch (failure) {
      if (current && token == phoneGeneration) {
        setState(() {
          loadingPhone = false;
          phoneError = '$failure';
        });
      }
    }
  }

  Future<void> chooseAlbum() async {
    final value = await showPhoneAlbumPicker(
      context,
      anchor: albumAnchor,
      core: widget.state.core,
      albums: albums,
      selected: album,
    );
    if (!current || busy || value == null || value == album) return;
    setState(() {
      album = value;
      phoneGeneration++;
      loadingPhone = false;
      phonePhotos = [];
    });
    await loadPhone();
  }

  void selectVisible() => setState(() {
    if (allVisibleSelected) {
      if (phone) {
        for (final id in visibleIds) {
          phoneSelected.remove(id);
        }
      } else {
        selected.removeAll(visibleIds);
      }
    } else {
      for (final id in visibleIds) {
        if (selectedCount >= 100) break;
        if (phone) {
          phoneSelected[id] = phonePhotos.firstWhere((row) => row['id'] == id);
        } else {
          selected.add(id);
        }
      }
    }
  });

  void checkCopy() {
    if (!current || stopped) throw const AppFailure('复制已取消。');
  }

  Future<Json> copyCall(String operation, Json payload) async {
    checkCopy();
    final identity = 'copy-${DateTime.now().microsecondsSinceEpoch}';
    job = identity;
    try {
      final result = await widget.state.core.call(operation, payload, identity);
      // A completed copy already has a receipt. A late cancel must not hide
      // that result and its undo action after the native transaction committed.
      if (operation == 'photo.copy') {
        if (!current) throw const AppFailure('照片或账号已变化，请返回重新打开。');
      } else {
        checkCopy();
      }
      return result;
    } finally {
      if (job == identity) job = null;
    }
  }

  Future<void> cancelCopy() async {
    stopped = true;
    if (job != null) await widget.state.core.cancel(job!);
  }

  Future<void> apply() async {
    if (!current || busy || selectedCount == 0 || !hasScope) {
      return;
    }
    final phoneRows = phoneSelected.values
        .map((row) => Json.from(row))
        .toList();
    final paths = Set<String>.from(selected);
    setState(() {
      busy = true;
      error = null;
      stopped = false;
      phase = phoneRows.isEmpty ? '正在复制调色' : '正在导入选中的手机照片';
      progress = 0;
    });
    try {
      for (var index = 0; index < phoneRows.length; index++) {
        checkCopy();
        final row = phoneRows[index];
        Photo? photo;
        for (final candidate in widget.state.photos) {
          if (widget.state.phonePhotoMatches(candidate, row) &&
              candidate.info['raw'] != true &&
              await File(candidate.path).exists()) {
            photo = candidate;
            break;
          }
        }
        checkCopy();
        if (photo == null) {
          final imported = await copyCall('gallery.import', {
            'id': row['id'],
            'batchSelection': true,
          });
          final info = await copyCall('media.info', {'path': imported['path']});
          if (info['raw'] == true) {
            throw const AppFailure('RAW 照片请先显影，再复制调色。');
          }
          checkCopy();
          photo = await widget.state.registerPhoto(
            imported['path'] as String,
            imported['name'] as String,
            info,
          );
          checkCopy();
          photo = await widget.state.linkPhonePhoto(photo, row);
        }
        checkCopy();
        if (photo.path != widget.source.path) paths.add(photo.path);
        setState(() => phase = '已准备 ${index + 1}/${phoneRows.length} 张手机照片');
      }
      checkCopy();
      if (paths.isEmpty) throw const AppFailure('请选择来源照片以外的目标照片。');
      setState(() {
        phase = '正在复制调色';
        progress = 0;
      });
      final result = await copyCall('photo.copy', {
        'owner': widget.owner,
        'path': widget.source.path,
        'recipe': widget.recipe,
        'paths': paths.toList(),
        'basic': basic,
        'curves': curves,
        'colour': colour,
        'preset': preset,
      });
      if (mounted && current) {
        setState(() {
          busy = false;
          job = null;
        });
        Navigator.pop(context, result);
      }
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          job = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('复制调色')),
      body: !current
          ? const Center(child: Text('照片或账号已变化，请返回重新打开。'))
          : SafeArea(
              child: CustomScrollView(
                controller: scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              SizedBox.square(
                                dimension: 72,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: albumSelectionThumbnail(
                                    widget.state.core,
                                    {
                                      ...widget.source.info,
                                      'id': widget.source.path,
                                    },
                                    phone: false,
                                    state: widget.state,
                                    recipe: widget.recipe,
                                    owner: widget.owner,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '来源照片',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelMedium,
                                    ),
                                    Text(
                                      widget.source.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      presetSummary,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: HuePalette.of(context).secondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final twoColumns =
                                  constraints.maxWidth >= 320 &&
                                  MediaQuery.textScalerOf(context).scale(14) <=
                                      18;
                              final width = twoColumns
                                  ? (constraints.maxWidth - 8) / 2
                                  : constraints.maxWidth;
                              Widget option(
                                String label,
                                bool value,
                                ValueChanged<bool>? changed,
                              ) => SizedBox(
                                width: width,
                                child: CheckboxListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  title: Text(label),
                                  value: value,
                                  onChanged: busy || changed == null
                                      ? null
                                      : (value) => changed(value!),
                                ),
                              );
                              return Wrap(
                                spacing: 8,
                                children: [
                                  option(
                                    '预设与强度',
                                    preset,
                                    hasPreset
                                        ? (value) =>
                                              setState(() => preset = value)
                                        : null,
                                  ),
                                  option(
                                    '基础调节与去灰',
                                    basic,
                                    (value) => setState(() => basic = value),
                                  ),
                                  option(
                                    '四通道曲线',
                                    curves,
                                    (value) => setState(() => curves = value),
                                  ),
                                  option(
                                    'HSL 与调色盘',
                                    colour,
                                    (value) => setState(() => colour = value),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 8),
                          Text(
                            preset
                                ? '同步预设与强度，保留目标照片的构图、边框与局部编辑。'
                                : '保留目标照片原有预设与强度、构图、边框和局部编辑。',
                            style: TextStyle(
                              color: HuePalette.of(context).secondary,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Row(
                            children: [
                              Expanded(
                                child: Text('选择目标照片 · $selectedCount/100'),
                              ),
                              if (visibleIds.isNotEmpty)
                                TextButton(
                                  onPressed: busy ? null : selectVisible,
                                  child: Text(
                                    allVisibleSelected ? '取消全选' : '选择本页',
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          CapsuleSwitch(
                            labels: const ['应用相册', '手机相册'],
                            selected: phone ? 1 : 0,
                            enabled: !busy,
                            onSelected: (value) {
                              setState(() => phone = value == 1);
                              if (phone && phonePhotos.isEmpty) {
                                unawaited(readPhoneAccess());
                              }
                            },
                          ),
                          const SizedBox(height: 12),
                          if (phone) ...[
                            Text(
                              '手机照片会先导入应用相册，套用后可导出；不会覆盖手机原图。',
                              style: TextStyle(
                                color: HuePalette.of(context).secondary,
                              ),
                            ),
                            if (access != 'none')
                              Row(
                                children: [
                                  Expanded(
                                    child: TextButton.icon(
                                      key: albumAnchor,
                                      onPressed: busy || loadingPhone
                                          ? null
                                          : chooseAlbum,
                                      icon: const Icon(Icons.expand_more),
                                      label: Text(
                                        albums
                                                .where(
                                                  (row) => row['id'] == album,
                                                )
                                                .map(
                                                  (row) =>
                                                      row['name'] as String,
                                                )
                                                .firstOrNull ??
                                            '全部相册',
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '刷新手机相册',
                                    onPressed: busy || loadingPhone
                                        ? null
                                        : readPhoneAccess,
                                    icon: const Icon(Icons.refresh),
                                  ),
                                ],
                              ),
                            if (access == 'limited')
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => readPhoneAccess(request: true),
                                child: const Text('当前仅显示已允许访问的照片 · 管理访问权限'),
                              ),
                            if (access == 'none' && !loadingPhone) ...[
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 16),
                                child: Text('允许访问手机照片后，即可查看缩略图并多选。'),
                              ),
                              if (canAsk)
                                OutlinedButton(
                                  onPressed: busy
                                      ? null
                                      : () => readPhoneAccess(request: true),
                                  child: const Text('允许访问手机照片'),
                                )
                              else
                                const Text('请在系统设置中允许 Huevia 访问照片，然后返回此页。'),
                            ],
                            if (access != 'none' &&
                                !loadingPhone &&
                                phonePhotos.isEmpty &&
                                phoneError == null)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 24),
                                child: Text('此相册暂无可复制调色的图片。RAW 请先显影。'),
                              ),
                          ],
                          if (!phone && targets.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 24),
                              child: Text('还没有其他可编辑照片。可先导入照片，或将 RAW 显影至编辑器。'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    sliver: SliverGrid.builder(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 200,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                            childAspectRatio: .82,
                          ),
                      itemCount: phone ? phonePhotos.length : targets.length,
                      itemBuilder: (context, index) {
                        final row = phone
                            ? phonePhotos[index]
                            : {
                                ...targets[index].info,
                                'id': targets[index].path,
                                'name': targets[index].name,
                              };
                        final id = row['id'] as String;
                        final chosen = phone
                            ? phoneSelected.containsKey(id)
                            : selected.contains(id);
                        final enabled =
                            !busy && (chosen || selectedCount < 100);
                        return _CopyPhotoTile(
                          key: ValueKey('copy-target-$id'),
                          core: widget.state.core,
                          state: widget.state,
                          row: row,
                          phone: phone,
                          selected: chosen,
                          onTap: enabled
                              ? () => setState(() {
                                  if (phone) {
                                    chosen
                                        ? phoneSelected.remove(id)
                                        : phoneSelected[id] = row;
                                  } else {
                                    chosen
                                        ? selected.remove(id)
                                        : selected.add(id);
                                  }
                                })
                              : null,
                        );
                      },
                    ),
                  ),
                  if (phone)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: loadingPhone
                            ? const Center(
                                child: SizedBox.square(
                                  dimension: 24,
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            : phoneError != null
                            ? Column(
                                children: [
                                  Text(phoneError!),
                                  TextButton(
                                    onPressed: busy ? null : readPhoneAccess,
                                    child: const Text('重试读取手机照片'),
                                  ),
                                ],
                              )
                            : morePhone
                            ? TextButton(
                                onPressed: busy
                                    ? null
                                    : () => loadPhone(next: true),
                                child: const Text('继续加载照片'),
                              )
                            : const SizedBox(),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    sliver: SliverToBoxAdapter(
                      child: error == null
                          ? const SizedBox()
                          : Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Text(
                                error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: busy
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(phase),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: progress == 0 ? null : progress,
                    ),
                    TextButton(
                      onPressed: stopped ? null : cancelCopy,
                      child: const Text('取消复制'),
                    ),
                  ],
                )
              : FilledButton(
                  onPressed: selectedCount == 0 || !hasScope || !current
                      ? null
                      : apply,
                  child: Text('应用到 $selectedCount 张照片'),
                ),
        ),
      ),
    ),
  );
}

class _CopyPhotoTile extends StatelessWidget {
  const _CopyPhotoTile({
    super.key,
    required this.core,
    required this.state,
    required this.row,
    required this.phone,
    required this.selected,
    this.onTap,
  });
  final HueviaCore core;
  final AppState state;
  final Json row;
  final bool phone;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HuePalette.of(context);
    return Semantics(
      label: row['name'] as String? ?? '照片',
      checked: selected,
      enabled: onTap != null,
      button: true,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: palette.container),
                      albumSelectionThumbnail(
                        core,
                        row,
                        phone: phone,
                        cacheWidth: 512,
                        state: state,
                      ),
                      if (selected)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: palette.primary,
                              width: 2,
                            ),
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: selected
                                ? palette.primary
                                : const Color(0x66333333),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 1.5),
                          ),
                          child: selected
                              ? HueIcon(
                                  HueIconKind.check,
                                  size: 18,
                                  color: palette.onPrimary,
                                )
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                row['name'] as String? ?? '照片',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
