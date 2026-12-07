# 调色盘 B 233 验证记录

对应源码 `91ea2107b6951f6df22538c5c9a9bbc1f232c445`。最终安装包摘要、版本及边界见 [本地测试说明](../../local-testing-233.md)。本目录仅保存本批有限验证证据。

| 证据 | 结果与范围 |
| --- | --- |
| `analyze.log` | 7 个实现/测试文件，0 问题 |
| `palette-widget.log` | 6 个调色盘组件场景通过 |
| `legacy-gestures.log` | 7 个原有手势场景通过 |
| `device.log` / `device-result.json` | Android API 31，24 场景通过 |
| `hero-device.log` / `hero-device-result.json` | 830×1894 原生截图检查，1 场景通过 |
| `screenshots/` | 四种尺寸 × 展开、收起、拖动，共 12 张真实应用界面截图 |
| `hero-repro.png` | 与批准设计图同尺寸的原生截图 |
| `finish-review.md` / `finish-verdict.md` | 一批修正、一次确认；F1–F4 解决，限定范围可交付 |
| `design-contract.md` | 已选 B 方案和最新工具栏隐藏要求 |
| `apk-signature.txt` / `apk-badging.txt` | 最终 APK 身份、版本、ABI |
| `apk-native-verification.json` / `portrait-assets.json` | RAW/JNI/R8、49 项原生资源及模型完整性 |
| `build-release.log` / `build-release-result.json` | 最终 release ARM64 构建成功 |
| `windows-editor-incomplete.log` | Windows 原生宿主崩溃；未宣称全套通过 |

截图采用项目样片和测试帧提供器，不验证相机硬件或原生调色像素。实体相机和 iOS 233 未测试；本地包尚未线上推送。此前冻结包未修改。

`build-local.py`、`run-device.py`、`run-hero.py` 是当次工作树的可追溯脚本，路径和工具链属于此本机环境，重现前须使用相同依赖及明确的任务模拟器。请勿在真实设备上直接运行测试脚本。
