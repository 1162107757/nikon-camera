import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'activation_access.dart';
import 'camera_workbench_layout.dart';
import 'capture_jobs_page.dart';
import 'capture_plans.dart';
import 'creative_workflows.dart';
import 'domain.dart';
import 'versions.dart';

/// The delivery status belongs to this project's selected camera original.
class CaptureWorkbenchDelivery extends StatefulWidget {
  const CaptureWorkbenchDelivery({
    super.key,
    required this.state,
    required this.photo,
    required this.projectId,
    required this.onHold,
    required this.isCurrent,
  });

  final AppState state;
  final Photo photo;
  final String projectId;
  final VoidCallback onHold;
  final bool Function() isCurrent;

  @override
  State<CaptureWorkbenchDelivery> createState() =>
      _CaptureWorkbenchDeliveryState();
}

class _CaptureWorkbenchDeliveryState extends State<CaptureWorkbenchDelivery> {
  late final owner = widget.state.signedInOwner;
  late final ValueListenable<int> changes = captureJobsRevision(widget.state);
  late Future<Json?> receipt;
  bool sharing = false;

  bool get current =>
      mounted && widget.isCurrent() && widget.state.signedInOwner == owner;

  Future<Json?> read() => captureJobForPhoto(
    widget.state,
    widget.photo.path,
    projectId: widget.projectId,
  );

  @override
  void initState() {
    super.initState();
    receipt = read();
    changes.addListener(refresh);
  }

  void refresh() {
    if (current) {
      setState(() {
        receipt = read();
      });
    }
  }

  @override
  void dispose() {
    changes.removeListener(refresh);
    super.dispose();
  }

  bool hasOutput(Json row) =>
      widget.state.photos.any((p) => p.path == row['output']);

  Future<void> share(Json row) async {
    if (!current || sharing) return;
    widget.onHold();
    if (!requireActiveAccess(context, widget.state)) return;
    final version = row['version'],
        output = row['output'],
        token = row['token'];
    setState(() => sharing = true);
    try {
      if (version is! String ||
          version.isEmpty ||
          output is! String ||
          token is! String ||
          row['photo']?['path'] != widget.photo.path ||
          !hasOutput(row)) {
        throw const AppFailure('当前照片的成片已不可用，请查看出片任务。');
      }
      // version.open verifies the bytes against the owner's immutable export.
      final file = await widget.state.core.call('version.open', {
        'owner': owner,
        'id': version,
      });
      if (!current) return;
      final latest = await read();
      if (!mounted || !current) return;
      if (!widget.state.core.businessEnabled) {
        throw const AppFailure('激活状态已变化，请重新打开分享。');
      }
      if (latest?['phase'] != 'complete' ||
          latest?['token'] != token ||
          latest?['version'] != version ||
          latest?['output'] != output ||
          !hasOutput(row) ||
          file['id'] != version ||
          file['sha256'] != p.basenameWithoutExtension(output)) {
        throw const AppFailure('这张照片的成片已变化，请重新选择分享。');
      }
      await shareCheckedJpeg(
        context,
        file['path'] as String,
        captureOutputName(CapturePlan(object(row['plan'])), widget.photo.id),
      );
    } catch (failure) {
      if (mounted && current) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('分享成片失败：$failure')));
      }
    } finally {
      if (mounted) setState(() => sharing = false);
    }
  }

  Future<void> open({required bool plans}) async {
    if (!current) return;
    widget.onHold();
    if (!requireActiveAccess(context, widget.state)) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => plans
            ? CapturePlansPage(state: widget.state)
            : CaptureJobsPage(state: widget.state),
      ),
    );
    refresh();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Json?>(
    future: receipt,
    builder: (context, snapshot) {
      final row = snapshot.data;
      final (label, icon) = switch (row?['phase']) {
        'awaitingStar' => ('等待星标', Icons.star_outline_rounded),
        'queued' => ('等待出片', Icons.schedule_rounded),
        'processing' => ('正在出片', Icons.timelapse_rounded),
        'complete' when hasOutput(row!) => (
          sharing ? '准备分享' : '分享成片',
          Icons.share_outlined,
        ),
        'complete' => ('成片已移除', Icons.info_outline),
        'failed' => ('出片失败', Icons.error_outline),
        'canceled' => ('已取消出片', Icons.info_outline),
        _ when snapshot.hasError => ('查看任务', Icons.info_outline),
        _ when snapshot.connectionState != ConnectionState.done => (
          '读取状态',
          Icons.schedule_rounded,
        ),
        _ => ('原片已收', Icons.tune_rounded),
      };
      final ready = row?['phase'] == 'complete' && hasOutput(row!);
      final plans = row == null && !snapshot.hasError;
      final hint = plans
          ? '原片已收 · 设置拍摄方案'
          : ready
          ? '分享当前照片的 JPEG 成片'
          : '查看出片任务';
      return Tooltip(
        message: hint,
        child: TextButton.icon(
          key: const Key('workbench-delivery'),
          onPressed:
              sharing ||
                  row == null &&
                      snapshot.connectionState != ConnectionState.done
              ? null
              : ready
              ? () => share(row)
              : () => open(plans: plans),
          style: TextButton.styleFrom(
            foregroundColor: ready
                ? const Color(0xffffcea9)
                : workbenchMonitorText,
            disabledForegroundColor: workbenchMonitorMuted,
            padding: const EdgeInsets.symmetric(horizontal: 5),
            minimumSize: const Size(40, 32),
            textStyle: const TextStyle(fontSize: 11),
          ),
          icon: Icon(icon, size: 15),
          label: Text(label),
        ),
      );
    },
  );
}
