# 编辑交互与 NP3 表格 234 验证

对应源码 `43b5ab890897c9f4a054244807203d47dc68b408`，交付边界见 [本地测试说明](../../local-testing-234.md)。

| 文件 | 范围 |
| --- | --- |
| `analyze.log` | 本批 12 个 Dart 文件，0 问题 |
| `widget.log` | 调色盘／兼容表格／导入界面 17 项通过 |
| `core.log` | 2,080 个共享边界检查及 6 个 atmosphere 检查通过 |
| `device.log` / `device-result.json` | 最终 Android API 31 管线结果 |
| `screenshots/` | 四种尺寸下的调色盘展开、收起、拖动；真实编辑页左右对比端点；NP3 表格 |
| `apk-verification.json` | ARM64、RAW JNI/R8 和原生资源完整性 |
| `apk-signature.txt` / `apk-badging.txt` | 最终包名、版本、签名和 ABI |
| `portrait-assets.json` | 两个肖像模型的固定大小与哈希 |
| `build-release.log` / `build-release-result.json` | Release ARM64 构建记录 |
| `windows-editor-incomplete.log` | Windows 测试宿主未完整结束，不能算通过 |

布局保留原有颜色、字体、工具层级和编辑事务。小屏／常规手机／平板／大字体横屏的调色盘检查覆盖 320×720、390×844、1024×768、812×375；表格覆盖小屏和 2 倍字体横屏，可纵向滚动阅读全部行。此次不是全产品审计。

相机端使用测试传输替身；图片帧使用项目样片或微型 PNG。系统返回手势区通过非零 insets 和重新抓取的坐标断言验证，没有连接实体手机或相机，也未线上发布或构建 iOS 234。

`build-local.py` / `run-device.py` 记录本机重现步骤，使用前须明确工具链和仅任务所有的模拟器。不要把测试脚本直接用于真实设备。
