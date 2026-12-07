# 六项功能的本地验证记录

本目录只记录本次整合版的实测。功能入口、限制与交付范围见 [230 本地测试](../../local-testing-230.md)。文件摘要和构建输入快照见 [ARTIFACTS](../../../../dist/migration230/ARTIFACTS.json)。

结果 JSON、原始日志与九张截图已写入本目录。首轮复核发现拼接忙碌阶段阻断系统返回，修正后增加延迟准备、延迟全尺寸保存、迟到导入及 Android 原生返回回归，并在临时清理之后、进入编辑器之前再次检查取消状态。

| 检查 | 实际结果与证据 |
| --- | --- |
| 共享核心 | 2003 项 boundary + 6 项 atmosphere 通过，见 `shared-core.log` |
| 生产 USB 适配器 | 41 项通过；含共享相机到原生槽位再返回照片的交接，见 `usb-session.log` |
| 静态分析 | 无问题，见 `flutter-analyze.log` |
| 拼接/光影专项 | 10 项通过，见 `collage-light-unit.log` |
| 镜头编辑 | 独立开关/手动填写/隐藏保留文字测试通过，见 `lens-toggle.log` |
| Android 完整照片管线 | 实际拼接保存、光影/镜头边框导出、忙碌返回通过；产生九张原生渲染截图，见 `native-pipeline-result.json` 与 `screenshots/` |
| Android 联合运行 | 74 通过、1 个夹具启动时序失败；保留 `android-full-suite.log`，不称为整套全绿 |
| Android 失败项专项复跑 | 初始化页面稳定后再点击；实际设备上的 10 项测试、3 个 widget 场景全部通过，见 `android-back-focused.log`、`android-test-logcat.log` |
| UI 复核 | 单一 P2 修正及九图复核的限定 `ship`，见 `.impeccable/review/features-six/verdict.md`；不代表整页/硬件/iOS 全面验收 |

最终 APK 为 ARM64 release，经过 ABI、原生库和 RAW JNI/R8 校验。设备场景使用 x86_64 调试测试包；不将调试场景宣称为实体手机执行。最后的清理后导航守卫经过源码复核与最终 release 编译，没有独立注入该清理窗口的时序测试。包路径与摘要见 `package.txt`，完整状态见 `result.json`。

原有有线 live 独立验证保留在 `../wired-live-230/`，其源码快照和旧 MTP 适配器编译结论不会作为本次原始 USB PTP 适配器的证据。

实体相机和整合后的 iOS 仍待验证。本地 APK 未发布。
