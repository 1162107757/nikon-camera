# 236 本地验证与交付

工作目录：`D:\dev\ai-project\nikon-camera`。

安装包：`dist/migration236/huevia-0.31.0-dev-236-android-arm64.apk`，`cc.huevia.next`，`0.31.0-dev+236`。签名与既有新版一致。最终 SHA-256：`6fe23b2d506f61a7ee8a32af70a01b3f48265dd7da4e54908ea7ee2ea5b43e05`。包名、版本、签名和 arm64/RAW JNI 均已校验，APK 没有作为线上 App 版本发布。

手机相册控制区按用户提供的修正原型完成，应用相册未分类。普通更新每次冷启动按概率抽样，默认 50%；后台「App 版本」可调整。版本统计服务和管理界面已经上线，登录与未登录均按匿名安装实例记录；236 客户端安装后开始上报，未接入旧版无法回填历史。

验证结果：

- Flutter 分类与相册交互测试：11 通过，包含原型几何、相册选择、外侧/返回关闭、分类/搜索恢复、迟到响应保护、视频预览和暗色大字体。
- Android 12 原生仪表管线：18 个报告场景通过。Flutter 运行日志为 `+24 All tests passed`，该计数包含 tearDown，不与管线场景数混为同一口径。
- 实际 MediaStore：两个 JPG 相册的枚举、数量、相册和图片/RAW 过滤组合、原生缩略图通过；页面截图另外采用受控媒体行，不作真实 RAW/视频/实况识别证明。
- 本次修改的 Flutter 文件 analyze 无问题，相关差异空白检查通过。
- Node 全套：255 通过、7 跳过、0 失败；使用统计 PostgreSQL/PGlite 用例通过。
- JVM：更新策略 70 通过、Motion Photo 元数据 9 通过。
- 强制更新不等待匿名统计的专项测试 5 通过。

后台以原线上函数 ZIP 为底稿部署新增统计，未夹带其他工作区改动；50 个其他条目逐字节保留，环境变量未改。上传 CLI 返回错误后，已通过重新下载线上 ZIP、内容比较、服务端 SQL 和公网只读检查确认实际部署成功，没有注入虚构使用记录。

最终截图、设计交接、复核报告、部署证明与测试日志集中于 `docs/migration/validation/phone-gallery-236/`，完整机器可读结果为其中 `verification.json`。原型复核 F1–F5 均 resolved，disposition 为 ship；范围仅限这五项修正及直接回归。

本次没有实体手机/相机或 Apple 平台运行证据。iOS 同步了 PhotoKit 相册与预览源码。旧 RAW 返回编辑用例在扩展探索时未通过，原测试已恢复，不将它列为验证通过。Windows 多文件测试曾发生 runner 连接中断，最终证据以隔离测试和 Android 原生运行结果为准。

构建通过项目的 `cross-platform/tool/android_build.py`，使用本机 `D:\dev\Android\Sdk`、Android Studio JBR，单 worker、离线 Gradle，堆 1536 MB；没有直接使用 `flutter build apk`。临时 Kotlin 缓存处理完成后，`cross-platform/app/android/gradle.properties` 已恢复构建前内容。任务创建的预览服务与模拟器均已关闭。
