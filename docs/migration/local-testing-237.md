# 237 本地交付

本轮完成按截图的拼图工作区、相册移除视频和槽位删除后留在九宫格。当前代码与安装包均以 `D:\dev\ai-project\nikon-camera` 为准。

安装包：`dist/migration237/huevia-0.31.0-dev-237-android-arm64.apk`。包名 `cc.huevia.next`，`0.31.0-dev+237`，签名沿用既有新版。SHA-256：`26faf244662f7272a5ebf802f61ac8c249b511afc72d951dc5f0960b26e5e40a`。最终 APK 未请求 READ_MEDIA_VIDEO，尚未线上发布。

最终验证、11 张运行截图、原型复核、设计交接与日志集中在 `docs/migration/validation/collage-237/`，机器可读结果为该目录和安装包目录的 `verification.json`。Android 模拟器原生管线 32 个报告场景通过，Flutter 日志 +40（包含 tearDown）全部通过；独立相册 11、槽位 12 项通过，11 文件 analyze 无问题。原型复核 ship 只覆盖 F1/F2 与直接回归。

截图使用项目摄影素材及受控相册/槽位数据，未做实体手机/相机或 Apple 运行验证。完整说明见验证目录 README。构建使用项目 `cross-platform/tool/android_build.py`、Android SDK/JBR、单 worker 与离线 Gradle；没有直接调用 flutter build apk。构建后临时 gradle.properties 已恢复。
