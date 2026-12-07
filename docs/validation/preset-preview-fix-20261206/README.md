# NP3 预览兼容修复及批次临时下架

2026-12-06，用户反馈刚发布的预设不能在 App 预览，要求先暂时下架并同步修复 App。

## 线上状态

- 使用正常管理员接口，逐条按当前 revision 暂时下架原批次的全部 58 条，没有删除或改写预设文件。
- 公开目录由 444 条恢复为 386 条，原有 386 条保持不变；后台为上架 386、下架 65、草稿 9，总数 460。
- 另对 App 实际读取的 CloudBase 和 huevia.cc 两个 community/feed 地址逐页检查：各返回 386 个唯一预设，全部 58 个批次 ID 均已移除。
- 本轮不重新上架预设，不公开发布 App 测试包。

## 问题和修改

实测 58 个原始 NP3，其中 44 个在旧渲染器报“曲线和基础色调参数的启用状态不一致”，其余 14 个支持预览。旧校验要求启用自定义曲线时，五个基础色调字段只能写停用标记；实际文件会保留上次的手动值。

在跨端共享 Np3PreviewProfile 覆盖实现中，允许这些停用字段保留有效手动值，但不将它们叠加应用到已烘焙曲线上。字段类型、范围、Auto、曲线样本和不支持的基底仍做校验。模型版本升至 v6，避免复用旧预览缓存。原 NP3 字节不变；这不是对 Nikon NX Studio 色彩完全一致的声明。

依据：[Nikon 关于自定义曲线启用时基础色调控件停用的说明](https://nikonimglib.com/nxstdo/onlinehelp/en/the_picture_controls_flexible_color_23.html)、[NP3 读写实现的曲线及参数示例](https://github.com/ssssota/nikon-flexible-color-picture-control/blob/main/README.md)。

## 已完成的验证

- 新增 130 项回归检查，先在旧实现复现失败，修复后通过；原有共享核心检查也通过。
- 58 个真实 NP3 全部解析并产生有变化的预览像素，支持数由 14/58 提升至 58/58。
- Android 原生集成验证实际导入、检查并生成全部 58 个 JPEG，逐个解码并核对原文件哈希。
- 两个代表预设的详情组件等待效果和原图真正解码后截图，已人工检查。初次截图的空白图片未计入通过结果；加强解码等待后重跑通过。
- Android 调试构建发现的旧 instrumentation 调用已改用现有 updateConnection 接口，只修改测试入口，不变更相机网络保护逻辑。
- 首轮 iOS CI 的共享核心、Objective-C 对照和设备编译均通过，但全量 Flutter 测试有一项既有 RAW 测试失败：固定次数等待后，慢环境仍取到已完成的交互预览 Future，测试再次 complete 导致 `Future already completed`。现改为等待实际启动的 quality=3 最终预览，原有取消和冻结帧断言保持；本地该文件 3 项测试通过。

![Vista 200 原生详情预览](android-decoded/np3-preview-1.png)

![Vista 200 曲线 V8 原生详情预览](android-decoded/np3-preview-2.png)

## 测试包

独立源码快照基于已发布的 0.31.54+300，仅叠加本次修复、回归检查及版本标记，构建 0.31.55+301 本地测试包。未修改共享工作区的 pubspec 版本，未提交或覆盖其他任务的改动。

- 生产修复源码：`9b1148a3fedd445ecb2c84127d8b5339938ec56a`。
- iOS 验证重试源码：`fa58c2f481c187e5c3f30632fdffb1de1740bb20`，与 Android 已交付源码只差 RAW 测试等待、预览测试回执及 CI 记录脚本，没有生产代码差异。
- 首轮私有 CI `47600832215`：设备编译通过、1 项 RAW 测试未通过；没有接收或交付 IPA。
- Android 测试 APK 已完成 release 构建和验签：包名 `cc.huevia.next`，版本 `0.31.55`、构建 `301`、ABI `arm64-v8a`。Dart 关于页版本和 NP3 v6 渲染器均已在最终包内核对；RAW JNI 回调、LiteRT 工厂及原有人像模型也已检查。
- Android 文件：`dist/Huevia-0.31.55-301-np3-preview-test-android-arm64.apk`，55,099,995 字节，SHA-256 `b415d21c6bc63a7be810a44132fec8386ed1d08a061cb954565fac0a063ee097`。
- iOS 重试 `47605146497` 在分配 macOS 构建机前失败，0 个步骤执行。GitHub 的检查注释明确返回：`The job was not started because recent account payments have failed or your spending limit needs to be increased. Please check the 'Billing & plans' section in your settings`。
- 已向用户说明并请求处理 GitHub 账单／消费限额，或使用已有 Mac 构建环境；解决后继续完整验证。当前没有通过验收的 301 IPA，也未公开发布任何 301 安装包。不能将首轮设备编译成功当作 iOS 预览验证通过。
- 双端测试覆盖原始 58 文件的代码已准备好；iOS 额外回执只有在逐个解码 58 个预览、两组详情图片和完整原生场景均成功后才会生成。Android 可使用 `dist/Huevia-301-np3-preview-samples.zip` 中的两个原始 NP3 先测。

当前状态及校验值见 [verification.json](verification.json)。

原始操作及日志位于工作区 `.tooling/preset-publish-20261206/`，独立构建证据位于 `.tooling/preset-preview-301/`；这些本地路径不包含公开下载操作。
