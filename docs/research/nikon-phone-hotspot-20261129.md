# 尼康相机加入手机热点：可行性调研

日期：2026-11-29。当前工作区版本 `0.31.23+268`。范围为官方资料与现有连接代码检查；没有连接真实相机、没有实现新连接入口、没有改版本或发布安装包。

## 已确认与尚待确认

尼康 NX MobileAir 官方帮助明确提供手机作为 Wi-Fi 接入点的流程，并同时介绍 Android、iOS。无线兼容名单包含 Z6III、Z5II、Z50II、ZR，以及达到所列固件版本的 Z9、Z8、Zf；不能把该名单直接套用到 Z6II。[官方步骤和兼容名单](https://nikonimglib.com/nxmoba/onlinehelp/en/03_connect_02.html)

用户此前确认的 Z6II 具有“连接至 PC”的基础结构模式，可以搜索接入点并使用 DHCP；官方电脑流程还要求 Wireless Transmitter Utility 配对。由此判断它具有加入兼容手机热点的网络基础，但 **Huevia 能否完成该模式的发现、配对与业务会话，仍需验证**。相机加入热点不代表应用已经能传图、遥控或写入预设。[Z6II 官方说明](https://onlinemanual.nikonimglib.com/z7II_z6II/en/10_establishing_wireless_connections_02.html)

| 对象 | 资料结论 | Huevia 验收边界 |
| --- | --- | --- |
| 新机型手机 STA 模式 | 尼康官方有手机热点连接流程 | 核对型号／固件后验证会话认证、功能能力和两端路由 |
| Z6II 基础结构模式 | 官方面向电脑连接与配对 | 重点研究电脑发现及配对；不把“已取得 IP”标为业务连接成功 |
| 手机系统热点 | 可以承担相机接入点 | 各系统版本、厂商热点、自动关闭和锁屏行为需要真机测量 |

## 现有代码的适配缺口

本节是本地代码检查与工程推断，不是实机通过记录。

- `app/src/main/java/cc/huevia/connection/CameraWifiSession.java:66` 起建立相机路由所有权，网络请求使用 `TRANSPORT_WIFI`。这适合手机加入相机热点，不能据此识别手机自身热点的下游连接；即使手机同时还有上游 Wi-Fi，该网络也不一定是相机所在的下游接口。
- `cross-platform/core/overrides/cc/huevia/album/CameraWifiNetwork.java:120` 以所选 Wi-Fi 网关建议相机地址；`:260` 拒绝缺失的所选 Wi-Fi 路由。热点模式中的网关通常是手机，目标应为相机取得的地址，不能继续把默认 `192.168.1.1` 或手机地址当相机。
- `cross-platform/native/ios/Classes/HueviaWifiSocket.m:50` 的相机连接传入 `wifiOnly:YES`，`:64` 强制 Wi-Fi 类型并禁止 expensive 路径。必须实测个人热点下本机到相机的路径、接口与成本标志，不能直接认定现有约束兼容，也不能为此全局取消直连模式的路由保护。
- 当前 `cross-platform/app/lib/camera.dart` 有相机 IP／端口配置，但没有明确的“相机加入手机热点”模式。新增功能应拥有独立的状态和路由生命周期。

## 建议的落地路径

1. 保留已确定的顶层“Wi-Fi／USB”入口与默认 Wi-Fi；在 Wi-Fi 内增加“相机加入手机热点”，与默认的“手机连接相机热点”区分。
2. 首版由用户在系统设置开启个人热点。Z6II 兼容性起点为 2.4 GHz／WPA2；这是依据相机支持的加密类型制定的测试配置，不承诺所有手机必然兼容。iPhone 可按苹果说明尝试“最大兼容性”。[Z6II 网络设置](https://onlinemanual.nikonimglib.com/z7II_z6II/en/09_menu_guide_06_29.html)、[Apple 热点排查](https://support.apple.com/en-us/119837)
3. Z6II 在相机上选择“连接至 PC → 网络设定 → 创建配置文件 → 搜索 Wi-Fi 网络”，选择手机热点并取得 IP。后续电脑配对是独立关卡，不能让现有应用跳过认证就显示成功。
4. 第一阶段提供相机屏幕 IP 的明确录入与有界连接诊断。自动发现所用的服务广播、端口和授权按实际机型验证；不猜固定热点网段，不把网关、DHCP 成功或一次 TCP 可达当作相机身份确认。
5. 先完成只读身份、能力、目录与缩略图验证，再分别验证 JPEG／RAW 下载、边拍边传、遥控和预设读写。Z6II 的电脑传输能力不能替代这些功能的逐项确认。
6. 新热点路由使用独立的接口／本地地址／相机会话代次，保持指令与事件通道一致；保留当前直连、USB 的所有权、取消和旧回调隔离规则。相机通信留在已验证的本地路径，在线预设、账号、更新继续走可用公网路径。

Android 的 LocalOnlyHotspot 不提供互联网共享，不能直接当成此次个人热点方案。Android 16／API 36 已公开 TetheringManager，后续若做自动开启需按系统和设备能力设计，不能笼统假定所有 Android 都能或都不能自动操作热点。[Local-only hotspot](https://developer.android.com/develop/connectivity/wifi/localonlyhotspot)、[TetheringManager](https://developer.android.com/reference/android/net/TetheringManager)

iOS 优先采用系统手动开启个人热点的流程。NEHotspotConfigurationManager 是加入 Wi-Fi 的配置工具，不能当作开启个人热点的接口；HotspotHelper 也不是相机接入的通用替代品。[Apple TN3111](https://developer.apple.com/documentation/technotes/tn3111-ios-wifi-api-overview)、[Apple DTS 说明](https://developer.apple.com/forums/thread/113933)

## 真机验证清单

- Z6II + Android、Z6II + iPhone 各一条基线；记录相机固件、手机型号、系统、热点加密／频段、相机 IP、发现与配对阶段。
- 区分热点加入、IP 配置、设备发现、用户授权、业务会话；失败定位到阶段，不统一报连接超时。
- 先只读探测，用户确认具体操作后才测试快门或槽位写入；保留相机原有照片和预设。
- 同时加载在线预设／账号／更新，验证公网切换不会替换相机通道或触发误断连。
- 锁屏、切后台再返回、系统热点自动关闭、相机休眠、蜂窝网络切换、热点重开与 IP 改变，都要检查取消、重连与旧会话隔离。尼康官方亦提醒热点自动关闭会导致断开。

调研结论：这是一条值得加入的连接路线；新机型有直接官方手机热点依据，Z6II 应先验证基础结构模式下的发现与配对。现阶段不宣称 Huevia 已支持，也不把官方其他应用的能力当成本项目的实机验收。
