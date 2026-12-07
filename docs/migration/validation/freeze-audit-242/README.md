# 冻结清单核对与 Android 242 编译

日期：2026-11-21。工作目录：`D:/dev/ai-project/nikon-camera`。

## 差异与处理

冻结校验报告的差异只有 `app/src/main/java/cc/huevia/album/PhotoLiveGallery.java`。差异对应新版“导出到指定手机相册”功能：目标路径校验、按目标相册找回发布记录、避免复用其他相册的副本，以及最终保存位置检查。

将修改后的文件完整移入 `cross-platform/core/overrides/cc/huevia/album/PhotoLiveGallery.java`，保留全部实现；原文件恢复为冻结清单记录的 Git 对象 `07a97ce34d0c94c1b655f53666fcb0c30697f65c`。覆盖层文件与处理前文件逐字节一致，其 Git 对象为 `fc822ee720c52e432ec0ecfb2d6791de140a01e4`。

沿用新版已有的覆盖层构建规则：Gradle 排除同名原文件，再编译覆盖层文件；构建后确认生成的原工程源码目录没有重复的 `PhotoLiveGallery.java`。原工程文件与当前 HEAD 无差异。

`preserved-projects.json` 与 `approved-original-updates.json` 均保持原始字节，不重新生成冻结记录。初次相册复核的失败日志保留为历史，后续核对结果记录于本目录。

## 核验结果

| 检查 | 结果 |
| --- | --- |
| 冻结清单 | 通过：420个原文件，18个已批准修复文件，其他402个文件保持原状 |
| 源码边界 | UTF-8、平台配置、只读详情渲染及 Apple 取消接口检查通过 |
| 共享核心 | 完整 JVM 回归通过，含2238项共享边界检查 |
| 导出恢复 | 4项通过，覆盖默认相册、目录、旧版相册和指定手机相册的重启恢复 |
| Android 编译 | ARM64 release，通过 R8 后 RAW JNI 回调、构造器及相关反射入口校验 |
| APK | 包名、版本、唯一 ABI、非调试状态及签名核验通过；签名与239版一致 |
| 构建输入 | 编译前后772个已记录源码／依赖文件哈希保持一致 |

日志与机器可读结果见本目录的 `inventory.log`、`source.log`、`core.log`、`batch-album-publish.log`、`android-release-build.log` 和 `audit.json`。逐文件构建输入记录、原始差异备份及详细签名输出位于 `.tooling/freeze-audit-242/`。

## 安装包

- 文件：`dist/android-242-freeze-audit/Huevia-0.31.1-dev-242-arm64-v8a.apk`
- 版本：`0.31.1-dev`，版本号242；包名：`cc.huevia.next`
- 类型：ARM64 release，54,018,554字节
- SHA-256：`47e5fd7d67c7ce2e950c0e8bc72c5f5f025748dc939fa3c00ee4556837caf9e3`
- 同目录附 `build-info.json`、`SHA256SUMS.txt` 和 R8 `mapping.txt`

本次完成本地编译与产物核验，没有发布、上传或安装到用户手机。本次未执行242版实机运行测试、富士相机连接测试或 iOS 编译。
