# 238 本地安卓验证包

安装包：`dist/migration238/huevia-0.31.0-dev-238-android-arm64.apk`。包名`cc.huevia.next`，versionCode 238，versionName 0.31.0-dev，与237同签名。未上线发布，未修改后台。

修复拼图保存误报；默认完整查看拼图，一指拖动、双指放大/缩小，点适应画布复位；点调整照片后才裁切单张。工具面板可上下拖动，箭头也可收起/展开。清空文字后仍可完成移动并恢复整图手势。

Android 12 API31 x86_64模拟器通过17项Flutter测试（其中11项widget场景由原生instrumentation确认），覆盖真实NativeCore导出和MediaStore JPEG保存、原图不变、严格SHA参数校验与失败重试、整图/单图手势、文字退出、面板及窄屏/大字体/平板。6个文件静态分析无问题。arm64正式包构建、签名、版本号、视频权限移除及R8后的RAW JNI边界均已检查；未在实体ARM64手机、实体相机或Apple环境运行。

完整证据、9张截图、复核和SHA256见[collage-238验证目录](validation/collage-238/README.md)。237已有视频移除和槽位连续删除未改动，本轮不重复宣称实体相机验证。
