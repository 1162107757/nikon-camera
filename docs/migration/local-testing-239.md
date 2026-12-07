# 239 · A版拼图本地测试包

安装包：`dist/migration239/huevia-0.31.0-dev-239-android-arm64.apk`，包名cc.huevia.next，versionCode239，与238同签名。未推送线上，未改后台。

按用户批准A图落实暖白工具区、陶土选择、文字比例按钮、实际选中照片的五列布局缩略图、图标与文字底栏。保留238的入口、手势、单张裁切、文字移动、三档面板、导出及原图SHA校验；构图与保存源码SHA等同238。

A与实际Android的展开/收起对照见[hero-repro.png](validation/collage-a239/hero-repro.png)。完整15张原生单屏、17项Flutter测试、真实NativeCore JPEG和MediaStore保存、6文件分析、最终APK签名与SHA、独立复核和范围见[验证目录](validation/collage-a239/README.md)。复核F1圆角及F2比例字色已解决，最终ship限这两项及直接回归。未在实体手机/相机或Apple环境运行；debug角标不在正式包出现。
