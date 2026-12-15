import 'package:flutter/material.dart';

import 'camera_trial_picker.dart';
import 'camera_trial_store.dart';
import 'domain.dart';
import 'theme.dart';
import 'widgets.dart';

class CameraTrialSection extends StatefulWidget {
  const CameraTrialSection({
    super.key,
    required this.state,
    required this.preset,
  });

  final AppState state;
  final Preset preset;

  @override
  State<CameraTrialSection> createState() => _CameraTrialSectionState();
}

class _CameraTrialSectionState extends State<CameraTrialSection> {
  late final String owner = widget.state.signedInOwner;
  late Future<CameraTrialCollection>? records = load();
  bool opening = false;

  bool get current =>
      mounted &&
      widget.state.signedInOwner == owner &&
      widget.state.session['logoutPending'] != true;

  Future<CameraTrialCollection>? load() {
    final sha = cameraTrialPresetSha(widget.preset);
    if (sha.isEmpty || !current || widget.state.core.root.isEmpty) return null;
    return CameraTrialStore(widget.state).read(sha);
  }

  void reload() {
    if (!mounted) return;
    final next = load();
    setState(() {
      records = next;
    });
  }

  @override
  void initState() {
    super.initState();
    CameraTrialStore.changes.addListener(reload);
  }

  @override
  void didUpdateWidget(CameraTrialSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preset != widget.preset) records = load();
  }

  @override
  void dispose() {
    CameraTrialStore.changes.removeListener(reload);
    super.dispose();
  }

  Future<void> continueTrial(CameraTrialWrite write) async {
    if (opening || !current) return;
    setState(() => opening = true);
    try {
      final saved = await openCameraTrialPicker(context, widget.state, write);
      if (mounted && current && saved) report(context, '试拍已保存到我的实拍');
    } catch (failure) {
      if (mounted && current) report(context, failure);
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  void openSample(CameraTrialSample sample) {
    if (!current) return;
    hueRootPage<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _CameraTrialSamplePage(
          state: widget.state,
          owner: owner,
          sample: sample,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!current || records == null) return const SizedBox.shrink();
    final palette = HuePalette.of(context);
    return FutureBuilder(
      future: records,
      builder: (context, snapshot) {
        final value = snapshot.data;
        final pending = value?.pending;
        return Padding(
          key: const ValueKey('camera-trial-section'),
          padding: const EdgeInsets.only(top: 12, bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '我的实拍',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (value != null)
                    Text(
                      '${value.samples.length} 张',
                      style: TextStyle(color: palette.secondary),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (snapshot.hasError)
                TextButton(onPressed: reload, child: const Text('实拍加载失败，重试'))
              else if (value == null)
                const LinearProgressIndicator(minHeight: 2)
              else if (value.samples.isEmpty)
                Text(
                  '保存机身试拍照片后，可在这里查看。',
                  style: TextStyle(color: palette.secondary),
                )
              else
                for (final sample in value.samples)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                      ),
                      tileColor: palette.container,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(7),
                        child: SizedBox(
                          width: 52,
                          height: 44,
                          child: Image.file(
                            CameraTrialStore(widget.state).fileFor(sample),
                            fit: BoxFit.cover,
                            cacheWidth: 160,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.broken_image_outlined),
                          ),
                        ),
                      ),
                      title: Text(
                        sample.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${sample.write.model} · 拍摄时 ${sample.write.slot}\n'
                        '${_sampleDate(context, sample)}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => openSample(sample),
                    ),
                  ),
              if (pending != null)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                  title: Text(
                    pending.supersededAt == null ? '继续试拍' : '查看覆盖前的试拍',
                  ),
                  subtitle: Text('${pending.model} · ${pending.slot}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: opening ? null : () => continueTrial(pending),
                ),
            ],
          ),
        );
      },
    );
  }
}

String _trialDate(BuildContext context, DateTime? date) {
  if (date == null) return '时间未知';
  final local = date.toLocal();
  final strings = MaterialLocalizations.of(context);
  return '${strings.formatCompactDate(local)} '
      '${strings.formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true)}';
}

String _sampleDate(BuildContext context, CameraTrialSample sample) =>
    sample.capturedAt == null
    ? '保存于 ${_trialDate(context, sample.savedAt)}'
    : _trialDate(context, sample.capturedAt);

class _CameraTrialSamplePage extends StatelessWidget {
  const _CameraTrialSamplePage({
    required this.state,
    required this.owner,
    required this.sample,
  });

  final AppState state;
  final String owner;
  final CameraTrialSample sample;

  @override
  Widget build(BuildContext context) {
    final theme = hueviaTheme(Theme.of(context).brightness, home: false);
    final palette = theme.extension<HuePalette>()!;
    final write = sample.write;
    final imported = write.conversion['sourceSha256'];
    final version = imported is String && imported.length == 64
        ? imported
        : write.presetSha;
    return Theme(
      data: theme,
      child: Scaffold(
        appBar: const HueHeader(title: '试拍样片', back: true),
        body: ListenableBuilder(
          listenable: state,
          builder: (context, _) {
            if (state.signedInOwner != owner ||
                state.session['logoutPending'] == true) {
              return const Center(child: Text('账号已改变，请重新打开预设。'));
            }
            final picture = ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Container(
                color: palette.container,
                constraints: const BoxConstraints(
                  minHeight: 140,
                  maxHeight: 380,
                ),
                child: Image.file(
                  CameraTrialStore(state).fileFor(sample),
                  fit: BoxFit.contain,
                  cacheWidth: 1600,
                  errorBuilder: (_, _, _) =>
                      const Center(child: Text('试拍照片暂不可用')),
                ),
              ),
            );
            return SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, viewport) {
                  final split = cameraTrialSplit(viewport);
                  final details = ListView(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                    children: [
                      if (!split) ...[picture, const SizedBox(height: 12)],
                      Text(
                        sample.filename,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '机内 JPEG',
                        style: TextStyle(color: palette.secondary),
                      ),
                      const SizedBox(height: 10),
                      for (final row in [
                        ('机身', write.model),
                        ('当时槽位', write.slot),
                        ('预设', '${write.presetName} · ${write.format}'),
                        (
                          '导入版本',
                          version.length > 12
                              ? version.substring(0, 12)
                              : version,
                        ),
                        ('拍摄时间', _trialDate(context, sample.capturedAt)),
                      ])
                        ListTile(
                          title: Text(row.$1),
                          subtitle: Text(row.$2),
                          dense: true,
                        ),
                    ],
                  );
                  if (!split) return details;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 0, 12),
                          child: picture,
                        ),
                      ),
                      Expanded(flex: 2, child: details),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}
