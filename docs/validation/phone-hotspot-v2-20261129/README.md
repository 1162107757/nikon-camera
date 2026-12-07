# 手机热点自动搜索 V2 · 实现与验证

日期：2026-11-29。用户确认审核图后回复“开始”，授权按 V2 实现。范围为跨端 Android / iOS。应用版本保持工作区的 `0.31.23+268`；本任务没有向公共下载页发布版本。

## 当前行为

- 顶部 Wi-Fi / USB 入口不变；尼康 Wi-Fi 内可选择相机热点或手机热点。
- 手机热点进入后自动进行有界 Bonjour `_ptp._tcp` 搜索；找到设备仍显示“未连接”，由用户选择后发起真实连接。支持停止、重试、未找到状态及多相机选择。
- 主页面没有 IP 输入框。手动 IPv4 连接只位于“高级设置”半透底部面板；空地址和无效／公网地址不能提交。
- 搜索使用独立请求标识和取消通道，不调用 PTP、不扫描 TCP 端口、不借用相机会话取消。切换方式、USB、离开页面及后台会退役本次搜索，旧结果不能覆盖新状态。
- Android 同时使用系统 NSD 与针对本地无线接口的 mDNS 查询，补充部分系统不扫描热点下游接口的情况；多播锁和套接字随搜索结束释放。
- 新热点连接只允许真实本地接口所在网段的相机地址，并绑定相机套接字的本地源地址；不绑定整个进程，不替换公共互联网路由。热点连接不请求相机热点的客户端 Wi-Fi 保活网络。
- iOS 使用声明的 Bonjour 服务和本地网络权限。热点专用源地址绑定与原有 `wifiOnly` 参数分开，保留既有直连 Wi-Fi 路径以及原生回环测试路径。
- 相机地址不合法或没有本地路由时，在替换健康相机会话前拒绝；真实连接成功后直接返回调用页，不在连接完成页拉取照片。

## 实现位置

- Flutter：`camera_hotspot_discovery.dart`、`camera_hotspot_view.dart`，接入 `camera.dart` 与 `camera_connection_view.dart`。
- Android：`NativeCameraDiscovery.java`、`CameraMdnsSearch.java`、`PhoneHotspotNetwork.java`。
- iOS：`HueviaCameraDiscovery.h/.m`、`HueviaWifiSocket.h/.m`、插件注册及 `NSBonjourServices`。
- 共享：`SharedCamera` 独立热点连接工厂、状态及槽位路径；`PtpMdnsRecords` 有界 DNS-SD 解析。

## 已完成验证

- JVM 核心通过：2,416 项边界检查，包含 88 项连接检查及 28 项 mDNS 检查。覆盖路由预检失败保留旧会话、热点工厂隔离、过期取消、拆分响应、TTL／告别报文、压缩指针环、截断报文与非本地地址。
- Android arm64 的 `:app:compileDebugJavaWithJavac` 通过，使用实际 Android SDK 与应用原生入口。
- 本次 Dart 文件及测试的静态分析通过。
- 首轮五项新流程功能测试通过；加入多相机与截图核对后，Windows Flutter worker 在部分批次出现 `did not complete` 中断。中断批次保留为未通过，不能据此宣称整套回归通过；Apple 全量检查继续确认。
- 同一组新流程的 **6 项测试在 Android 16 模拟器全部通过**，使用真实 Android Flutter 引擎、显式相机发现数据及 `camera_hotspot_device_test.dart` 入口。覆盖发现筛选和过期结果、多相机选择、切换 USB 不取消健康会话、实际发现地址传入连接、成功返回不拉照片、手动 IP 校验、深色大字体布局。这里不代表真实相机发现或热点链路已经实测。
- 扩展到本次新流程及原有连接、Wi-Fi / USB 选择、预设调用方意图、断线重连、页面导航后，**48 项 Android 16 集成测试全部通过**（另有 1 项 teardown）。真实 Android 引擎用同一组夹具验证了 Windows 中断批次中的相关功能；没有把 Windows 的中断记录改为通过。测试结束已关闭本任务启动的独立模拟器。
- 另以实际 `HueviaCore` 和平台通道运行原生发现接口测试：无需初始化／打开相机会话即可启动 Bonjour 搜索；无关请求的取消不能停止它，匹配请求可立即完成取消。此项 **Android 原生接口测试通过**，不是模拟的发现通道；仍不代表已发现实际相机。
- 截图采集测试通过。下面截图使用真实 `CameraPage` 及组件、显式发现测试数据，并加载测试机中文字库与 Material 图标；按钮仅在测试截图中指定同一中文字库，尺寸／颜色不改。它们不是安装包真机截图，也不是相机兼容性证据。

### 界面截图

- [搜索中](widget-searching.png)
- [发现相机，尚未连接](widget-found.png)
- [高级设置中的手动 IP](widget-advanced.png)

## Apple 构建记录

- 首次 CI `46262704954`：核心通过，随后因源快照未包含工作区已有的原始工程审批记录而停止；未作为通过记录。
- 第二次 CI `46263215501`：被更新后的原生套接字隔离实现替代，主动取消，未作为通过记录。
- 第三次 CI `46263697266`（源 `937e741ca3af6d4b73654af95c4189b228adcd73`）：核心和原生 Wi-Fi 检查、全应用静态分析及 iOS 应用编译通过；880 项 Flutter 测试通过，`session_race_test.dart` 一项在首屏查找已进入滚动区域的提示失败。未作为全量通过，也未交付此轮 IPA。
- 修正仅为旧测试增加用户滚动动作，所有会话／过期结果／照片请求断言均保留。两项 `session_race_test.dart` 本地通过。
- 第四次 CI `46266620255`（源 `a1f1ad7a6b9cb69a77ce3707f1056fef03e21bbe`）因新复现的首次状态／用户选择竞态由 R1 替代，主动取消，不作通过记录。
- R1 修复：首次原生状态迟到时，保留用户已经选择的 Wi-Fi 方式；实际连接状态仍独立更新，不执行连接／断开。新增回归在修复前失败、修复后通过。
- R1 已在 Android 16 模拟器通过 **49 项流程回归**（另有 1 项 teardown），包含新增的首次状态／用户选择竞态；未改动的原生发现接口仍沿用前述真实平台通道验证。
- 最终完整复核通过：独立源 `3774219a4cc8335cb524d6c9a5a349375fea6664`，分支 `codex/test-phone-hotspot-v2-20261129`，[运行 46268344682](https://github.com/1162107757/nikon-camera/actions/runs/46268344682)，Apple 作业 `141363324898`。**882 项 Flutter 测试全部通过**，iOS 真机架构 release 编译退出码为 0；34 项原生 Wi-Fi 流检查通过。
- iOS 26.5 / iPhone 17 Pro 全新模拟器的原生集成流程通过：系统相册授权从无访问变为完整访问，实际原生编解码及 LibRaw 流程验证原文件、尺寸和白色高光；最终结果的源码标识与本轮源一致。这是 1 项真实原生图像流程，不是实际相机／个人热点兼容性实测。
- 产物 `15313538736`（`huevia-cross-platform-ios-development`）来自上述成功运行；本地核对本次相关 30 个源码／测试文件与 CI 源一致。保留 [交付记录](ci-delivery.json)、[模拟器结果](apple-simulator-result.json)、[首次相册授权](apple-simulator-initial-access.json)、[模拟器选择](apple-simulator-selection.json) 和 [CI IPA 核验](apple-ipa-verification.json)。共享工作区分支和索引保持不变，未公开发布。

## Android 测试安装包

当前 R1：`dist/Huevia-0.31.23-dev-268-hotspot-v2-r1-android-arm64.apk`，54,428,218 字节，SHA-256 `c627ea7b7a5ed1266a3f75e59152dfa370e76bf6341a829d25e4e413fd1dbfaa`。

早期包 `Huevia-0.31.23-dev-268-hotspot-v2-android-arm64.apk`（SHA-256 `f05b2ac6d01a532c2ce14594243ae433d2c55f498077c004a534abbcddbe12e1`）已由 R1 替代，保留原文件避免覆盖已下载内容。已核对 R1 中的 AOT 内容哈希也发生变化，不只是改了 APK 文件名。

实际 `lib/main.dart` release 入口，R8 后 RAW JNI 映射检查通过；已核对 AOT 含热点 UI／模式，DEX 含原生发现通道，未打入集成测试入口。版本号保持 268，以文件名中的 `hotspot-v2` 区分本轮测试包；未更新服务端发布状态和公共下载页。

## iOS 测试安装包

当前 R1：`dist/Huevia-0.31.23-dev-268-hotspot-v2-r1-ios-unsigned.ipa`，65,759,374 字节，SHA-256 `3f0f7ebe3b7673b2a54eba0b30772c479523669c411b0e49e09431991913076a`。

实际 `lib/main.dart` release 入口及 arm64 设备可执行文件，包标识 `cc.huevia.next`，版本 `0.31.23+268`。已核对 Bonjour `_ptp._tcp` 和本地网络说明，AOT 中包含热点界面／模式，原生框架含独立发现组件与通道，未包含集成测试入口。按用户既定交付方式保留未签名，安装时自行签名；未更新服务端发布状态和公共下载页。

## 实机边界

尚无 Z6 II + 实际 Android/iPhone 个人热点的实机通过证据。Bonjour 广播可见性、相机固件、电脑模式配对及各系统的热点路由仍需真机确认。发现服务、取得 IP 或 TCP 可达均不作为业务连接成功的证据；成功仍由现有尼康身份和照片能力握手确认。

### 实机验收顺序

1. 使用无线方式前先拔下 USB 数据线，开启手机个人热点；相机找不到时先尝试 2.4 GHz / iPhone 最大兼容性。
2. 在 Z6 II 的“连接至 PC”中搜索并加入手机热点，地址选择自动获取。
3. Huevia → 连接相机 → Wi-Fi → 手机热点。返回这一页会自动搜索；发现后选择相机并连接。机身提示确认时在相机上操作。
4. 搜索不到可重新搜索；高级设置才提供手动 IP，不要求用户先填写。
5. 确认真正连接后自动回到调用功能，再验证预设槽位、照片浏览、下载、遥控及停止边拍边传后的连接保持。
6. 验证搜索时切换 USB／相机热点、关闭页面、后台再恢复，旧结果不回填，也不关闭先前健康会话；同时检查手机数据网络下的在线预设、账号与更新请求。
