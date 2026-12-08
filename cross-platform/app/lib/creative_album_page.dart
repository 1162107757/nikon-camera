import 'match_history_page.dart';
import 'widgets.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'creative_workflows.dart';
import 'domain.dart';
import 'theme.dart';
import 'workflow_analysis.dart';
import 'editor_details.dart';
import 'pending_photo_review.dart';

class CreativeAlbumPage extends StatefulWidget {
  const CreativeAlbumPage({
    super.key,
    required this.state,
    required this.rows,
    required this.phone,
    this.culling = false,
  });
  final AppState state;
  final List<Json> rows;
  final bool phone, culling;
  @override
  State<CreativeAlbumPage> createState() => _CreativeAlbumPageState();
}

class _CreativeAlbumPageState extends State<CreativeAlbumPage> {
  late final session = CreativePhotoSession(
    widget.state,
    widget.rows,
    phone: widget.phone,
  );
  final stats = <int, WorkflowAnalysis>{}, selected = <int>{};
  final errors = <int, String>{};
  final faceNotes = <int, Json>{};
  final groups = <List<int>>[];
  WorkflowFrame? before, after;
  int reference = 0,
      viewing = 0,
      group = 0,
      loaded = 0,
      completed = 0,
      previewRevision = 0;
  double amount = 75, split = .5;
  bool exposure = true,
      wb = true,
      color = true,
      skin = true,
      loading = true,
      applying = false,
      previewing = false,
      detail = false;
  String? error, message;
  bool get current => mounted && !session.closed && session.store.current;
  ToneMatchOptions get options => ToneMatchOptions(
    amount: amount.round(),
    exposure: exposure,
    whiteBalance: wb,
    color: color,
    skin: skin,
  );

  @override
  void initState() {
    super.initState();
    widget.state.addListener(accountChanged);
    unawaited(load());
  }

  void accountChanged() {
    if (!session.store.current && mounted) {
      unawaited(session.batch.cancel());
      setState(() => error = '账号已改变，请关闭后重新选择照片。');
    }
  }

  Future<void> load() async {
    for (var i = 0; i < session.items.length; i++) {
      if (!current) return;
      try {
        final value = await session.analyze(
          session.items[i],
          forCulling: widget.culling,
        );
        if (widget.culling &&
            widget.state.core.platform == 'android' &&
            value.skin.any((x) => x > 0)) {
          try {
            final frame = session.thumbnails[session.items[i]]!;
            faceNotes[i] = await session.batch.call('media.retouchAnalyze', {
              'path': frame.path,
              'owner': session.owner,
              'mode': 'culling',
              'localData': '',
            });
          } catch (_) {
            /* Pixel review remains available when face inference cannot run. */
          }
        }
        if (!current) return;
        setState(() {
          stats[i] = value;
          loaded++;
        });
      } catch (failure) {
        if (!current) return;
        setState(() {
          errors[i] = '$failure';
          loaded++;
        });
      }
    }
    if (!current) return;
    if (widget.culling) {
      for (final i in stats.keys) {
        final previous = groups.isEmpty ? null : groups.last;
        final similar =
            previous != null &&
            previous.length < 12 &&
            workflowHashDistance(stats[previous.first]!.hash, stats[i]!.hash) <=
                18;
        if (similar) {
          previous.add(i);
        } else {
          groups.add([i]);
        }
      }
      for (final values in groups) {
        double score(int i) =>
            stats[i]!.sharpness *
            ((faceNotes[i]?['closedEyes'] as num? ?? 0) > 0 ? .4 : 1);
        values.sort((a, b) => score(b).compareTo(score(a)));
        if (values.isNotEmpty) selected.add(values.first);
      }
    } else if (stats.isNotEmpty) {
      reference = stats.keys.first;
      viewing =
          stats.keys.where((i) => i != reference).firstOrNull ?? reference;
    }
    setState(() {
      loading = false;
      if (stats.isEmpty) error = '未能读取所选照片，请检查原文件后重试。';
    });
    if (!widget.culling && stats.isNotEmpty) unawaited(updatePreview());
  }

  Future<void> updatePreview() async {
    ++previewRevision;
    if (previewing || !current || loading || !stats.containsKey(viewing)) {
      return;
    }
    previewing = true;
    try {
      var accepted = -1;
      while (current && accepted != previewRevision) {
        accepted = previewRevision;
        final index = viewing, ref = reference, opts = options;
        final original = await session.matchBase(session.items[index]);
        final referenceRecipe = await session.recipe(session.items[ref]);
        if (!current) return;
        var next = index == ref
            ? original
            : toneMatchRecipe(
                original,
                referenceRecipe,
                stats[ref]!,
                stats[index]!,
                opts,
              );
        if (opts.color && opts.amount > 0 && index != ref) {
          next = await session.matchedRecipe(index, ref, next);
        }
        final a = await session.preview(session.items[index], original);
        final b = await session.preview(session.items[index], next);
        if (!current) return;
        if (accepted == previewRevision) {
          setState(() {
            before = a;
            after = b;
            error = null;
          });
        }
      }
    } catch (failure) {
      if (current) setState(() => error = '$failure');
    } finally {
      previewing = false;
    }
  }

  Future<void> run() async {
    if (applying || !current) return;
    setState(() {
      applying = true;
      error = message = null;
      completed = 0;
    });
    try {
      if (widget.culling) {
        await session.keepPhotos(selected);
        if (current) {
          setState(
            () => message = selected.isEmpty
                ? '全部照片已标记为待复核，原文件均保留。'
                : '已标星保留 ${selected.length} 张，其余照片标记为待复核，原文件均保留。',
          );
        }
      } else {
        if (stats.length != session.items.length) {
          throw const AppFailure('部分照片未读取成功，请返回并重新选择。');
        }
        await session.applyMatch(reference, options, (done, total) {
          if (current) setState(() => completed = done);
        });
        if (current) {
          setState(
            () => message = '已分别适配 ${session.receipt.length} 张照片，可在编辑器继续调整或导出。',
          );
        }
      }
    } catch (failure) {
      if (current) setState(() => error = '$failure');
    } finally {
      if (current) setState(() => applying = false);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(accountChanged);
    unawaited(session.close());
    super.dispose();
  }

  Widget thumbnail(int i, {bool chooseReference = false}) {
    final frame = session.thumbnails[session.items[i]],
        active = chooseReference ? i == reference : i == viewing;
    return Semantics(
      label:
          '${session.items[i].row['name'] ?? '照片 ${i + 1}'}${i == reference ? '，基准图' : ''}',
      child: Material(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: BorderSide(
            color: active ? HuePalette.of(context).primary : Colors.transparent,
            width: 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: applying || !stats.containsKey(i)
              ? null
              : () {
                  setState(() => chooseReference ? reference = i : viewing = i);
                  if (chooseReference) Navigator.pop(context);
                  unawaited(updatePreview());
                },
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (frame != null)
                Image.file(
                  File(frame.path),
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                )
              else
                const Center(child: Icon(Icons.broken_image_outlined)),
              if (i == reference)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: ColoredBox(
                    color: HuePalette.of(context).primary,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 5),
                      child: Text(
                        '基准',
                        style: TextStyle(fontSize: 10, color: Colors.black),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> selectReference() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('选择基准照片'),
            const SizedBox(height: 14),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .55,
              ),
              child: GridView.builder(
                shrinkWrap: true,
                itemCount: session.items.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                ),
                itemBuilder: (_, i) => thumbnail(i, chooseReference: true),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  Widget matchBody() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              '基准 · ${session.items[reference].row['name'] ?? '照片 ${reference + 1}'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: applying ? null : selectReference,
            child: const Text('更换基准'),
          ),
        ],
      ),
      AspectRatio(
        aspectRatio: 4 / 3,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: LayoutBuilder(
            builder: (_, box) => GestureDetector(
              onHorizontalDragUpdate: (d) => setState(
                () => split = (d.localPosition.dx / box.maxWidth).clamp(0, 1),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (before != null)
                    Image.file(
                      File(before!.path),
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  if (after != null)
                    ClipRect(
                      clipper: _WorkflowSplit(split),
                      child: Image.file(
                        File(after!.path),
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    ),
                  if (before == null)
                    const Center(child: CircularProgressIndicator()),
                  Positioned(
                    left: box.maxWidth * split,
                    top: 0,
                    bottom: 0,
                    child: Container(width: 1, color: Colors.white),
                  ),
                  const Positioned(left: 8, top: 8, child: _PhotoLabel('当前编辑')),
                  const Positioned(right: 8, top: 8, child: _PhotoLabel('同色后')),
                ],
              ),
            ),
          ),
        ),
      ),
      Slider(
        value: split,
        min: 0,
        max: 1,
        onChanged: (v) => setState(() => split = v),
        semanticFormatterCallback: (v) => '前后对比 ${(v * 100).round()}%',
      ),
      SizedBox(
        height: 76,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: session.items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 7),
          itemBuilder: (_, i) => SizedBox(width: 58, child: thumbnail(i)),
        ),
      ),
      const SizedBox(height: 16),
      const Text('根据每张照片分别适配'),
      Wrap(
        spacing: 8,
        children: [
          for (final entry in [
            ('曝光', exposure),
            ('白平衡', wb),
            ('色彩风格', color),
            ('保护肤色', skin),
          ])
            FilterChip(
              label: Text(entry.$1),
              selected: entry.$2,
              onSelected: applying
                  ? null
                  : (v) {
                      setState(() {
                        switch (entry.$1) {
                          case '曝光':
                            exposure = v;
                          case '白平衡':
                            wb = v;
                          case '色彩风格':
                            color = v;
                          case '保护肤色':
                            skin = v;
                        }
                      });
                      unawaited(updatePreview());
                    },
            ),
        ],
      ),
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [const Text('同色程度'), Text('${amount.round()}%')],
      ),
      Slider(
        value: amount,
        max: 100,
        onChanged: applying
            ? null
            : (v) {
                setState(() => amount = v);
                unawaited(updatePreview());
              },
      ),
      Text(
        'RAW 原片保留，调色写入可继续修改的编辑草稿。',
        style: TextStyle(color: HuePalette.of(context).secondary, fontSize: 12),
      ),
    ],
  );
  Widget cullTile(int i, List<int> values, double best) {
    final frame = session.thumbnails[session.items[i]];
    return Material(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected.contains(i)
              ? HuePalette.of(context).primary
              : Colors.transparent,
          width: 2,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: applying
            ? null
            : () => setState(() {
                viewing = i;
                selected.contains(i) ? selected.remove(i) : selected.add(i);
              }),
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (frame != null)
                    Image.file(File(frame.path), fit: BoxFit.cover),
                  Positioned(
                    right: 8,
                    top: 8,
                    child: Icon(
                      selected.contains(i)
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      color: Colors.white,
                      shadows: const [Shadow(blurRadius: 4)],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                children: [
                  Text(
                    session.items[i].row['name'] as String? ?? '照片 ${i + 1}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  Text(
                    (faceNotes[i]?['closedEyes'] as num? ?? 0) > 0
                        ? '疑似闭眼'
                        : i == values.first
                        ? '细节较清楚'
                        : stats[i]!.sharpness < best * .35
                        ? '疑似失焦'
                        : '相似画面',
                    style: TextStyle(
                      fontSize: 11,
                      color: HuePalette.of(context).secondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget cullBody() {
    final values = groups.isEmpty ? <int>[] : groups[group],
        best = values.isEmpty ? 0.0 : stats[values.first]!.sharpness;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '相似照片组 ${groups.isEmpty ? 0 : group + 1} / ${groups.length}',
              ),
            ),
            IconButton(
              tooltip: '上一组',
              onPressed: group > 0 ? () => setState(() => group--) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              tooltip: '下一组',
              onPressed: group + 1 < groups.length
                  ? () => setState(() => group++)
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            childAspectRatio: .9,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
          ),
          itemCount: values.length,
          itemBuilder: (_, index) => cullTile(values[index], values, best),
        ),
        TextButton(
          onPressed: applying
              ? null
              : () async {
                  try {
                    final photo = await session.ensure(session.items[viewing]);
                    final saved = await session.batch.call('draft.load', {
                      'path': photo.path,
                      'owner': session.owner,
                    });
                    if (!mounted || !current) return;
                    await Navigator.of(context, rootNavigator: true).push<void>(
                      MaterialPageRoute(
                        builder: (_) => EditorDetailsPage(
                          state: widget.state,
                          photo: photo,
                          owner: session.owner,
                          recipe: saved['recipe'] is Map
                              ? object(saved['recipe'])
                              : Recipe().data,
                          expectedSourceSha: saved['sourceSha'] as String,
                          isCurrent: () => current,
                        ),
                      ),
                    );
                  } catch (f) {
                    if (current) setState(() => error = '$f');
                  }
                },
          child: const Text('查看所点照片的原图细节'),
        ),
        const SizedBox(height: 8),
        const Text(
          '清晰度与相似度分析仅供参考。所选标星，其余待复核，不删除原片。',
          style: TextStyle(fontSize: 12),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !applying,
    child: Scaffold(
      appBar: AppBar(title: Text(widget.culling ? '智能选片' : '整组同色')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (loading) ...[
              LinearProgressIndicator(value: loaded / session.items.length),
              const SizedBox(height: 12),
              Text('读取照片 $loaded / ${session.items.length}'),
            ] else if (stats.isNotEmpty)
              widget.culling ? cullBody() : matchBody(),
            if (errors.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '${errors.length} 张未读取成功：${errors.values.first}',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  message!,
                  style: TextStyle(color: HuePalette.of(context).primary),
                ),
              ),
            if (widget.culling && message != null)
              TextButton.icon(
                onPressed: applying || !current
                    ? null
                    : () async {
                        await Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                PendingPhotoReviewPage(state: widget.state),
                          ),
                        );
                      },
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('查看待复核'),
              ),
            if (!loading) ...[
              const SizedBox(height: 18),
              FilledButton(
                onPressed:
                    applying ||
                        !session.store.current ||
                        stats.isEmpty ||
                        (!widget.culling && stats.length < 2)
                    ? null
                    : run,
                child: Text(
                  applying
                      ? '正在处理 $completed / ${session.items.length - 1}'
                      : widget.culling
                      ? selected.isEmpty
                            ? '全部标记待复核'
                            : '保留所选 ${selected.length} 张'
                      : '应用到其余 ${math.max(0, session.items.length - 1)} 张',
                ),
              ),
              if (!widget.culling)
                TextButton(
                  onPressed: applying
                      ? null
                      : () => hueRootPage<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                MatchHistoryPage(state: widget.state),
                          ),
                        ),
                  child: const Text('查看同色记录与结果'),
                ),
              if (!widget.culling && session.receipt.isNotEmpty)
                TextButton(
                  onPressed: applying
                      ? null
                      : () async {
                          setState(() => applying = true);
                          try {
                            final n = await session.undoMatch();
                            if (current) {
                              setState(() => message = '已撤销 $n 张，保留后续发生的新修改。');
                            }
                          } catch (f) {
                            if (current) setState(() => error = '$f');
                          } finally {
                            if (current) setState(() => applying = false);
                          }
                        },
                  child: const Text('撤销本次同色'),
                ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _WorkflowSplit extends CustomClipper<Rect> {
  const _WorkflowSplit(this.ratio);
  final double ratio;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(size.width * ratio, 0, size.width, size.height);
  @override
  bool shouldReclip(_WorkflowSplit old) => old.ratio != ratio;
}

class _PhotoLabel extends StatelessWidget {
  const _PhotoLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xcc202820),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 11),
      ),
    ),
  );
}
