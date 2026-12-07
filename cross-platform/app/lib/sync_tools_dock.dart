import 'package:flutter/material.dart';

import 'camera_selection_download.dart';
import 'floating_tools_dock.dart';

/// The 52dp circular tool entry and the separate camera selection shortcut.
class SyncToolsDock extends StatelessWidget {
  const SyncToolsDock({
    super.key,
    required this.onDownloads,
    required this.onRemote,
    required this.onSlots,
    this.onWorkbench,
    this.onLocation,
    this.downloadActive = false,
    this.downloadRemaining = 0,
    this.selectionCount = 0,
    this.onDownloadSelection,
  });

  final VoidCallback? onDownloads, onRemote, onSlots, onWorkbench, onLocation;
  final bool downloadActive;
  final int downloadRemaining;
  final int selectionCount;
  final VoidCallback? onDownloadSelection;

  @override
  Widget build(BuildContext context) => FloatingToolsDock(
    dockKey: const Key('sync-tools-dock'),
    panelKey: const Key('sync-tools-panel'),
    title: '相机工具',
    badgeCount: downloadRemaining,
    collapsedAccessory: selectionCount > 0
        ? CameraSelectionDownload(
            count: selectionCount,
            onPressed: onDownloadSelection,
          )
        : null,
    tools: [
      FloatingTool(
        Icons.dashboard_outlined,
        '联机工作台',
        onWorkbench,
        key: const Key('sync-tool-workbench'),
        detail: '选片与实时调色',
      ),
      FloatingTool(
        Icons.downloading_rounded,
        '下载队列',
        onDownloads,
        detail: downloadRemaining > 0
            ? '$downloadRemaining 项待完成${downloadActive ? ' · 正在下载' : ''}'
            : '暂无进行中的下载',
      ),
      FloatingTool(
        Icons.camera_alt_outlined,
        '遥控拍照',
        onRemote,
        detail: '全屏取景与拍摄',
      ),
      FloatingTool(
        Icons.grid_view_rounded,
        '相机预设槽位',
        onSlots,
        detail: '查看与写入 C1–C9',
      ),
      if (onLocation != null)
        FloatingTool(
          Icons.location_on_outlined,
          '蓝牙定位同步',
          onLocation,
          detail: '把手机位置发送给相机',
        ),
    ],
  );
}
