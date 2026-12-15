import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'ai_image_progress.dart';
import 'ai_retouch_api.dart';
import 'ai_retouch_photo.dart';
import 'ai_retouch_sheets.dart';
import 'ai_retouch_templates.dart';
import 'domain.dart';
import 'portrait_zone_ai_pixels.dart';
import 'widgets.dart' show report;

const _accent = Color(0xffffe335);
const _secondary = TextStyle(
  color: Color(0xffc8cdca),
  fontSize: 13,
  height: 1.45,
);

String _message(Object error) => switch (error) {
  AiServiceException e => e.message,
  AppFailure e => e.message,
  _ => '本次精修未完成，已保留原来的效果。',
};

/// Only this explicit action enters the network path. Sliders, draft edits
/// and undo only consume the resulting local patch.
Future<Json?> requestPortraitZoneAi({
  required BuildContext context,
  required AppState state,
  required Photo photo,
  required String owner,
  required Json recipe,
  required String sourceSha,
  required String label,
  required Rect bounds,
  required List<Rect> otherFaces,
  required bool Function() isCurrent,
  Future<AiServiceConfig> Function()? loadConfig,
  AiRetouchApi Function(AiServiceConfig)? createApi,
}) async {
  bool current() =>
      context.mounted &&
      isCurrent() &&
      state.session['logoutPending'] != true &&
      state.signedInOwner == owner;
  if (!current()) return null;
  final source = AiRetouchPhoto(
    core: state.core,
    photo: photo,
    owner: owner,
    recipe: recipe,
    sourceSha: sourceSha,
  );
  final others = List<Rect>.unmodifiable(otherFaces);
  final load = loadConfig ?? AiServiceStore(owner: owner).load;
  try {
    final config = await load();
    if (!context.mounted || !current()) return null;
    if (!config.canGenerate) {
      await showAiServiceSettings(context, owner: owner, state: state);
      return null;
    }
    config.validate();
    final result = await showModalBottomSheet<Json>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      enableDrag: false,
      isDismissible: false,
      backgroundColor: const Color(0xff23322b),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => _ZoneSheet(
        state: state,
        source: source,
        label: label,
        bounds: bounds,
        otherFaces: others,
        current: current,
        config: config,
        loadConfig: load,
        createApi: createApi ?? AiRetouchApi.new,
      ),
    );
    return current() ? result : null;
  } catch (e) {
    if (context.mounted && current()) report(context, _message(e));
    return null;
  }
}

class _ZoneSheet extends StatefulWidget {
  const _ZoneSheet({
    required this.state,
    required this.source,
    required this.label,
    required this.bounds,
    required this.otherFaces,
    required this.current,
    required this.config,
    required this.loadConfig,
    required this.createApi,
  });
  final AppState state;
  final AiRetouchPhoto source;
  final String label;
  final Rect bounds;
  final List<Rect> otherFaces;
  final bool Function() current;
  final AiServiceConfig config;
  final Future<AiServiceConfig> Function() loadConfig;
  final AiRetouchApi Function(AiServiceConfig) createApi;

  @override
  State<_ZoneSheet> createState() => _ZoneSheetState();
}

class _ZoneSheetState extends State<_ZoneSheet> {
  final _text = TextEditingController();
  String? _job, _error, _validation, _task;
  bool _closed = false, _expanded = false, _submitted = false;
  ModalRoute<dynamic>? _route;
  PortraitZoneCrop? _crop;
  AiImageRun? _run;
  AiRetouchApi? _api;
  Uint8List? _reference;

  String get _instruction =>
      '仅对这张局部照片中可见的${widget.label}做自然精修。'
      '保持原图取景、比例和每个部位的位置，保留人物身份、五官形状、瞳色、毛孔、发际线和光影。'
      '不补画遮挡区域，不添加物体、花饰或文字，不改背景及其他部位。'
      '按原构图返回一张正方形照片。局部要求为「${_text.text.trim()}」。';

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_guard);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_route != null) return;
    _route = ModalRoute.of(context);
    if (_guard()) unawaited(_preview());
  }

  bool _guard() {
    if (!mounted || _closed) return false;
    if (widget.current()) return true;
    _cancel();
    final route = _route;
    scheduleMicrotask(() {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    return false;
  }

  void _cancel() {
    if (_closed) return;
    _closed = true;
    _api?.cancel();
    final job = _job;
    if (job != null) {
      unawaited(widget.state.core.cancel(job).catchError((_) {}));
    }
  }

  void _stop() {
    if (!_guard()) return;
    _cancel();
    if (_submitted && _run != null) {
      report(context, '已停止等待。服务商可能仍在处理并计费。');
    }
    Navigator.pop(context);
  }

  @override
  void dispose() {
    widget.state.removeListener(_guard);
    _cancel();
    _text.dispose();
    _crop?.dispose();
    _run?.dispose();
    super.dispose();
  }

  String _startJob() =>
      _job = 'ai-zone-${DateTime.now().microsecondsSinceEpoch}';

  Future<void> _preview() async {
    try {
      final bytes = await widget.source.render(maxEdge: 2048, job: _startJob());
      _job = null;
      if (!_guard()) return;
      final crop = await PortraitZoneCrop.create(
        bytes,
        widget.bounds,
        widget.otherFaces,
      );
      if (!_guard()) return crop.dispose();
      setState(() => _crop = crop);
    } catch (e) {
      _job = null;
      if (_guard()) setState(() => _error = _message(e));
    }
  }

  Future<void> _generate() async {
    final crop = _crop;
    final task = _task;
    if (!_guard() ||
        _run != null ||
        crop == null ||
        (_submitted && task == null)) {
      return;
    }
    try {
      AiTemplateShelf.validatePrompt(_text.text.trim());
    } on AppFailure catch (e) {
      setState(() => _validation = e.message);
      return;
    }
    FocusScope.of(context).unfocus();
    final run = AiImageRun(recovering: task != null);
    setState(() {
      _run = run;
      _error = null;
    });
    final config = widget.config;
    final owner = widget.source.owner;
    bool issued = false, completed = false, received = false;
    try {
      if (task == null) {
        final png = await crop.png();
        if (!_guard()) return;
        // This also checks ownership and the original SHA after confirmation.
        final input = await widget.source.prepare(png, job: _startJob());
        try {
          if (!_guard()) return;
          if (input.width != crop.image.width ||
              input.height != crop.image.height) {
            throw const AppFailure('裁片尺寸已变化，未发送照片。');
          }
          _reference = await input.readVerifiedJpeg();
        } finally {
          _job = null;
          await input.dispose();
        }
      }
      if (!_guard()) return;
      final saved = await widget.loadConfig();
      if (!_guard()) return;
      if (saved.provider != config.provider ||
          saved.baseUrl != config.baseUrl ||
          saved.apiKey != config.apiKey ||
          saved.imageModel != config.imageModel) {
        throw const AppFailure('服务配置已变更，请重新确认。');
      }
      final api = _api = widget.createApi(config);
      run.waitForModel(
        submittingTask: task == null && config.supportsImageTasks,
      );
      void onReceive(int count, int? total) {
        if (_guard()) run.receive(count, total);
      }

      late final Uint8List bytes;
      if (task == null) {
        issued = _submitted = true;
        bytes = await api.generate(
          jpeg: _reference!,
          prompt: _instruction,
          useTask: config.supportsImageTasks,
          onTaskStatus: (status) {
            if (_guard()) run.taskStatus(status);
          },
          onReceive: onReceive,
        );
      } else {
        // This is a user-initiated GET of the very same task. No second POST.
        bytes = await api.recoverImage(taskId: task, onReceive: onReceive);
      }
      received = true;
      if (!_guard()) return;
      run.checkImage();
      final result = await widget.source.prepare(bytes, job: _startJob());
      _job = null;
      late final Json patch;
      try {
        if (!_guard()) return;
        patch = await portraitZonePatch(
          region: crop.region,
          referenceJpeg: _reference!,
          resultJpeg: await result.readVerifiedJpeg(forUpload: false),
          width: result.width,
          height: result.height,
        );
      } finally {
        await result.dispose();
      }
      if (!_guard()) return;
      completed = true;
      _closed = true;
      if (mounted) Navigator.pop(context, patch);
    } catch (e) {
      if (_guard()) {
        setState(() {
          _task = received ? null : task ?? _api?.completedImageTask;
          _error = _message(e);
          if (_task != null) {
            _error = '$_error 仅取回原任务，不会重复生成。';
          } else if (_submitted) {
            _error = '$_error 未重复提交，费用以服务商账单为准。';
          }
          _run = null;
        });
        run.dispose();
      }
    } finally {
      _job = null;
      _api = null;
      if (issued) {
        unawaited(
          recordAiCall(owner: owner, generated: true, success: completed),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final service = config.provider == AiProvider.custom
        ? config.host
        : config.provider.label;
    final model =
        config.provider.imageModels[config.imageModel] ?? config.imageModel;
    return PopScope<Json>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancel();
      },
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'AI 生成 · ${widget.label}',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (_run == null)
                      IconButton(
                        tooltip: '关闭',
                        onPressed: _stop,
                        icon: const Icon(Icons.close, color: _accent),
                      ),
                  ],
                ),
                if (_run != null) ...[
                  AiImageProgress(run: _run!, onStop: _stop),
                  const Text('停止等待后，服务商可能仍在处理并计费。', style: _secondary),
                ] else if (_error != null) ...[
                  Text(
                    _error!,
                    style: _secondary.copyWith(color: const Color(0xffffb4a7)),
                  ),
                  if (_task != null) ...[
                    const SizedBox(height: 12),
                    _action('重新下载'),
                  ],
                ] else if (_crop == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text('正在本机准备裁片…', style: _secondary),
                  )
                else ...[
                  Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: RawImage(
                          image: _crop!.image,
                          width: 96,
                          height: 96,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '$service · $model\n仅发送左侧裁片和指令，调用 1 次，可能计费。',
                          style: _secondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _text,
                    minLines: 1,
                    maxLines: 3,
                    maxLength: 500,
                    onChanged: (_) => setState(() => _validation = null),
                    style: const TextStyle(color: Colors.white),
                    cursorColor: _accent,
                    decoration: InputDecoration(
                      hintText: '想怎么修${widget.label}？',
                      hintStyle: _secondary,
                      counterText: '',
                      filled: true,
                      fillColor: Colors.black26,
                      errorText: _validation,
                      errorMaxLines: 3,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _expanded = !_expanded),
                      style: TextButton.styleFrom(foregroundColor: _accent),
                      child: Text(_expanded ? '收起完整指令' : '查看完整指令'),
                    ),
                  ),
                  if (_expanded)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_instruction, style: _secondary),
                    ),
                  _action('确认生成预览'),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _action(String label) => FilledButton(
    onPressed: _generate,
    style: FilledButton.styleFrom(
      backgroundColor: _accent,
      foregroundColor: Colors.black,
      minimumSize: const Size(48, 48),
    ),
    child: Text(label),
  );
}
