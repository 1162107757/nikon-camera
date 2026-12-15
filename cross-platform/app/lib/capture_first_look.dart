import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'activation_access.dart';
import 'capture_plans.dart';
import 'creative_workflows.dart';
import 'domain.dart';
import 'latest_preview_queue.dart';
import 'theme.dart';
import 'widgets.dart';
import 'workflow_archive.dart' show workflowId;

Future<bool> openCaptureFirstLook(
  BuildContext context,
  AppState state,
  Photo photo, {
  required String projectId,
}) async {
  if (!requireActiveAccess(context, state)) return false;
  if (photo.info['raw'] == true ||
      !RegExp(r'\.jpe?g$', caseSensitive: false).hasMatch(photo.path)) {
    report(context, '请在工作台选择一张机内 JPEG 定色。');
    return false;
  }
  final route = MaterialPageRoute<bool>(
    builder: (_) => _FirstLookPage(state, photo, projectId),
  );
  final saved = await hueRootPage<bool>(context, route);
  await route.completed;
  return saved == true;
}

class _FirstLookPage extends StatefulWidget {
  const _FirstLookPage(this.state, this.photo, this.projectId);
  final AppState state;
  final Photo photo;
  final String projectId;

  @override
  State<_FirstLookPage> createState() => _FirstLookPageState();
}

typedef _Look = ({String preset, int strength});

class _FirstLookPageState extends State<_FirstLookPage> {
  late final store = CreativeStore(widget.state);
  late List<Preset> presets = widget.state.presets;
  late final queue = LatestPreviewQueue<_Look, Uint8List>(
    isCurrent: (look) => current && look == selection,
    render: renderLook,
    onFrame: (look, bytes, _, _) => setState(() {
      shown = look;
      image = bytes;
      previewError = null;
    }),
    onError: (_, failure, _) => setState(() => previewError = '$failure'),
    discard: (_) async {},
  );
  CapturePlan? expected;
  String presetId = '', sourceSha = '';
  int strength = 100;
  bool loading = true, saving = false, comparing = false, invalid = false;
  String? planError, previewError, saveError, job;
  _Look? shown;
  Uint8List? image;
  _Look get selection => (preset: presetId, strength: strength);
  bool get current =>
      mounted && !invalid && store.current && widget.state.core.businessEnabled;
  bool get hasPreset => presetId.isNotEmpty;
  bool get presetAvailable =>
      !hasPreset || widget.state.presets.any((preset) => preset.id == presetId);
  bool get ready =>
      current &&
      !loading &&
      planError == null &&
      presetAvailable &&
      (!hasPreset || shown == selection && previewError == null);

  @override
  void initState() {
    super.initState();
    widget.state.addListener(refresh);
    unawaited(load());
  }

  void refresh() {
    if (invalid) return;
    if (!store.current || !widget.state.core.businessEnabled) {
      queue.close();
      setState(() {
        invalid = true;
        image = null;
      });
    } else if (!identical(presets, widget.state.presets)) {
      final existed = presets.any((preset) => preset.id == presetId);
      setState(() {
        presets = widget.state.presets;
        if (hasPreset && existed != presetAvailable) requestPreview();
      });
    }
  }

  Future<void> load() async {
    if (!current) return;
    setState(() {
      loading = true;
      planError = saveError = null;
    });
    try {
      final state = widget.state, path = widget.photo.path;
      final plan = await activeCapturePlan(state, projectId: widget.projectId);
      if (!current) return;
      final inspection = await state.core.call('source.inspect', {
        'path': path,
        'owner': store.owner,
      });
      if (!current) return;
      final sha = inspection['sourceSha'];
      if (sha is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) {
        throw const AppFailure('无法核对原片，请返回工作台重新选择 JPEG。');
      }
      setState(() {
        expected = plan;
        sourceSha = sha;
        presetId = plan?.preset ?? '';
        strength = plan?.strength ?? 100;
        loading = false;
        comparing = false;
      });
      requestPreview();
    } catch (failure) {
      if (current) {
        setState(() {
          loading = false;
          planError = '$failure';
        });
      }
    }
  }

  // Always start with an unedited camera JPEG. The capture export worker uses
  // the same neutral recipe before applying its output size and signature.
  Future<Uint8List> renderLook(_Look look, bool interactive) async {
    final core = widget.state.core;
    final root = p.join(core.root, 'previews');
    final id = 'first-look-${workflowId()}';
    job = id;
    try {
      final rendered = await core.call('media.reviewPreview', {
        'path': widget.photo.path,
        'owner': store.owner,
        'expectedSourceSha': sourceSha,
        'recipe': {
          ...Recipe().data,
          'presetId': look.preset,
          'strength': look.strength,
        },
        'snapshot': true,
        'maxEdge': 1024,
      }, id);
      final path = rendered['path'];
      if (path is! String || !p.isWithin(root, path)) {
        throw const AppFailure('未能读取定色预览。');
      }
      final file = File(path);
      try {
        final size = await file.length();
        if (size <= 0 || size > 16 * 1024 * 1024) {
          throw const AppFailure('定色预览文件无效。');
        }
        return await file.readAsBytes();
      } finally {
        try {
          await file.delete();
        } on FileSystemException {
          // A preview retired by the native cache needs no further cleanup.
        }
      }
    } finally {
      if (job == id) job = null;
    }
  }

  void requestPreview() {
    queue.reset();
    previewError = null;
    if (hasPreset && presetAvailable) {
      unawaited(queue.offer(selection, interactive: false));
    } else {
      image = null;
      shown = null;
    }
  }

  Future<void> apply() async {
    if (saving || !ready) return;
    setState(() {
      saving = true;
      saveError = null;
    });
    try {
      await applyCapturePlanLook(
        widget.state,
        projectId: widget.projectId,
        expected: expected,
        presetId: presetId,
        strength: strength,
      );
      if (mounted && current) Navigator.pop(context, true);
    } catch (failure) {
      if (current) setState(() => saveError = '$failure');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(refresh);
    queue.close();
    if (job case final id?) {
      unawaited(widget.state.core.cancel(id).catchError((_) {}));
    }
    super.dispose();
  }

  Widget preview() {
    final original = comparing || !hasPreset;
    return Container(
      key: const Key('first-look-preview'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xff21211f),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (original)
            Image.file(
              File(widget.photo.path),
              cacheWidth: 1024,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const Center(
                child: Text('原片不可用', style: TextStyle(color: Colors.white)),
              ),
            )
          else if (image != null)
            Image.memory(image!, gaplessPlayback: true, fit: BoxFit.contain),
          if (!original &&
              previewError == null &&
              shown != selection &&
              presetAvailable)
            const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }

  Widget photoPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: preview()),
      if (hasPreset) ...[
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, bounds) {
            final font = MediaQuery.textScalerOf(context).scale(15);
            final shortLabels = bounds.maxWidth < font * 8 + 32;
            return SegmentedButton<bool>(
              selected: {comparing},
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(48, 48),
              ),
              segments: [
                ButtonSegment(
                  value: true,
                  tooltip: shortLabels ? '机内原图' : null,
                  label: Text(shortLabels ? '原图' : '机内原图'),
                ),
                ButtonSegment(
                  value: false,
                  tooltip: shortLabels ? '定色效果' : null,
                  label: Text(shortLabels ? '定色' : '定色效果'),
                ),
              ],
              onSelectionChanged: saving
                  ? null
                  : (values) => setState(() => comparing = values.single),
            );
          },
        ),
      ],
    ],
  );

  Widget strengthControl(bool compact) {
    final slider = Slider(
      key: const Key('first-look-strength'),
      min: 0,
      padding: compact ? const EdgeInsets.symmetric(horizontal: 16) : null,
      max: 100,
      divisions: 100,
      value: strength.toDouble(),
      label: '$strength%',
      onChanged: saving
          ? null
          : (value) {
              if (strength == value.round()) return;
              setState(() {
                strength = value.round();
                comparing = false;
                requestPreview();
              });
            },
    );
    final percentage = Text('$strength%');
    if (compact) {
      return Row(
        children: [
          const Text('强度'),
          Expanded(child: SizedBox(height: 48, child: slider)),
          percentage,
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            const Expanded(child: Text('预设强度')),
            percentage,
          ],
        ),
        slider,
      ],
    );
  }

  Widget controls({required bool compact}) {
    final plan = expected;
    final options = {
      '': '保留机内色',
      if (!presetAvailable) presetId: '原方案预设已移除，请重新选择',
      for (final preset in presets) preset.id: preset.name,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(
              top: MediaQuery.textScalerOf(context).scale(7).clamp(8.0, 18.0),
              bottom: 8,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: '后续出片用色',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    border: OutlineInputBorder(),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const Key('first-look-preset'),
                      isExpanded: true,
                      itemHeight: null,
                      value: presetId,
                      selectedItemBuilder: (context) => [
                        for (final name in options.values)
                          SizedBox(
                            height: kMinInteractiveDimension,
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                      ],
                      items: [
                        for (final entry in options.entries)
                          DropdownMenuItem(
                            value: entry.key,
                            enabled: presetAvailable || entry.key != presetId,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(entry.value),
                            ),
                          ),
                      ],
                      onChanged: saving
                          ? null
                          : (value) {
                              if (value == null) return;
                              setState(() {
                                if (!hasPreset &&
                                    value.isNotEmpty &&
                                    strength == 0) {
                                  strength = 100;
                                }
                                presetId = value;
                                comparing = false;
                                saveError = null;
                                requestPreview();
                              });
                            },
                    ),
                  ),
                ),
                if (hasPreset && presetAvailable) ...[
                  const SizedBox(height: 8),
                  strengthControl(compact),
                ],
                if (previewError != null)
                  TextButton(
                    onPressed: () => setState(requestPreview),
                    child: Text('$previewError · 重试预览'),
                  ),
                SizedBox(height: compact ? 4 : 12),
                Text(
                  plan == null
                      ? '本项目将启用「现场出片」，所有新照片按长边 3000 导出，无署名。'
                      : '尺寸和署名沿用「${plan.name}」',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (saveError != null) ...[
                  Text(
                    saveError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  TextButton(onPressed: load, child: const Text('重新读取方案')),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        FilledButton(
          key: const Key('first-look-apply'),
          onPressed: ready && !saving ? apply : null,
          child: Text(saving ? '正在保存' : '用于后续照片', textAlign: TextAlign.center),
        ),
      ],
    );
  }

  Widget workspace(BuildContext context, BoxConstraints bounds) {
    final split = bounds.maxWidth >= 460 && bounds.maxWidth > bounds.maxHeight;
    if (split) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: photoPanel()),
          const SizedBox(width: 16),
          Expanded(child: controls(compact: bounds.maxHeight < 300)),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: bounds.maxHeight * (hasPreset ? .51 : .60),
          child: photoPanel(),
        ),
        const SizedBox(height: 8),
        Expanded(child: controls(compact: bounds.maxHeight < 600)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 500;
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        appBar: HueHeader(
          title: '首张定色',
          compact: compact,
          back: !saving,
          leading: Row(
            children: [
              Text('首张定色', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.photo.name,
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          child: !current
              ? const Center(child: Text('请返回工作台重新打开。'))
              : loading
              ? const Center(child: CircularProgressIndicator())
              : planError != null
              ? Center(
                  child: SingleChildScrollView(
                    child: TextButton(
                      onPressed: load,
                      child: Text('$planError · 重试'),
                    ),
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: compact ? 6 : 10,
                      ),
                      child: LayoutBuilder(builder: workspace),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
