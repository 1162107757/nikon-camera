import 'package:flutter/material.dart';

import 'camera_live.dart';
import 'widgets.dart';

String cameraLiveQueueExplanation(CameraLiveQueueBlock reason) =>
    switch (reason) {
      CameraLiveQueueBlock.oldPhoto =>
        '机身还有开拍前标记的待发送照片。处理完队列前面的照片后，新拍照片才会继续传输。',
      CameraLiveQueueBlock.unknownStorage =>
        '队列第一张照片所在的存储卡在开拍前未能核对。处理这张照片后，才会继续传输后面排队的新照片。',
    };

enum _QueueAction { onlyNew, receive }

Future<void> showCameraLiveQueueRecovery({
  required BuildContext context,
  required CameraLive live,
  required CameraLiveQueueIssue issue,
  required bool Function() isCurrent,
}) async {
  if (!isCurrent() || live.working || live.cameraQueueIssue != issue) return;
  final onlyNew = issue.reason == CameraLiveQueueBlock.oldPhoto
      ? '只收接下来拍的照片时，先停止接收，再在相机回放中取消旧照片的发送标记。'
      : '只收接下来拍的照片时，先停止接收，确认相机能读取存储卡，并在机身处理已有待发送标记。';
  final result = await hueDialog<_QueueAction>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('处理机身待发送照片'),
      scrollable: true,
      content: Text(
        '${cameraLiveQueueExplanation(issue.reason)}\n\n'
        '接收待发送照片会先将机身已标记的照片保存到当前项目，可能包括旧照片。若机身有「传送后删除」选项，请先确认它处于关闭状态。\n\n'
        '$onlyNew',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog, _QueueAction.onlyNew),
          child: const Text('停止后只收新拍'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, _QueueAction.receive),
          child: const Text('接收待发送照片'),
        ),
      ],
    ),
  );
  if (result == null || !context.mounted || !isCurrent()) return;
  try {
    if (result == _QueueAction.receive) {
      await live.acceptCameraQueue(issue, canRestart: isCurrent);
      return;
    }
    if (!await live.stopForCameraQueue(issue) ||
        !context.mounted ||
        !isCurrent()) {
      return;
    }
    await hueDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('在相机上处理发送标记'),
        scrollable: true,
        content: Text(
          '可在相机回放中逐张取消发送标记。有该选项的相机可在「设定菜单 → 连接到PC → 选项 → 取消全部选择？」清除全部待发送标记，照片仍留在卡里。\n\n'
          '${issue.reason == CameraLiveQueueBlock.unknownStorage ? '若重新开始仍无法核对存储卡，请选择接收机身待发送。\n\n' : ''}'
          '确认机身「自动发送」已开启，再回到 Huevia 开始边拍边传，保持「接收机身待发送」未勾选。之后拍摄的照片会自动进入队列。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  } catch (error) {
    if (context.mounted && isCurrent()) report(context, error);
  }
}
