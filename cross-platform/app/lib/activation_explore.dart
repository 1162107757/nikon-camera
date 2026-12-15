import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'app_activation.dart';
import 'theme.dart';

class ActivationExplorePage extends StatelessWidget {
  const ActivationExplorePage({super.key, required this.activation});

  final AppActivation activation;

  static const _features = [
    (
      HueIconKind.adjust,
      '图像编辑',
      'RAW 编辑、人像与同屏试色',
      '调整曝光、曲线和色彩，处理人像与局部细节。编辑 NEF 原片时保留 RAW 调节空间，也可用同屏试色比较预设效果。',
    ),
    (
      HueIconKind.camera,
      '相机连接',
      '浏览相机照片、边拍边传',
      '通过 Wi-Fi 或 USB 连接支持的相机，浏览存储卡照片并接收原片。拍摄时可在联机工作台查看新照片和调色效果。',
    ),
    (
      HueIconKind.album,
      '照片管理',
      '相册、智能选片与批量处理',
      '整理手机与应用相册中的照片，使用智能选片并复核候选照片。多选照片后可复制调色、套用预设或批量导出。',
    ),
    (
      HueIconKind.presets,
      '预设',
      '预设库、格式转换与相机导入',
      '搜索在线预设，管理自己的预设。支持 NCP、NP2、NP3 导入与互转，并可将兼容预设导入相机。',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final palette = HuePalette.of(context);
    final type = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final compact = bounds.maxHeight < 470;
            final action = _ExploreAction(activation: activation);
            return Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                    children: [
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 560),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextButton(
                                  onPressed: () =>
                                      context.go('/explore/update'),
                                  child: const Text('检查更新'),
                                ),
                              ),
                              Semantics(
                                header: true,
                                child: Text(
                                  '探索 Huevia',
                                  style: type.headlineLarge?.copyWith(
                                    color: palette.ink,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '从相机传图，到选片和调色。',
                                style: type.bodyLarge?.copyWith(
                                  color: palette.secondary,
                                ),
                              ),
                              const SizedBox(height: 20),
                              for (final (icon, title, summary, details)
                                  in _features) ...[
                                const Divider(height: 1),
                                ExpansionTile(
                                  tilePadding: const EdgeInsets.symmetric(
                                    vertical: 5,
                                  ),
                                  childrenPadding: const EdgeInsets.fromLTRB(
                                    0,
                                    0,
                                    24,
                                    16,
                                  ),
                                  expandedCrossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  shape: const Border(),
                                  collapsedShape: const Border(),
                                  iconColor: palette.ink,
                                  textColor: palette.ink,
                                  leading: HueIcon(icon, color: palette.ink),
                                  title: Text(title, style: type.titleMedium),
                                  subtitle: Text(
                                    summary,
                                    style: type.bodyMedium?.copyWith(
                                      color: palette.secondary,
                                    ),
                                  ),
                                  children: [
                                    Text(details, style: type.bodyMedium),
                                  ],
                                ),
                              ],
                              const Divider(height: 1),
                              if (compact) ...[
                                const SizedBox(height: 16),
                                action,
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!compact)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
                    child: action,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ExploreAction extends StatelessWidget {
  const _ExploreAction({required this.activation});

  final AppActivation activation;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: activation,
    builder: (context, _) {
      final (label, description, path) = switch (activation.stage) {
        ActivationStage.checking => ('正在核验授权', null, null),
        ActivationStage.onlineRequired => (
          '联网核验',
          '联网后可登录或恢复已有权益。',
          '/explore/activation',
        ),
        ActivationStage.signIn => ('登录账号', '登录后可申请试用或兑换卡密。', '/explore/login'),
        ActivationStage.activate => (
          '试用或激活',
          '继续即可查看账号的试用和卡密权益。',
          '/explore/activation',
        ),
        ActivationStage.open => ('进入 Huevia', null, '/presets'),
      };
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (description != null) ...[
                Text(
                  description,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: HuePalette.of(context).secondary),
                ),
                const SizedBox(height: 8),
              ],
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: path == null ? null : () => context.go(path),
                child: Text(label, textAlign: TextAlign.center),
              ),
            ],
          ),
        ),
      );
    },
  );
}
