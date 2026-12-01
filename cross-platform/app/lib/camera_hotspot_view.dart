import 'package:flutter/material.dart';

import 'camera_connection.dart';
import 'camera_hotspot_discovery.dart';
import 'legacy_glass_sheet.dart';
import 'theme.dart';

class CameraWifiMethods extends StatelessWidget {
  const CameraWifiMethods({
    super.key,
    required this.phoneHotspot,
    required this.enabled,
    required this.onChanged,
    required this.onBrand,
  });
  final bool phoneHotspot, enabled;
  final ValueChanged<bool> onChanged;
  final VoidCallback onBrand;

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          key: const Key('camera-brand'),
          contentPadding: EdgeInsets.zero,
          title: const Text('相机类型', style: TextStyle(fontSize: 14)),
          trailing: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('尼康'),
              SizedBox(width: 8),
              Icon(Icons.chevron_right),
            ],
          ),
          onTap: enabled ? onBrand : null,
        ),
        Divider(height: 1, color: p.outline),
        const Padding(
          padding: EdgeInsets.only(top: 14, bottom: 6),
          child: Text('连接方式', style: TextStyle(fontSize: 13)),
        ),
        for (final phone in [false, true])
          Semantics(
            selected: phone == phoneHotspot,
            child: Material(
              color: phone == phoneHotspot ? p.container : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              child: ListTile(
                key: Key(phone ? 'camera-phone-hotspot' : 'camera-own-hotspot'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                leading: Icon(
                  phone == phoneHotspot
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  size: 21,
                  color: p.ink,
                ),
                title: Row(
                  children: [
                    Icon(
                      phone ? Icons.phone_iphone : Icons.camera_alt_outlined,
                      size: 23,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            phone ? '手机热点' : '相机热点',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            phone ? '相机连接手机开启的热点' : '手机连接相机的 Wi-Fi',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: p.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                onTap: enabled ? () => onChanged(phone) : null,
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> showHotspotGuide(
  BuildContext context, {
  bool camera = false,
}) => showLegacyGlassSheet<void>(
  context,
  builder: (sheet) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
    child: ListView(
      shrinkWrap: true,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                camera ? '让相机加入手机热点' : '开启手机热点',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              tooltip: '关闭指引',
              onPressed: () => Navigator.pop(sheet),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (camera) ...[
          const Text(
            'Z6 II / Z7 II',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          const Text(
            '首次使用 Huevia 时，在相机「连接到 PC → 网络设定」创建一个新配置，选择手机热点并自动获取地址。机身显示相机名称后，停留在等待配对页面，再到 Huevia 搜索并连接。',
            style: TextStyle(height: 1.8),
          ),
          const SizedBox(height: 14),
          const Text(
            '带 STA 模式的新机型',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          const Text(
            '在「连接智能设备」的 Wi-Fi 设置中选择 STA 模式，加入手机热点。菜单随型号和固件有所不同。',
            style: TextStyle(height: 1.8),
          ),
          const SizedBox(height: 14),
          const Text(
            '在 Huevia 输入机身显示的验证码。在相机上按 OK（J）确认，再回到 Huevia 继续连接。',
            style: TextStyle(height: 1.8),
          ),
        ] else ...[
          const Text('iPhone', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          const Text(
            '设置 → 个人热点，打开「允许其他人加入」。找不到热点时，尝试开启「最大兼容性」。',
            style: TextStyle(height: 1.8),
          ),
          const SizedBox(height: 18),
          const Text('Android', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          const Text(
            '设置 → 个人热点 / 便携式热点。相机找不到热点时，尝试使用 2.4 GHz。',
            style: TextStyle(height: 1.8),
          ),
          const SizedBox(height: 14),
          const Text(
            '让相机加入热点后返回 Huevia，应用会自动搜索相机。',
            style: TextStyle(height: 1.8),
          ),
        ],
        const SizedBox(height: 22),
        FilledButton(
          onPressed: () => Navigator.pop(sheet),
          child: const Text('知道了'),
        ),
      ],
    ),
  ),
);

Future<String?> showHotspotAdvanced(BuildContext context) async {
  final controller = TextEditingController();
  try {
    return await showLegacyGlassSheet<String>(
      context,
      builder: (sheet) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          20 + MediaQuery.viewInsetsOf(sheet).bottom,
        ),
        child: SingleChildScrollView(
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (_, value, _) {
              final address = value.text.trim(),
                  valid = cameraLocalIpv4(value.text.trim());
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '高级设置',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭高级设置',
                        onPressed: () => Navigator.pop(sheet),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const Divider(),
                  const SizedBox(height: 12),
                  const Text(
                    '手动连接',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '自动搜索不到时，可填写相机 IP 地址连接。',
                    style: TextStyle(height: 1.7),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    key: const Key('hotspot-manual-ip'),
                    controller: controller,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: '相机 IP 地址',
                      hintText: '填写相机显示的 IP 地址',
                      helperText: '在相机网络设置中查看。',
                      errorText: address.isNotEmpty && !valid
                          ? '请输入有效的本地 IPv4 地址'
                          : null,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('hotspot-manual-connect'),
                      onPressed: valid
                          ? () => Navigator.pop(sheet, address)
                          : null,
                      style: FilledButton.styleFrom(
                        backgroundColor: HuePalette.of(sheet).action,
                        foregroundColor: HuePalette.of(sheet).onAction,
                        disabledBackgroundColor: HuePalette.of(sheet).container,
                        disabledForegroundColor: HuePalette.of(sheet).secondary,
                      ),
                      child: const Text('使用此地址连接'),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  } finally {
    controller.dispose();
  }
}

class CameraHotspotBody extends StatelessWidget {
  const CameraHotspotBody({
    super.key,
    required this.discovery,
    required this.request,
    required this.connected,
    required this.error,
    required this.onSearch,
    required this.onAdvanced,
    required this.onDiagnostics,
  });
  final CameraHotspotDiscovery discovery;
  final CameraConnectionRequest request;
  final bool connected;
  final String? error;
  final VoidCallback onSearch, onAdvanced;
  final VoidCallback? onDiagnostics;

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!connected && !request.busy) ...[
          const SizedBox(height: 12),
          for (final camera in [false, true])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                camera ? '让相机加入热点' : '开启手机热点',
                style: const TextStyle(fontSize: 14),
              ),
              leading: Text(camera ? '2' : '1'),
              trailing: TextButton(
                onPressed: () async {
                  await showHotspotGuide(context, camera: camera);
                  if (context.mounted) onSearch();
                },
                child: Text(camera ? '相机设置 ›' : '查看方法 ›'),
              ),
            ),
          Divider(height: 1, color: p.outline),
        ],
        const SizedBox(height: 24),
        if (connected)
          const Text('相机已连接，返回上一页继续操作。')
        else if (request.busy) ...[
          const Icon(Icons.camera_alt_outlined, size: 36),
          const SizedBox(height: 16),
          Text(
            request.phase,
            style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          const Text(
            '保持相机加入手机热点。如机身提示确认，请在相机上操作。',
            style: TextStyle(height: 1.8),
          ),
          const SizedBox(height: 16),
          Text(
            '已用 ${request.elapsedSeconds} 秒 · 可随时取消',
            style: TextStyle(color: p.secondary),
          ),
        ] else ...[
          const Text(
            '搜索相机',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          if (discovery.searching) ...[
            const Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 14),
                Expanded(
                  child: Text(
                    '正在搜索相机…',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              '请保持相机亮屏，并连接到手机热点。',
              style: TextStyle(color: p.secondary, height: 1.7),
            ),
            Center(
              child: TextButton(
                onPressed: discovery.stop,
                child: const Text('停止搜索'),
              ),
            ),
          ] else if (discovery.cameras.isNotEmpty) ...[
            Text('找到 ${discovery.cameras.length} 台相机'),
            const SizedBox(height: 10),
            for (final camera in discovery.cameras)
              Material(
                color: p.container,
                borderRadius: BorderRadius.circular(14),
                child: ListTile(
                  title: Text(
                    '${camera['name'] ?? '相机'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('相机服务 · 未连接'),
                  selected: discovery.selected == camera,
                  selectedColor: p.ink,
                  // Selection is local; only the bottom button opens the session.
                  onTap: () => discovery.select(camera),
                  leading: const Icon(Icons.camera_alt_outlined),
                  trailing: Icon(
                    discovery.selected == camera
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  tileColor: p.container,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            Center(
              child: TextButton(onPressed: onSearch, child: const Text('重新搜索')),
            ),
          ] else ...[
            const Icon(Icons.search, size: 30),
            const SizedBox(height: 12),
            Text(
              discovery.searched ? '暂未找到相机' : '准备搜索相机',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            Text(
              discovery.error ?? '请确认相机已加入手机热点。',
              style: TextStyle(color: p.secondary, height: 1.7),
            ),
            const SizedBox(height: 12),
            Text(
              'Z6 II 此方式仍需兼容性验证。',
              style: TextStyle(fontSize: 12, color: p.secondary),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 16),
            Text(
              error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                height: 1.7,
              ),
            ),
            TextButton(
              onPressed: onDiagnostics,
              child: const Text('导出诊断报告'),
            ),
          ],
          const SizedBox(height: 24),
          Divider(height: 1, color: p.outline),
          ListTile(
            key: const Key('hotspot-advanced'),
            contentPadding: EdgeInsets.zero,
            title: const Text('高级设置', style: TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: onAdvanced,
          ),
        ],
      ],
    );
  }
}
