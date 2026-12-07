# 本地 235：Negative Cyan01a 的 NP3 渲染修正

- APK：`dist/migration235/huevia-0.31.0-dev-235-android-arm64.apk`
- 包名：`cc.huevia.next`；版本：`0.31.0-dev` / 235。
- 字节数：53,591,862。
- SHA-256：`0cc0b5c31a1e588f507ef8af5b55e09ddca489e2f0ddee4705756f4af01d1c5b`。
- 签名 SHA-256：`76398947a8b493df81ebf2e90ad7b62e3eefee5fcf6cf865feaaa9bef8127b75`，与 234 一致。
- 功能源码提交：`02c692558931406da366777a5160b04a334bee76`。

修正了 NP3 分区调色中高光与阴影反序、阴影逐通道处理引起的偏暖，以及黑电平的幅度和逐通道偏差。参数表和模型缓存身份同步更新，原始 NP3 不变。详细工坊过程、对照图、数值和限制见 [验证记录](../validation/np3-negative-cyan235/README.md)。

实际生产 Java 完整渲染与本次工坊原预设导出的全尺寸平均 RGB 差异为 8.027 → 3.300，减少 58.88%。这不是所有照片的颜色等价性承诺，仍存在混色器和调色强度近似误差。

构建及检查通过：Android arm64 release、APK 签名、235 版本/包名、DEX 中 v5 渲染身份、RAW JNI/R8 反射入口、8 个原生库及两个人像模型。与 234 比较，47 项固定原生资源和 6 个固定运行库逐字节一致；`libapp.so`、生成的 `libdartjni.so` 及 ART 配置随构建更新。Windows 检出产生的 15 项纯 CRLF 资源差异在出包时按 234 的冻结资源字节规范化，记录单独保留。

测试通过：NP3 严格解析/渲染/参数表、空间渲染、共享 JVM 核心、校准工具。完整 142 配方档案在本机缺失，相关档案回归明确跳过。本次没有物理手机、相机或 iOS 验证，也没有线上发布。已安装 `cc.huevia.next` 的同签名版本可以用此包本地更新；原版 `cc.huevia` 的迁移通道不变。

核验结果：`dist/migration235/verification.json`；原始工作证据保存在项目 `.tooling/np3-cyan235/`。冻结的 234 和更早安装包未覆盖。
