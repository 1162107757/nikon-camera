import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'domain.dart';
import 'editor_color_panel.dart';
import 'theme.dart';

class PortraitBatchPage extends StatefulWidget {
  const PortraitBatchPage({
    super.key,
    required this.state,
    required this.source,
    required this.sourceSha,
    required this.recipe,
    required this.sourceFace,
    required this.candidates,
    required this.albumLabel,
    required this.owner,
    required this.isSourceCurrent,
  });

  final AppState state;
  final Photo source;
  final String? sourceSha;
  final Json recipe;
  final int sourceFace;
  final List<Photo> candidates;
  final String albumLabel;
  final String owner;
  final bool Function() isSourceCurrent;

  @override
  State<PortraitBatchPage> createState() => _PortraitBatchPageState();
}

class _PortraitBatchCandidate {
  _PortraitBatchCandidate(this.photo);

  final Photo photo;
  String? identity, analysis, error;
  List<Json> faces = const [];
  int? face, confirmed;
  bool included = false, skipped = false;

  bool get analyzed => analysis != null;
  bool get selected => included && confirmed != null;
}

class _PortraitBatchPageState extends State<PortraitBatchPage> {
  static const _maxSelected = 24;
  static const _accent = Color(0xffffe335);
  static const _surface = Color(0xff17211c);
  static const _panel = Color(0xff222d28);
  static const _line = Color(0xff435249);
  static const _muted = Color(0xffb8c1b9);
  late final List<_PortraitBatchCandidate> candidates = widget.candidates
      .where(
        (photo) =>
            photo.path != widget.source.path && photo.info['raw'] != true,
      )
      .map(_PortraitBatchCandidate.new)
      .toList(growable: false);
  final Set<String> groups = {'tone', 'skin', 'light'};
  _PortraitBatchCandidate? previewing;
  String? analysisJob, writeJob, receipt, message;
  bool busy = false;
  List<Json> sourceFaces = const [];
  List<Json> skippedTargets = const [];
  int get selectedCount =>
      candidates.where((candidate) => candidate.selected).length;
  bool get active =>
      mounted &&
      widget.isSourceCurrent() &&
      widget.state.session['logoutPending'] != true &&
      widget.state.signedInOwner == widget.owner;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(accountChanged);
    unawaited(loadSource());
  }

  void accountChanged() {
    if (active) return;
    final jobs = [analysisJob, writeJob];
    analysisJob = writeJob = null;
    for (final job in jobs.whereType<String>()) {
      unawaited(widget.state.core.cancel(job).catchError((Object _) {}));
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  void dispose() {
    widget.state.removeListener(accountChanged);
    for (final job in [analysisJob, writeJob].whereType<String>()) {
      unawaited(widget.state.core.cancel(job).catchError((Object _) {}));
    }
    super.dispose();
  }

  List<Json> facesOf(Json response) =>
      (object(response['portrait'] ?? {})['faces'] as List? ?? const [])
          .map(object)
          .toList(growable: false);

  Future<void> loadSource() async {
    try {
      final result = await widget.state.core.call('media.retouchDescribe', {
        'path': widget.source.path,
        'owner': widget.owner,
        'localData': widget.recipe['localData'] ?? '',
      });
      if (active) setState(() => sourceFaces = facesOf(result));
    } catch (failure) {
      if (active) setState(() => message = '$failure');
    }
  }

  Future<void> preview(_PortraitBatchCandidate? candidate) async {
    if (!active || busy) return;
    final stopped = analysisJob;
    final job = candidate != null && !candidate.analyzed && receipt == null
        ? 'portrait-batch-face-${DateTime.now().microsecondsSinceEpoch}'
        : null;
    setState(() {
      previewing = candidate;
      analysisJob = job;
      message = null;
      if (candidate != null) candidate.error = null;
    });
    if (stopped != null) {
      unawaited(widget.state.core.cancel(stopped).catchError((Object _) {}));
    }
    if (candidate == null || job == null) return;
    try {
      final draft = await widget.state.core.call('draft.load', {
        'owner': widget.owner,
        'path': candidate.photo.path,
      }, job);
      if (!active || analysisJob != job) return;
      final analyzed = await widget.state.core.call('media.retouchAnalyze', {
        'path': candidate.photo.path,
        'owner': widget.owner,
        'mode': 'face',
        'localData': '',
      }, job);
      if (!active || analysisJob != job) return;
      final identity = draft['sourceSha'] as String? ?? '';
      final localData = analyzed['localData'] as String? ?? '';
      if (identity.isEmpty || localData.isEmpty) {
        throw const AppFailure('没有取得照片分析结果，请重试。');
      }
      setState(() {
        candidate.identity = identity;
        candidate.analysis = localData;
        candidate.faces = facesOf(analyzed);
        candidate.face = candidate.faces.length == 1 ? 0 : null;
      });
    } catch (failure) {
      if (active && analysisJob == job) {
        setState(() => candidate.error = '$failure');
      }
    } finally {
      if (active && analysisJob == job) setState(() => analysisJob = null);
    }
  }

  Future<void> write({bool undo = false}) async {
    if (!active ||
        busy ||
        analysisJob != null ||
        (!undo && (selectedCount == 0 || groups.isEmpty))) {
      return;
    }
    final payload = <String, dynamic>{
      'owner': widget.owner,
      if (undo)
        'receipt': receipt
      else ...{
        'path': widget.source.path,
        if (widget.sourceSha != null && widget.sourceSha!.isNotEmpty)
          'sourceSha': widget.sourceSha,
        'recipe': widget.recipe,
        'sourceFace': widget.sourceFace,
        for (final group in ['tone', 'skin', 'light'])
          group: groups.contains(group),
        'targets': [
          for (final candidate in candidates.where((value) => value.selected))
            {
              'path': candidate.photo.path,
              'analysis': candidate.analysis,
              'face': candidate.confirmed,
              'sourceSha': candidate.identity,
            },
        ],
      },
    };
    if (!undo && jsonEncode(payload).length > 3800000) {
      setState(() => message = '多人照片的分析数据较多，请减少本次选择的照片。');
      return;
    }
    final job = 'portrait-batch-write-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      busy = true;
      writeJob = job;
      message = null;
      skippedTargets = const [];
    });
    try {
      final result = await widget.state.core.call(
        undo ? 'portrait.batchUndo' : 'portrait.batchApply',
        payload,
        job,
      );
      if (!active) return;
      final changed = result['changed'] as int? ?? 0;
      final skipped = result['skipped'] as int? ?? 0;
      final newer = result['keptNewer'] as int? ?? 0;
      setState(() {
        skippedTargets = (result['skippedTargets'] as List? ?? const [])
            .map(object)
            .toList(growable: false);
        receipt = undo || changed == 0 ? null : result['receipt'] as String?;
        message = undo
            ? '已撤销 ${result['restored'] ?? 0} 张${newer > 0 ? '，保留 $newer 张后续修改' : ''}'
            : '已同步 $changed 张${skipped > 0 ? '，跳过 $skipped 张' : ''}';
      });
    } catch (failure) {
      if (active) setState(() => message = '$failure');
    } finally {
      if (active && writeJob == job) {
        setState(() {
          busy = false;
          writeJob = null;
        });
      }
    }
  }

  Widget thumb(Photo photo, {double size = 50}) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Image.file(
      File(photo.path),
      width: size,
      height: size,
      cacheWidth: 176,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => SizedBox.square(
        dimension: size,
        child: const Icon(Icons.image_not_supported_outlined),
      ),
    ),
  );

  Widget heading(String title, [String? note]) => Row(
    children: [
      Expanded(
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      ),
      if (note != null)
        Text(note, style: const TextStyle(color: _muted, fontSize: 12)),
    ],
  );

  Widget section(List<Widget> children) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  bool canInclude(_PortraitBatchCandidate candidate) =>
      candidate.selected || selectedCount < _maxSelected;

  Widget review(_PortraitBatchCandidate candidate) {
    if (candidate.error case final error?) {
      return Row(
        children: [
          Expanded(child: Text(error)),
          TextButton(
            onPressed: () => preview(candidate),
            child: const Text('重试'),
          ),
        ],
      );
    }
    if (analysisJob != null) return const LinearProgressIndicator(minHeight: 2);
    if (!candidate.analyzed) return const SizedBox.shrink();
    if (candidate.faces.isEmpty) {
      return const Text('没有识别到人脸，已排除这张照片。', style: TextStyle(color: _muted));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (candidate.faces.length > 1)
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (var index = 0; index < candidate.faces.length; index++)
                ChoiceChip(
                  label: Text('人物 ${index + 1}'),
                  selected: candidate.face == index,
                  onSelected: (_) => setState(() => candidate.face = index),
                ),
            ],
          ),
        Row(
          children: [
            TextButton(
              onPressed: candidate.face == null || !canInclude(candidate)
                  ? null
                  : () => setState(() {
                      candidate.confirmed = candidate.face;
                      candidate.included = true;
                      candidate.skipped = false;
                    }),
              child: const Text('确认同一人'),
            ),
            TextButton(
              onPressed: () => setState(() {
                candidate.skipped = true;
                candidate.confirmed = null;
                candidate.included = false;
              }),
              child: const Text('跳过'),
            ),
          ],
        ),
      ],
    );
  }

  Widget details() => ListView(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    children: [
      section([
        heading('来源照片', '人物 ${widget.sourceFace + 1}'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: thumb(widget.source),
          title: Text(widget.source.name),
          subtitle: const Text('使用这张的精修参数'),
          onTap: busy || !active ? null : () => preview(null),
        ),
      ]),
      const Divider(color: _line, height: 1),
      section([
        heading('同步项目'),
        Wrap(
          spacing: 7,
          children: [
            for (final (key, label) in [
              ('tone', '肤色'),
              ('skin', '磨皮与纹理'),
              ('light', '面部补光'),
            ])
              FilterChip(
                label: Text(label),
                selected: groups.contains(key),
                labelStyle: TextStyle(
                  color: groups.contains(key) ? _accent : _muted,
                ),
                checkmarkColor: _accent,
                selectedColor: _accent.withValues(alpha: .10),
                onSelected: busy || receipt != null || !active
                    ? null
                    : (selected) => setState(() {
                        if (selected) {
                          groups.add(key);
                        } else {
                          groups.remove(key);
                        }
                      }),
              ),
          ],
        ),
      ]),
      const Divider(color: _line, height: 1),
      section([
        heading(widget.albumLabel, '已选 $selectedCount 张'),
        const SizedBox(height: 5),
        Text(
          selectedCount == _maxSelected
              ? '本次已选满 $_maxSelected 张照片。'
              : '查看照片并确认同一人物后，再同步所选参数。',
          style: const TextStyle(color: _muted, fontSize: 12),
        ),
        if (candidates.isEmpty)
          const ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('没有可同步的人像照片'),
          ),
        for (final skipped in skippedTargets)
          Text(
            '${candidates.where((value) => value.photo.path == skipped['path']).firstOrNull?.photo.name ?? '照片'} · ${skipped['message']}',
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
      ]),
      for (final candidate in candidates) ...[
        ListTile(
          contentPadding: EdgeInsets.zero,
          selected: identical(candidate, previewing),
          selectedColor: _accent,
          leading: thumb(candidate.photo),
          title: Text(
            candidate.photo.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            candidate.skipped
                ? '已跳过'
                : candidate.confirmed != null
                ? '已确认 · 人物 ${candidate.confirmed! + 1}'
                : '待确认',
          ),
          onTap: busy || !active ? null : () => preview(candidate),
          trailing: Checkbox(
            semanticLabel: '选择 ${candidate.photo.name}',
            activeColor: _accent,
            checkColor: _surface,
            value: candidate.selected,
            onChanged:
                !active ||
                    busy ||
                    receipt != null ||
                    candidate.confirmed == null ||
                    !canInclude(candidate)
                ? null
                : (value) => setState(() => candidate.included = value == true),
          ),
        ),
        if (identical(previewing, candidate) && active && receipt == null)
          review(candidate),
        const Divider(color: _line, height: 1),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final target = previewing;
    final faces = target?.faces ?? sourceFaces;
    final selected =
        target?.face ?? (target == null ? widget.sourceFace : null);
    final image = _PortraitBatchPhoto(
      photo: target?.photo ?? widget.source,
      faces: faces,
      selected: selected,
      onFace: target != null && receipt == null && active && !busy
          ? (index) => setState(() => target.face = index)
          : null,
    );
    final controls = Material(
      color: _panel,
      child: Column(
        children: [
          Expanded(child: details()),
          if (busy) const LinearProgressIndicator(minHeight: 2),
          if (message != null || !active)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Text(
                active ? message! : '当前照片或账号已变化，请返回后重试。',
                textAlign: TextAlign.center,
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _accent,
                  foregroundColor: _surface,
                ),
                onPressed: !active || busy || analysisJob != null
                    ? null
                    : receipt != null
                    ? () => write(undo: true)
                    : selectedCount == 0 || groups.isEmpty
                    ? null
                    : write,
                child: Text(
                  receipt != null
                      ? '撤销本次同步'
                      : selectedCount == 0
                      ? '同步精修'
                      : '同步精修 · $selectedCount 张',
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return Theme(
      data: hueviaTheme(Brightness.dark, home: false),
      child: PopScope(
        canPop: !busy,
        child: Scaffold(
          backgroundColor: _surface,
          body: SafeArea(
            child: Column(
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: EditorToolBackButton(
                    title: '同一人物批量精修',
                    onPressed: busy ? null : () => Navigator.maybePop(context),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, space) =>
                        space.maxWidth > space.maxHeight * 1.2
                        ? Row(
                            children: [
                              Expanded(child: image),
                              SizedBox(
                                width: (space.maxWidth * .43)
                                    .clamp(300, 440)
                                    .toDouble(),
                                child: controls,
                              ),
                            ],
                          )
                        : Column(
                            children: [
                              Expanded(flex: 4, child: image),
                              Expanded(flex: 6, child: controls),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PortraitBatchPhoto extends StatefulWidget {
  const _PortraitBatchPhoto({
    required this.photo,
    required this.faces,
    required this.selected,
    required this.onFace,
  });
  final Photo photo;
  final List<Json> faces;
  final int? selected;
  final ValueChanged<int>? onFace;

  @override
  State<_PortraitBatchPhoto> createState() => _PortraitBatchPhotoState();
}

class _PortraitBatchPhotoState extends State<_PortraitBatchPhoto> {
  late ImageProvider provider;
  ImageStream? stream;
  ImageStreamListener? listener;
  Size? size;

  void observe() {
    if (listener != null) stream?.removeListener(listener!);
    size = null;
    provider = ResizeImage.resizeIfNeeded(
      960,
      null,
      FileImage(File(widget.photo.path)),
    );
    final next = provider.resolve(createLocalImageConfiguration(context));
    stream = next;
    listener = ImageStreamListener((info, _) {
      if (mounted && identical(next, stream)) {
        setState(
          () => size = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          ),
        );
      }
      info.dispose();
    }, onError: (Object _, StackTrace? _) {});
    next.addListener(listener!);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (stream == null) observe();
  }

  @override
  void didUpdateWidget(covariant _PortraitBatchPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photo.path != widget.photo.path) observe();
  }

  @override
  void dispose() {
    if (listener != null) stream?.removeListener(listener!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final original = size;
      final view = original == null
          ? null
          : applyBoxFit(
              BoxFit.contain,
              original,
              constraints.biggest,
            ).destination;
      return Stack(
        fit: StackFit.expand,
        children: [
          Image(
            image: provider,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const Center(child: Text('无法预览照片')),
          ),
          if (view != null)
            Align(
              child: SizedBox(
                width: view.width,
                height: view.height,
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    for (var index = 0; index < widget.faces.length; index++)
                      if (widget.onFace != null || widget.selected == index)
                        faceMarker(index, widget.faces[index], view),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget faceMarker(int index, Json face, Size view) {
    double number(String key, double fallback) =>
        (face[key] as num?)?.toDouble() ?? fallback;
    final selected = widget.selected == index;
    final rx = number('rx', .1).clamp(.02, .5).toDouble(),
        ry = number('ry', .14).clamp(.02, .6).toDouble();
    return Positioned(
      left: (number('cx', .5) - rx) * view.width,
      top: (number('cy', .5) - ry) * view.height,
      width: rx * 2 * view.width,
      height: ry * 2 * view.height,
      child: Semantics(
        button: widget.onFace != null,
        label: '人物 ${index + 1}',
        selected: selected,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onFace == null ? null : () => widget.onFace!(index),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(
                color: selected ? const Color(0xffffe335) : Colors.white70,
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Align(
              alignment: Alignment.topLeft,
              child: ColoredBox(
                color: Color(0xb8000000),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text('${index + 1}'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
