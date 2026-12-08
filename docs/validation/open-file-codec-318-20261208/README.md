# 外部照片打开 BigDecimal 错误修复 · 318

日期：2026-12-08（Asia/Shanghai）。用户在 317 中从其他软件选择 Huevia 打开照片，底部出现 `Unsupported Number type: class java.math.BigDecimal`。

## 原因和修复

用户诊断报告确认运行的是 Android `0.31.70-test`（317）。报告没有记录本次消息编码异常；截图、代码检查及独立复现用于定位此次问题，未把报告中旧的 Flutter 错误当成本次原因。

`SharedImport.copy` 返回 JSON，严格解析器将文件大小 `bytes` 解析为 `BigDecimal`。新增的外部文件入口把这张 Map 直接交给 Flutter `StandardMethodCodec`，该编码器不支持 `BigDecimal`，所以复制完成后消息发送失败，界面无法继续导入和编辑。原测试信使直接传对象，没有执行真实编码，这项缺口导致 317 测试未发现问题。

本次只修改 Android 接收边界：

- 使用 `longValueExact` 将文件大小转为通道支持的 `Long`，不使用浮点近似、不改变共享 JSON 解析器，也不修改照片字节。
- 先读取队首并发送成功，再移除待打开记录；若同步编码／发送抛出异常，保留该记录。
- 测试信使现在调用安装包同版本 Flutter JAR 中的真实 `StandardMethodCodec.encodeSuccessEnvelope` 与 `decodeEnvelope`，覆盖所有嵌套回执。
- 测试覆盖 NEF、JPEG、NCP、NP2、NP3 的接收与回执编码，以及重复文件、错误回复、发送失败后重试。测试输出目录可配置，后续运行不覆盖 317 的历史记录。

已检查相邻的 Android 文件选择／发布接口；其 JSON 结果通过字符串返回，没有新增入口这一处的直接数值 Map 传输问题。iOS 接收器本来使用原生整数，本次未修改或构建 iOS。

## 验证

| 检查 | 结果 |
| --- | --- |
| 修改前实际编码器复现 | 抛出与截图相同的 `Unsupported Number type: class java.math.BigDecimal`，栈位于 `StandardMessageCodec.writeValue`、`StandardMethodCodec.encodeSuccessEnvelope` 和文件入口回复 |
| 修改后接收与真实编码器检查 | 55 个断言通过；文件大小按 Long 精确往返，中文名称、原片字节、预设类型及批量回执保留 |
| 共享流式导入边界 | 49 个断言通过 |
| Flutter 文件打开流程 | 6 个用例通过：回执校验、RAW 注册／去重、预设名称／账号、冷启动、已有编辑、后台返回 |
| 冻结构建静态分析 | 无问题 |
| APK | 编译、版本、签名、16KiB 对齐、JNI 映射、编译后的文件入口和 Long 精确转换检查通过 |

测试仍使用 URI 和信使调度替身，但数值的消息编码／解码直接使用真实 Flutter 编码器。未接入用户手机或模拟器；不声称已在具体相册软件中实测。重新选择打开方式会重用先前已完整复制的相同原片，不必删除原照片或清理应用数据。

复现与通过日志：`.tooling/open-files-318/`；冻结构建及成品证据：`.tooling/b318/`。本目录保存摘要及 APK 证明。

## 安装包

- `dist/Huevia-0.31.71-test-318-android-arm64.apk`
- 包名：`cc.huevia.next`
- 版本：`0.31.71-test`，构建号 `318`
- 字节数：55,305,214
- SHA-256：`a1f3a13ef1971d4c09af8b6ffcfc68a233a3f8685eee986d093821644dd41e03`
- 签名 SHA-256：`76398947a8b493df81ebf2e90ad7b62e3eefee5fcf6cf865feaaa9bef8127b75`

基于完整 317 生成。64 项资源与 RAW 原生库均与 317 逐字节一致。未发布、未推送，公开下载入口未变更。
