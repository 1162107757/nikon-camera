import 'package:flutter/material.dart';

import 'camera_connection.dart';
import 'camera_hotspot_discovery.dart';
import 'camera_hotspot_view.dart';
import 'legacy_glass_sheet.dart';
import 'theme.dart';
import 'widgets.dart';

typedef FujifilmWifiChoice = ({String ssid, String password});

Future<FujifilmWifiChoice?> showFujifilmWifiDialog(BuildContext context) {
  var ssid = '', password = '';
  final form = GlobalKey<FormState>();
  return hueDialog<FujifilmWifiChoice>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('选择富士相机 Wi-Fi'),
      content: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('在 X-T20 回放菜单中开启「无线通信」，填写手机 Wi-Fi 列表里显示的相机网络名称。'),
              const SizedBox(height: 14),
              TextFormField(
                decoration: const InputDecoration(labelText: 'Wi-Fi 名称（SSID）'),
                autocorrect: false,
                onChanged: (value) => ssid = value.trim(),
                validator: (_) => ssid.isEmpty ? '请输入相机 Wi-Fi 名称' : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                decoration: const InputDecoration(labelText: 'Wi-Fi 密码（无密码可留空）'),
                obscureText: true,
                autocorrect: false,
                onChanged: (value) => password = value,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
        FilledButton(
          onPressed: () {
            if (form.currentState?.validate() == true) {
              Navigator.pop(dialog, (ssid: ssid, password: password));
            }
          },
          child: const Text('连接热点'),
        ),
      ],
    ),
  );
}

/// Presentation only. The caller retains the bounded, cancellable connection.
class CameraConnectionView extends StatelessWidget {
  const CameraConnectionView({
    super.key,
    required this.usb,
    required this.busy,
    this.closingWiredSession = false,
    required this.usbBusy,
    required this.connected,
    required this.model,
    required this.protocol,
    required this.request,
    required this.error,
    required this.settingsExpanded,
    required this.host,
    required this.port,
    required this.usbPicker,
    required this.usbPrimaryAction,
    required this.transferCard,
    required this.onTransportChanged,
    required this.onProtocol,
    required this.onConnect,
    this.onChooseFujifilmWifi,
    required this.onCancel,
    required this.onSettings,
    required this.onPermissionSettings,
    required this.onReturn,
    required this.onDisconnect,
    required this.onDiagnostics,
    this.phoneHotspot = false,
    this.discovery,
    this.onWifiMode,
    this.onHotspotSearch,
    this.onHotspotAdvanced,
  });
  final bool usb, busy, usbBusy, connected, settingsExpanded;
  final bool closingWiredSession;
  final bool phoneHotspot;
  final CameraHotspotDiscovery? discovery;
  final ValueChanged<bool>? onWifiMode;
  final VoidCallback? onHotspotSearch, onHotspotAdvanced;
  final String model, protocol;
  final String? error;
  final CameraConnectionRequest request;
  final TextEditingController host, port;
  final Widget usbPicker, usbPrimaryAction, transferCard;
  final ValueChanged<bool> onTransportChanged;
  final VoidCallback? onChooseFujifilmWifi;
  final VoidCallback onProtocol,
      onConnect,
      onCancel,
      onSettings,
      onPermissionSettings,
      onReturn,
      onDisconnect,
      onDiagnostics;

  Widget step(
    BuildContext context,
    int number,
    String title,
    String detail, {
    Widget? action,
  }) {
    final p = HuePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 23,
            height: 23,
            alignment: Alignment.center,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: p.outline),
            ),
            child: Text(
              '$number',
              style: TextStyle(fontSize: 11, color: p.secondary),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.6,
                    fontWeight: FontWeight.w500,
                    color: p.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  detail,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.75,
                    color: p.secondary,
                  ),
                ),
                ?action,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> wifiGuide(BuildContext context) => showLegacyGlassSheet<void>(
    context,
    builder: (sheet) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      child: ListView(
        shrinkWrap: true,
        primary: false,
        padding: EdgeInsets.zero,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '连接相机的 Wi-Fi',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: '关闭指引',
                onPressed: () => Navigator.pop(sheet),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            Theme.of(context).platform == TargetPlatform.iOS
                ? '打开 iPhone 的“设置” → “Wi-Fi”，选择相机网络并完成连接，然后返回 Huevia，点击“连接相机”。'
                : '打开手机的系统 Wi-Fi 设置，选择相机网络。完成连接后返回 Huevia，点击“连接相机”。',
            style: const TextStyle(fontSize: 14, height: 1.8),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () => Navigator.pop(sheet),
              child: const Text('知道了'),
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context),
        ios = Theme.of(context).platform == TargetPlatform.iOS;
    final locked = busy || usbBusy;
    final hotspot = !usb && protocol == 'nikon' && phoneHotspot && discovery != null;
    return Scaffold(
      appBar: HueHeader(
        title: '连接相机',
        leading: const Center(
          child: Text(
            '连接相机',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
        ),
        back: true,
        endPadding: 8,
        actions: [
          if (connected)
            IconButton(
              tooltip: '断开相机',
              onPressed: locked ? null : onDisconnect,
              icon: const Icon(Icons.link_off_rounded),
            )
          else
            const SizedBox(width: 48),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 10),
              child: CapsuleSwitch(
                key: const Key('camera-transport'),
                labels: const ['Wi-Fi 无线', 'USB 有线'],
                selected: usb ? 1 : 0,
                height: 58,
                padding: const EdgeInsets.all(5),
                enabled: !locked,
                onSelected: (mode) => onTransportChanged(mode == 1),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 18),
                children: [
                  transferCard,
                  if (!usb && protocol == 'nikon' && onWifiMode != null)
                    CameraWifiMethods(
                      phoneHotspot: phoneHotspot,
                      enabled: !locked,
                      onChanged: onWifiMode!,
                      onBrand: onProtocol,
                    ),
                  if (hotspot)
                    CameraHotspotBody(
                      discovery: discovery!,
                      request: request,
                      connected: connected,
                      error: error,
                      onSearch: onHotspotSearch!,
                      onAdvanced: onHotspotAdvanced!,
                      onDiagnostics: onDiagnostics,
                    )
                  else if (closingWiredSession && !request.busy)
                    const WiredSessionClosingStatus()
                  else if (connected) ...[
                    const SizedBox(height: 30),
                    const Icon(Icons.check_circle_outline, size: 40),
                    const SizedBox(height: 18),
                    Text(model, style: const TextStyle(fontSize: 22)),
                    const SizedBox(height: 12),
                    const Text(
                      '相机已连接。返回上一页继续操作。',
                      style: TextStyle(height: 1.8),
                    ),
                  ] else if (request.busy) ...[
                    const SizedBox(height: 30),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.all(17),
                        decoration: BoxDecoration(
                          color: p.container,
                          borderRadius: BorderRadius.circular(19),
                        ),
                        child: Icon(
                          usb ? Icons.usb : Icons.link_rounded,
                          size: 27,
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        request.phase,
                        style: TextStyle(
                          fontSize: 22,
                          height: 1.5,
                          fontWeight: FontWeight.w600,
                          color: p.ink,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      usb
                          ? '保持数据线连接；查看系统访问提示和相机屏幕，按提示允许连接。'
                          : '保持手机连接相机 Wi-Fi；查看系统授权提示和机身屏幕。',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.8,
                        color: p.secondary,
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      '已用 ${request.elapsedSeconds} 秒 · 可随时取消',
                      style: TextStyle(fontSize: 12, color: p.secondary),
                    ),
                  ] else ...[
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: Semantics(
                          liveRegion: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                error!.contains('超时')
                                    ? Icons.schedule_rounded
                                    : Icons.info_outline,
                                color: Theme.of(context).colorScheme.error,
                                size: 30,
                              ),
                              const SizedBox(height: 14),
                              Text(
                                error!.contains('超时')
                                    ? '连接等待已超时'
                                    : error!.startsWith('已取消')
                                    ? '本次连接已取消'
                                    : '未能连接相机',
                                style: const TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 9),
                              Text(
                                error!,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 1.8,
                                  color: p.secondary,
                                ),
                              ),
                              if (!usb && protocol == 'fujifilm' &&
                                  error!.contains('命令通道连接被拒绝'))
                                const Padding(
                                  padding: EdgeInsets.only(top: 8),
                                  child: Text('请从 X-T20 回放菜单打开「无线通信」。如果机身显示旧手机，按机身提示切换接入设备。'),
                                ),
                              if (!usb && protocol == 'fujifilm' &&
                                  onChooseFujifilmWifi != null)
                                TextButton.icon(
                                  onPressed: locked ? null : onChooseFujifilmWifi,
                                  icon: const Icon(Icons.wifi_rounded, size: 17),
                                  label: const Text('指定相机 Wi-Fi'),
                                ),
                              TextButton(
                                onPressed: onDiagnostics,
                                child: const Text('导出诊断报告'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 28, bottom: 8),
                      child: Center(
                        child: SizedBox(
                          width: 116,
                          height: 90,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Icon(
                                Icons.camera_alt_outlined,
                                size: 76,
                                color: p.ink,
                              ),
                              Positioned(
                                right: 0,
                                top: 0,
                                child: ColoredBox(
                                  color: p.surface,
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(
                                      usb
                                          ? Icons.usb_rounded
                                          : Icons.wifi_rounded,
                                      size: 30,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (usb) ...[
                      step(context, 1, '用数据线连接相机与手机', '使用支持数据传输的线缆，保持相机开启。'),
                      step(
                        context,
                        2,
                        '确认 USB 模式与访问权限',
                        '按系统和机身提示选择支持的照片传输模式，并允许设备访问。',
                      ),
                      const SizedBox(height: 18),
                      usbPicker,
                    ] else ...[
                      step(
                        context, 1,
                        protocol == 'fujifilm' ? '在 X-T20 打开「无线通信」' : '在相机上开启 Wi-Fi',
                        protocol == 'fujifilm' ? '从相机的回放菜单进入，并保持该画面开启。' : '保持机身的无线连接界面开启。',
                      ),
                      step(
                        context,
                        2,
                        '让手机连接相机的 Wi-Fi',
                        onChooseFujifilmWifi != null && protocol == 'fujifilm'
                            ? '可在系统 Wi-Fi 设置中连接，也可以在 Huevia 内指定相机热点。'
                            : '在系统 Wi-Fi 设置中选择相机网络。',
                        action: onChooseFujifilmWifi != null && protocol == 'fujifilm' && error == null
                            ? TextButton(
                                onPressed: locked ? null : onChooseFujifilmWifi,
                                child: const Text('指定相机 Wi-Fi'),
                              )
                            : null,
                      ),
                      step(
                        context,
                        3,
                        '回到 Huevia，开始连接',
                        protocol == 'nikon'
                            ? '机身出现连接提示时，请在相机上确认。'
                            : '机身出现连接提示时，请在相机上确认；当前支持 JPEG 浏览和下载。',
                      ),
                      const SizedBox(height: 24),
                      if (protocol != 'nikon' || onWifiMode == null) Material(
                        color: p.card,
                        borderRadius: BorderRadius.circular(20),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          key: const Key('camera-brand'),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 8,
                          ),
                          onTap: locked ? null : onProtocol,
                          title: const Text(
                            '相机品牌',
                            style: TextStyle(fontSize: 14),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(protocol == 'nikon' ? '尼康' : '富士'),
                              const SizedBox(width: 8),
                              const Icon(Icons.chevron_right, size: 20),
                            ],
                          ),
                        ),
                      ),
                      Center(
                        child: TextButton(
                          onPressed: () => wifiGuide(context),
                          child: const Text(
                            '查看 Wi-Fi 连接指引',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                      if (ios)
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.shield_outlined,
                                size: 15,
                                color: p.secondary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '首次连接请允许“本地网络”访问。',
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.7,
                                    color: p.secondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 12),
                      Divider(height: 1, color: p.outline),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text(
                          '连接设置',
                          style: TextStyle(fontSize: 12),
                        ),
                        trailing: Icon(
                          settingsExpanded
                              ? Icons.expand_less
                              : Icons.chevron_right,
                          size: 18,
                        ),
                        onTap: onSettings,
                      ),
                      if (settingsExpanded) ...[
                        TextField(
                          controller: host,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(labelText: 'IP 地址'),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: port,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '端口'),
                        ),
                        const SizedBox(height: 14),
                      ],
                      if (ios)
                        TextButton(
                          onPressed: locked ? null : onPermissionSettings,
                          child: const Text(
                            '打开本地网络权限设置',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hotspot && discovery!.searching && !request.busy)
                    Text('返回本页后自动搜索，也可重新搜索。', style: TextStyle(fontSize: 12, color: p.secondary))
                  else if (hotspot && !request.busy && !connected)
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        key: const Key('camera-hotspot-connect'),
                        onPressed: locked || discovery!.cameras.isNotEmpty && discovery!.selected == null
                            ? null : discovery!.selected == null ? onHotspotSearch : onConnect,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 54),
                          backgroundColor: p.action, foregroundColor: p.onAction,
                          shape: const StadiumBorder(),
                        ),
                        child: Text(discovery!.cameras.isEmpty ? '重新搜索' : discovery!.selected == null ? '选择相机后连接' : '连接所选相机'),
                      ),
                    )
                  else if (request.busy)
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: onCancel,
                        child: const Text('取消连接'),
                      ),
                    )
                  else if (usb && !connected)
                    usbPrimaryAction
                  else
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        key: const Key('camera-connect'),
                        onPressed: locked
                            ? null
                            : connected
                            ? onReturn
                            : onConnect,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 54),
                          backgroundColor: p.action,
                          foregroundColor: p.onAction,
                          shape: const StadiumBorder(),
                        ),
                        child: Text(
                          busy
                              ? '正在准备连接…'
                              : connected
                              ? '返回继续操作'
                              : error == null
                              ? '连接相机'
                              : '重新连接',
                        ),
                      ),
                    ),
                  if (hotspot && !request.busy && !connected && !discovery!.searching && discovery!.cameras.isEmpty)
                    TextButton(onPressed: () => onWifiMode?.call(false), child: const Text('改用相机热点')),
                  if (connected && !usb && !request.busy) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        key: const Key('camera-reconnect'),
                        onPressed: locked ? null : onConnect,
                        child: const Text('重新连接相机'),
                      ),
                    ),
                  ],
                  if (!hotspot || !discovery!.searching && (request.busy || connected || discovery!.selected != null)) ...[
                  const SizedBox(height: 10),
                  Text(
                    request.busy
                        ? '取消后停止本次连接，保留连接方式。'
                        : connected
                        ? '重新连接会结束当前接收，已保存的照片会保留。'
                        : '连接成功后返回当前功能',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.7,
                      color: p.secondary,
                    ),
                  ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class WiredSessionClosingStatus extends StatelessWidget {
  const WiredSessionClosingStatus({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: const Column(
      children: [
        LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('正在结束传输并关闭 USB 会话…'),
        ),
      ],
    ),
  );
}
