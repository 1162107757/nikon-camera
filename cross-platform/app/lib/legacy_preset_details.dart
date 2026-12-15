import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'camera_trial_details.dart';
import 'domain.dart';
import 'preset_camera_import.dart';
import 'preset_display_name.dart';
import 'preset_format_conversion.dart';
import 'preset_showcase_compare.dart';
import 'profile.dart';
import 'theme.dart';
import 'widgets.dart';
import 'community.dart';

class LegacyPresetDetails extends StatefulWidget {
  const LegacyPresetDetails({
    super.key,
    required this.state,
    required this.preset,
    required this.onShare,
    required this.onCategory,
    required this.onRemove,
    this.onSaved,
    this.focusCommentId = '',
  });
  final AppState state;
  final Preset preset;
  final String focusCommentId;
  final VoidCallback onShare, onCategory, onRemove;
  final VoidCallback? onSaved;
  @override
  State<LegacyPresetDetails> createState() => _LegacyPresetDetailsState();
}

class _LegacyPresetDetailsState extends State<LegacyPresetDetails> {
  bool pinning = false, importing = false, saving = false;
  final trialSection = GlobalKey();
  late bool pinned = widget.preset.pinned;
  Future<void> togglePin() async {
    if (pinning) return;
    setState(() => pinning = true);
    try {
      await widget.state.pinPreset(widget.preset, !pinned);
      if (mounted) setState(() => pinned = !pinned);
    } catch (failure) {
      if (mounted) report(context, failure);
    } finally {
      if (mounted) setState(() => pinning = false);
    }
  }

  Future<void> importToCamera() async {
    if (importing || saving) return;
    final state = widget.state, preset = widget.preset;
    final owner = state.session['user']?['id'] as String? ?? '';
    bool current() =>
        mounted &&
        identical(state, widget.state) &&
        identical(preset, widget.preset) &&
        state.session['logoutPending'] != true &&
        (state.session['user']?['id'] as String? ?? '') == owner;
    if (!current()) return;
    setState(() => importing = true);
    try {
      final saved = await openPresetCameraImport(
        context,
        state,
        preset: preset,
        owner: owner,
      );
      final section = trialSection.currentContext;
      if (current() && saved && section != null && section.mounted) {
        await Scrollable.ensureVisible(
          section,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: const Duration(milliseconds: 180),
        );
      }
    } catch (failure) {
      if (mounted && current()) report(context, failure);
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  Future<void> saveOnline() async {
    if (saving || importing) return;
    final state = widget.state, preset = widget.preset;
    setState(() => saving = true);
    String? owner;
    bool current() =>
        identical(state, widget.state) &&
        identical(preset, widget.preset) &&
        ModalRoute.isCurrentOf(context) != false &&
        (owner == null || owner == state.signedInOwner);
    try {
      owner = await signInForPresetSave(context, state);
      if (!mounted || owner == null || !current()) return;
      await state.downloadOnlinePreset(preset, owner);
      if (!mounted || !current()) return;
      await state.refreshLibrary();
      if (!mounted || !current()) return;
      report(context, '已保存到我的预设');
      widget.onSaved?.call();
    } catch (failure) {
      if (mounted && current()) report(context, failure);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  late final Future<Json> inspection = widget.preset.online
      ? Future.value({})
      : widget.state.core.call('library.inspect', {'id': widget.preset.id});
  @override
  Widget build(BuildContext context) {
    final theme = hueviaTheme(Theme.of(context).brightness, home: false);
    final palette = theme.extension<HuePalette>()!;
    final preset = widget.preset;
    return Theme(
      data: theme,
      child: Scaffold(
        appBar: const HueHeader(title: '预设详情', back: true),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    AspectRatio(
                      aspectRatio: 1.25,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(26),
                        child: PresetShowcaseCompare(
                          preset: preset,
                          core: widget.state.core,
                          owner:
                              widget.state.session['user']?['id'] as String? ??
                              '',
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 20, bottom: 4),
                      child: PresetDisplayName(
                        state: widget.state,
                        preset: preset,
                        maxLines: null,
                        copyCameraName: true,
                        style: TextStyle(
                          fontSize: 24,
                          height: 1.17,
                          fontWeight: FontWeight.bold,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    if (preset.description.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          preset.description,
                          style: const TextStyle(fontSize: 15, height: 1.4),
                        ),
                      ),
                    if (Theme.of(context).platform == TargetPlatform.android)
                      CameraTrialSection(
                        key: trialSection,
                        state: widget.state,
                        preset: preset,
                      ),
                    if (presetConversionFormats.contains(preset.format))
                      Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 6),
                        child: Material(
                          color: palette.primaryContainer,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(color: palette.outline),
                          ),
                          child: ListTile(
                            key: preset.online
                                ? const ValueKey('preset-detail-convert-camera')
                                : null,
                            leading: Icon(
                              Icons.swap_horiz_rounded,
                              color: palette.onPrimaryContainer,
                            ),
                            title: Text(
                              preset.online ? '转换后导入相机' : '转换格式',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              '可转为 ${presetConversionFormats.where((format) => format != preset.format).join(' 或 ')}',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                            onTap: importing || saving
                                ? null
                                : () => hueRootPage<void>(
                                    context,
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          PresetFormatConversionPage(
                                            state: widget.state,
                                            preset: preset,
                                            forCamera: preset.online,
                                          ),
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        height: 48,
                        child: TextButton(
                          style: TextButton.styleFrom(padding: EdgeInsets.zero),
                          onPressed: preset.online ? null : widget.onCategory,
                          child: Text(
                            '分类 · ${preset.category.isEmpty ? '未分类' : preset.category}',
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.primary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!preset.online)
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 16),
                        child: FutureBuilder<Json>(
                          future: inspection,
                          builder: (context, value) {
                            final samples =
                                (value.data?['toneSamples'] as List?)
                                    ?.cast<num>();
                            return Semantics(
                              label:
                                  '色调曲线，${samples == null ? '暂不可用' : '257 个采样点'}',
                              child: SizedBox(
                                height:
                                    188 +
                                    math.max(
                                          0,
                                          MediaQuery.textScalerOf(context)
                                                  .scale(1) -
                                              1,
                                        ) *
                                        86,
                                child: CustomPaint(
                                  painter: _PresetTonePainter(
                                    palette,
                                    preset.format,
                                    samples,
                                    MediaQuery.textScalerOf(context),
                                    value.connectionState ==
                                        ConnectionState.done,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ListTile(
                      leading: const HueIcon(HueIconKind.check),
                      title: Text(preset.online ? '在线预设' : '已保存在手机'),
                      subtitle: Text(
                        preset.online
                            ? widget.state.signedInOwner.isEmpty
                                  ? '登录后可下载并保存到我的预设'
                                  : '下载后可在我的预设中使用'
                            : '原始预设已保留',
                      ),
                      tileColor: palette.container,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    const Divider(height: 24),
                    const ListTile(
                      leading: HueIcon(HueIconKind.camera),
                      title: Text('相机兼容导入'),
                      subtitle: Text('按相机能力与预设格式检查兼容性。'),
                    ),
                    if (!preset.online) ...[
                      ListTile(
                        leading: Icon(
                          pinned ? Icons.push_pin : Icons.push_pin_outlined,
                        ),
                        title: Text(
                          pinning
                              ? '正在保存置顶状态'
                              : pinned
                              ? '取消置顶'
                              : '置顶预设',
                        ),
                        subtitle: const Text('可置顶多个预设，在我的预设中优先显示'),
                        enabled: !pinning,
                        onTap: togglePin,
                      ),
                      TextButton(
                        onPressed: widget.onShare,
                        child: const Text('分享预设文件'),
                      ),
                      TextButton(
                        onPressed: widget.onRemove,
                        child: const Text('删除本地预设'),
                      ),
                    ],
                    PresetDiscussion(
                      state: widget.state,
                      preset: preset,
                      focusCommentId: widget.focusCommentId,
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        '展示样片用于手机近似模拟；相机导入会单独检查可保留的参数，实际效果请试拍确认。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: palette.secondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(26),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: palette.dark
                              ? const [Color(0xfff0e8df), Color(0xffdad0c5)]
                              : const [Color(0xff46413b), Color(0xff27241f)],
                        ),
                      ),
                      child: TextButton(
                        key: const ValueKey('preset-detail-import-camera'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          foregroundColor: palette.dark
                              ? const Color(0xff26211c)
                              : Colors.white,
                        ),
                        onPressed: importing || saving ? null : importToCamera,
                        child: Text(
                          importing ? '正在准备导入' : '导入相机',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    if (preset.online)
                      TextButton(
                        onPressed: importing || saving ? null : saveOnline,
                        child: Text(saving ? '正在保存' : '保存到我的预设'),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          '导入前检查相机能力与槽位',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            color: palette.secondary,
                          ),
                        ),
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
}

class _PresetTonePainter extends CustomPainter {
  const _PresetTonePainter(
    this.palette,
    this.format,
    this.samples,
    this.scaler,
    this.finished,
  );
  final HuePalette palette;
  final String format;
  final List<num>? samples;
  final TextScaler scaler;
  final bool finished;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = palette.card;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      paint,
    );
    void text(
      String label,
      double x,
      double y,
      double size,
      Color color, {
      TextAlign align = TextAlign.left,
      bool bold = false,
    }) {
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontSize: size,
            color: color,
            fontFamily: 'Roboto',
            fontWeight: bold ? FontWeight.w500 : FontWeight.normal,
          ),
        ),
        textScaler: scaler,
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(
          x -
              (align == TextAlign.center
                  ? painter.width / 2
                  : align == TextAlign.right
                  ? painter.width
                  : 0),
          y,
        ),
      );
    }

    text(
      format != 'NCP' ? '手机色调映射' : '色调曲线',
      16,
      14,
      13,
      palette.ink,
      bold: true,
    );
    text(
      format,
      size.width - 16,
      16,
      11,
      palette.secondary,
      align: TextAlign.right,
    );
    if (samples == null) {
      text(
        finished ? '曲线暂不可用' : '正在读取曲线…',
        size.width / 2,
        size.height / 2 - 2,
        12,
        palette.secondary,
        align: TextAlign.center,
      );
      return;
    }
    final growth = math.max(0.0, scaler.scale(1) - 1);
    final plot = Rect.fromLTRB(
      45 + growth * 12,
      47 + growth * 20,
      size.width - 17,
      size.height - 49 - growth * 22,
    );
    paint
      ..color = palette.outline.withAlpha(palette.dark ? 150 : 160)
      ..strokeWidth = .7;
    for (var i = 0; i <= 4; i++) {
      canvas.drawLine(
        Offset(plot.left + plot.width * i / 4, plot.top),
        Offset(plot.left + plot.width * i / 4, plot.bottom),
        paint,
      );
      canvas.drawLine(
        Offset(plot.left, plot.top + plot.height * i / 4),
        Offset(plot.right, plot.top + plot.height * i / 4),
        paint,
      );
    }
    paint
      ..color = palette.secondary.withAlpha(200)
      ..strokeWidth = 1;
    final diagonal = plot.topRight - plot.bottomLeft;
    for (var step = 0.0; step < diagonal.distance; step += 8) {
      canvas.drawLine(
        plot.bottomLeft + diagonal * (step / diagonal.distance),
        plot.bottomLeft +
            diagonal *
                (math.min(step + 4, diagonal.distance) / diagonal.distance),
        paint,
      );
    }
    final curve = Path();
    for (var i = 0; i < samples!.length; i++) {
      final x = plot.left + plot.width * i / (samples!.length - 1),
          y = plot.bottom - plot.height * samples![i];
      if (i == 0) {
        curve.moveTo(x, y.toDouble());
      } else {
        curve.lineTo(x, y.toDouble());
      }
    }
    paint
      ..style = PaintingStyle.stroke
      ..color = palette.primary
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(curve, paint);
    text(
      '255',
      plot.left - 8,
      plot.top - scaler.scale(5),
      9,
      palette.secondary,
      align: TextAlign.right,
    );
    text(
      '0',
      plot.left - 8,
      plot.bottom - scaler.scale(5),
      9,
      palette.secondary,
      align: TextAlign.right,
    );
    text('输出', 16, plot.center.dy - scaler.scale(5), 9, palette.secondary);
    text(
      '0',
      plot.left,
      plot.bottom + 7,
      9,
      palette.secondary,
      align: TextAlign.center,
    );
    text(
      '255',
      plot.right,
      plot.bottom + 7,
      9,
      palette.secondary,
      align: TextAlign.center,
    );
    text(
      '输入',
      plot.center.dx,
      plot.bottom + 7,
      9,
      palette.secondary,
      align: TextAlign.center,
    );
    final legend = size.height - 24,
        left = size.width / 2 - 91,
        right = size.width / 2 + 13;
    canvas.drawLine(
      Offset(left, legend + scaler.scale(5.5)),
      Offset(left + 14, legend + scaler.scale(5.5)),
      paint,
    );
    text('预设曲线', left + 20, legend, 10, palette.secondary);
    paint
      ..color = palette.secondary.withAlpha(200)
      ..strokeWidth = 1;
    for (var x = right; x < right + 14; x += 8) {
      canvas.drawLine(
        Offset(x, legend + scaler.scale(5.5)),
        Offset(math.min(x + 4, right + 14), legend + scaler.scale(5.5)),
        paint,
      );
    }
    text('线性参考', right + 20, legend, 10, palette.secondary);
  }

  @override
  bool shouldRepaint(covariant _PresetTonePainter old) =>
      old.samples != samples ||
      old.palette != palette ||
      old.scaler != scaler ||
      old.finished != finished;
}
