# Huevia 0.31.24 / 269 双端发布

2026-11-29，用户明确要求“版本 +1 发布”。跨端版本从 `0.31.23+268` 升为 `0.31.24+269`，Android 与 iOS 均发布至 stable。公开下载：[Huevia 下载页](https://huevia.cc/preset-library/download/)。iOS 按既定方式提供未签名 IPA，由用户自行签名安装。

## 源码与验证

- 发布源 `18a251b84e3abd403ba40075bc58ef10efbc15b4`，父源 `3774219a4cc8335cb524d6c9a5a349375fea6664`；与已通过的手机热点 V2 R1 相比，提交只修改 `cross-platform/app/pubspec.yaml` 的版本号。没有修改共享工作区分支或索引。
- [CI 46273850830](https://github.com/1162107757/nikon-camera/actions/runs/46273850830) 成功，**882 项 Flutter 测试通过**，iOS release 设备架构编译及实际原生图像集成流程通过。模拟器结果中的源码标识与本轮源一致。
- Android 重新生成正式入口 arm64 release APK，R8 后 RAW JNI 映射检查通过；包内包含热点界面和原生发现通道，未混入集成测试入口。版本、ABI、包名及签名已通过发布工具核对；签名与上一公开版一致。
- Android 的 49 项连接流程回归及真实原生发现通道取消检查来自代码相同的 R1 验证；本轮不将它们描述为在 269 二进制上重新执行。
- [公开核验记录](release-proof.json) 包含 8 组主站／兼容入口、stable／beta、旧版 268／当前 269 的 manifest 检查。旧客户端收到 269，269 报告已是最新。双端公开安装包均完整下载并核对 SHA-256，首页与下载页继续只有统一 Android 入口和 iOS 入口。
- 首轮 Node 并发整包核验触发 120 秒总超时，未记为通过。随后改用顺序完整下载，仍要求正确总字节数和 SHA-256；[Android 下载记录](android-public-bytes.json) 与 [iOS 下载记录](ios-public-bytes.json) 保存实际耗时和核验结果。未修改生产下载逻辑。

## 安装包

| 平台 | 本地文件 | 字节数 | SHA-256 |
| --- | --- | ---: | --- |
| Android | `Huevia-0.31.24-269-android-arm64.apk` | 54428218 | `5bd17374723c3d84a16434d3493f60c6dee28a6c583b2005de5ee3f74f428e93` |
| iOS 未签名 | `Huevia-0.31.24-269-ios-unsigned.ipa` | 65759393 | `8a87271ebf19e4c6e3ddfe79eb8e8011b9cb0d96db39a3177e670882474c4110` |

安装包位于工作区 `dist/`，公开发布记录与下载地址见 `release-proof.json`。发布说明见 [release-notes.txt](release-notes.txt)。

## 实机边界

Z6 II + 实际 Android/iPhone 个人热点的相机配对、发现与传输仍待用户实机确认；没有将自动化测试或 Bonjour 服务发现等同于实际相机兼容性通过。原始功能验证见 [手机热点 V2 记录](../phone-hotspot-v2-20261129/README.md)。
