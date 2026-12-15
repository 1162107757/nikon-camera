import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import 'domain.dart';
import 'adjusted_photo_thumbnail.dart';
import 'photo_format.dart';
import 'theme.dart';
import 'legacy_presets.dart';

/// Reuses the album's bounded phone/RAW thumbnail pipeline in batch sheets.
Widget albumSelectionThumbnail(
  HueviaCore core,
  Json row, {
  required bool phone,
  int cacheWidth = 256,
  AppState? state,
  Json? recipe,
  String? owner,
}) {
  final original = phone
      ? GalleryThumbnail(core: core, id: row['id'] as String)
      : row['raw'] == true
      ? _RawThumbnail(core: core, source: row['id'] as String)
      : Image.file(
          File(row['id'] as String),
          fit: BoxFit.cover,
          cacheWidth: cacheWidth,
          errorBuilder: (_, _, _) =>
              const Center(child: Icon(Icons.photo_outlined)),
        );
  return state == null
      ? original
      : AdjustedPhotoThumbnail(
          state: state,
          row: row,
          phone: phone,
          original: original,
          recipe: recipe,
          owner: owner,
          edge: cacheWidth.clamp(128, 512),
        );
}

class PhotoMasonry extends StatelessWidget {
  const PhotoMasonry({
    super.key,
    required this.rows,
    required this.phone,
    required this.core,
    required this.onOpen,
    required this.onLongPress,
    this.onMore,
    this.selected,
    this.edited = const {},
    this.onGroup,
    this.bottomPadding,
    this.loadingMore = false,
    this.pageError,
    this.state,
  });
  final List<Json> rows;
  final bool phone;
  final HueviaCore core;
  final Future<void> Function(Json) onOpen, onLongPress;
  final VoidCallback? onMore;
  final Set<String>? selected;
  final Set<String> edited;
  final void Function(List<Json>)? onGroup;
  final double? bottomPadding;
  final bool loadingMore;
  final String? pageError;
  final AppState? state;

  Widget tile(BuildContext context, Json row, double ratio) {
    final p = HuePalette.of(context);
    final video = row['mediaType'] == 'video';
    final image = albumSelectionThumbnail(
      core,
      row,
      phone: phone,
      state: video ? null : state,
      cacheWidth: 512,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AspectRatio(
        aspectRatio: 1 / ratio,
        child: Semantics(
          container: true,
          excludeSemantics: true,
          onTap: () => onOpen(row),
          onLongPress: () => onLongPress(row),
          label: '${row['name']}${edited.contains(row['id']) ? '，已编辑' : ''}',
          button: true,
          selected: selected?.contains(row['id']),
          child: GestureDetector(
            key: ValueKey('photo-${row['id']}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => onOpen(row),
            onLongPress: () => onLongPress(row),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(17),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  image,
                  if (selected?.contains(row['id']) == true)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(17),
                            border: Border.all(color: p.primary, width: 2),
                          ),
                        ),
                      ),
                    ),
                  if (selected != null && !video)
                    Positioned(
                      right: 9,
                      top: 9,
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected!.contains(row['id'])
                              ? p.primary
                              : const Color(0x66333333),
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                        child: selected!.contains(row['id'])
                            ? HueIcon(
                                HueIconKind.check,
                                size: 16,
                                color: p.onPrimary,
                              )
                            : null,
                      ),
                    ),
                  Positioned(
                    left: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xb3232521),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: edited.contains(row['id']) && !video
                          ? const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.tune_rounded,
                                  color: Colors.white,
                                  size: 14,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  '已编辑',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.3,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              video
                                  ? '视频'
                                  : row['live'] == true
                                  ? '实况'
                                  : row['photo'] is Photo &&
                                        (row['photo'] as Photo)
                                                .info['editingBase'] ==
                                            'RAW_LINEAR_16'
                                  ? 'RAW'
                                  : photoFormatLabel(
                                      filePath: row['id'] as String,
                                      name: row['name'] as String,
                                    ),
                              style: const TextStyle(
                                fontSize: 10,
                                height: 1.3,
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context);
    final columns = MediaQuery.sizeOf(context).width >= 600 ? 4 : 2;
    String day(Json row) {
      final milliseconds = (row['date'] as num?)?.toInt() ?? 0;
      if (milliseconds <= 0) return '日期未知';
      final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
      final now = DateTime.now(),
          today = DateTime(
            DateTime.now().year,
            DateTime.now().month,
            DateTime.now().day,
          );
      final value = DateTime(date.year, date.month, date.day);
      if (value == today) return '今天';
      if (value == today.subtract(const Duration(days: 1))) return '昨天';
      return '${date.year == now.year ? '' : '${date.year}年'}${date.month}月${date.day}日';
    }

    final sections = <(String?, List<Json>, int)>[];
    for (var first = 0; first < rows.length;) {
      final label = day(rows[first]);
      var last = first + 1;
      while (last < rows.length && day(rows[last]) == label) {
        last++;
      }
      sections.add((label, rows.sublist(first, last), last - first));
      for (var offset = first; offset < last; offset += columns * 3) {
        sections.add((
          null,
          rows.sublist(offset, (offset + columns * 3).clamp(0, last)),
          0,
        ));
      }
      first = last;
    }
    return LegacyScrollPagination(
      onMore: onMore,
      loading: loadingMore,
      error: pageError,
      child: ListView.builder(
        addSemanticIndexes: false,
        padding: EdgeInsets.fromLTRB(
          15,
          0,
          15,
          bottomPadding ?? 112 + hueNavigationInset(context),
        ),
        itemCount: sections.length + (onMore == null && !loadingMore ? 0 : 1),
        itemBuilder: (context, block) {
          if (block == sections.length) {
            return LegacyPageStatus(
              loading: loadingMore,
              error: pageError,
              onRetry: onMore,
            );
          }
          final section = sections[block];
          if (section.$1 != null) {
            return Padding(
              padding: const EdgeInsets.only(left: 8, top: 6),
              child: SizedBox(
                height: 48,
                child: Row(
                  children: [
                    Expanded(
                      child: phone
                          ? Row(
                              children: [
                                Text(
                                  section.$1!,
                                  style: TextStyle(
                                    fontSize: 16,
                                    height: 1.35,
                                    fontWeight: FontWeight.w600,
                                    color: p.ink,
                                  ),
                                ),
                                Container(
                                  width: 1,
                                  height: 13,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  color: p.outline,
                                ),
                                Flexible(
                                  child: Text(
                                    '${section.$3} ${section.$2.any((row) => row['mediaType'] == 'video') ? '项' : '张'}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: p.secondary,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              section.$1!,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                fontWeight: FontWeight.bold,
                                color: p.ink,
                              ),
                            ),
                    ),
                    if (selected != null)
                      IconButton(
                        tooltip: '${section.$1}，共 ${section.$3} 张，选择整组',
                        onPressed:
                            section.$2.any((row) => row['mediaType'] != 'video')
                            ? () => onGroup?.call(section.$2)
                            : null,
                        icon: Icon(
                          section.$2
                                  .where((row) => row['mediaType'] != 'video')
                                  .every((row) => selected!.contains(row['id']))
                              ? Icons.check_circle
                              : Icons.circle_outlined,
                          size: 21,
                        ),
                      )
                    else if (phone)
                      TextButton(
                        onPressed:
                            section.$2.any((row) => row['mediaType'] != 'video')
                            ? () => onGroup?.call(section.$2)
                            : null,
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(56, 48),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 5,
                          ),
                          decoration: ShapeDecoration(
                            color: p.container,
                            shape: const StadiumBorder(),
                          ),
                          child: Text(
                            '选择',
                            style: TextStyle(fontSize: 13, color: p.ink),
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          phone &&
                                  section.$2.any(
                                    (row) => row['mediaType'] == 'video',
                                  )
                              ? '${section.$3} 项'
                              : '${section.$3} 张照片',
                          style: TextStyle(fontSize: 11, color: p.secondary),
                        ),
                      ),
                  ],
                ),
              ),
            );
          }
          final chunk = section.$2;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var col = 0; col < columns; col++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: Column(
                          children: [
                            for (
                              var index = col;
                              index < chunk.length;
                              index += columns
                            )
                              tile(
                                context,
                                chunk[index],
                                (col.isEven
                                    ? [1.45, .93, 1.14]
                                    : [1.14, 1.45, .93])[(index ~/ columns) %
                                    3],
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

final _thumbnailQueues = Expando<Future<void>>();

Future<String?> _queueThumbnail(
  HueviaCore core,
  Future<String?> Function() load,
) {
  final previous = _thumbnailQueues[core] ?? Future<void>.value();
  final result = previous.then((_) => load());
  late final Future<void> tail;
  void release() {
    if (identical(_thumbnailQueues[core], tail)) _thumbnailQueues[core] = null;
  }

  tail = result.then<void>((_) => release(), onError: (_, _) => release());
  _thumbnailQueues[core] = tail;
  return result;
}

Future<String?> loadCatalogRawThumbnail(
  HueviaCore core,
  String source, {
  required bool Function() isCurrent,
}) => _queueThumbnail(core, () async {
  if (!isCurrent()) return null;
  final value = await core.call('media.rawThumbnail', {'path': source});
  final target = value['path'];
  if (target is! String ||
      !path.isWithin(path.join(core.root, 'raw-thumbnails'), target)) {
    throw const AppFailure('RAW 预览路径无效。');
  }
  return target;
});

class _RawThumbnail extends StatefulWidget {
  const _RawThumbnail({required this.core, required this.source});
  final HueviaCore core;
  final String source;
  @override
  State<_RawThumbnail> createState() => _RawThumbnailState();
}

class _RawThumbnailState extends State<_RawThumbnail> {
  late Future<String?> image = load();
  Future<String?> load() => loadCatalogRawThumbnail(
    widget.core,
    widget.source,
    isCurrent: () => mounted,
  );

  @override
  void didUpdateWidget(_RawThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source || oldWidget.core != widget.core) {
      image = load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: image,
    builder: (context, snapshot) => snapshot.data != null
        ? Image.file(
            File(snapshot.data!),
            fit: BoxFit.cover,
            cacheWidth: 384,
            errorBuilder: (_, _, _) => fallback(context),
          )
        : snapshot.connectionState != ConnectionState.done
        ? const Center(
            child: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : fallback(context),
  );
  Widget fallback(BuildContext context) => Tooltip(
    message: 'RAW 预览暂不可用，点按仍可打开原文件',
    child: ColoredBox(
      color: HuePalette.of(context).container,
      child: Center(
        child: HueIcon(
          HueIconKind.file,
          size: 36,
          color: HuePalette.of(context).secondary,
        ),
      ),
    ),
  );
}

class GalleryThumbnail extends StatefulWidget {
  const GalleryThumbnail({super.key, required this.core, required this.id});
  final HueviaCore core;
  final String id;
  @override
  State<GalleryThumbnail> createState() => _GalleryThumbnailState();
}

class _GalleryThumbnailState extends State<GalleryThumbnail> {
  late Future<String?> image = load();
  Future<String?> load() {
    final identity = widget.id;
    final core = widget.core;
    return _queueThumbnail(core, () async {
      if (!mounted || widget.id != identity) return null;
      try {
        return (await core.call('gallery.thumbnail', {'id': identity}))['path']
            as String;
      } catch (_) {
        return null;
      }
    });
  }

  @override
  void didUpdateWidget(covariant GalleryThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) image = load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    key: ValueKey(widget.id),
    future: image,
    builder: (context, snapshot) => snapshot.data == null
        ? ColoredBox(
            color: HuePalette.of(context).container,
            child: Center(
              child: HueIcon(
                HueIconKind.album,
                color: HuePalette.of(context).secondary,
              ),
            ),
          )
        : Image.file(
            File(snapshot.data!),
            fit: BoxFit.cover,
            cacheWidth: 384,
            errorBuilder: (_, _, _) =>
                ColoredBox(color: HuePalette.of(context).container),
          ),
  );
}
