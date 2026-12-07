disposition: ship

当前结论仅覆盖既有 F1/F2 的修复评分，见文末 final targeted verdict。下列原始发现与中间 fix 结论按历史保留，不代表仍有开放项。

未提供独立 QUALITY BAR 卡或五块新视觉方向合同；本次按已批准分类栏及局部 Operate 合同判断。未逐行审阅 iOS preview/podspec、完整服务入口与历史改动；iOS 没有 Apple 构建或截图验证。

## persistence

pass（本次局部范围）。`phone-album-categories-236.md` 明确保存了方案 A、手机相册独有分类、既有页头/导航保持、匿名统计和每次冷启动概率规则。已打开并复核批准图及全部六张交付截图；手机、RAW、360×800 暗色/1.3 字号、900×1200 平板、应用相册和后台完整预览证据齐全。日志记录 Flutter 13 通过、Node 255 通过/7 跳过/0 失败、Android Flutter/native 场景通过，以及 arm64 release 与 RAW JNI 校验通过。Web detector 为 `[]`；未重跑 detector。图库截图验证的是实际 Flutter 布局加受控媒体行，不能证明真实 RAW 解码、MediaStore 或视频行为；后台数值有明确示例数据标记。iOS 只作源码同步审阅。

## fidelity

| 元素 | 判定 | 依据 |
|---|---|---|
| 来源分段下的全部 / 图片 / 实况 / RAW / 视频顺序 | match | 与批准图的新分类栏一致；仅手机相册显示。 |
| 胶囊、图标与深色选中态 | match | 手机全部、RAW 选中和暗色证据均保留明确选中关系；48dp 最小触控目标见 `phone_album_categories.dart:85`。 |
| TYPE | adaptation | 批准范围只钉住新增分类栏，既有 Huevia 字号、页头和导航有明确保留指令；未把生成图的大标题移入应用。 |
| MATERIAL | match | 新分类栏为批准图中的平面中性胶囊和线性图标；照片保持真实影像素材，无伪材质替代。 |
| GROUND | adaptation | surface brief 明确保留 HuePalette 暖白/深灰及暗色主题；明暗截图与该既有界面体系一致。 |
| 360px / 1.3 字号与平板 | adaptation | 可访问性需要使分类栏横向滚动；平板使用侧边导航与多列照片，未复制手机底栏。 |
| 应用相册 | match | `app-album-unchanged.png` 不出现分类栏，与用户限定一致。 |
| 后台统计及概率设置 | match | 版本、安装实例、登录/未登录、活跃、启动、每日记录和 50% 输入均可直接找到；示例数据标记明确。 |

## ceiling

reached（本次新增分类条与后台 Operate 范围）。未发现需扩张视觉语言的缺口；既有页头、照片网格及导航不在重做范围。Android 模拟器覆盖手机/平板、暗色和大字号；硬件手势、真实图库性能及 Apple 平台未获本次证据。

## material_fixes

1. [P2，强制更新即时提示合同] `cross-platform/app/lib/app_launch_services.dart:127` 的 `Future.wait([report(), checkUpdate()])` 让首次 `schedulePrompt()`（128 行）等待可选匿名统计 POST；更新检查已识别 mandatory 时，统计的连接/响应/读取超时（145–164 行）仍可延迟强制提醒，且 Android `NativeUpdates` 只有状态 emit，没有独立提示 UI。让 `checkUpdate()` 识别 mandatory 后立即排程，普通更新继续按本次启动概率处理；补测“usage 请求仍 pending，而 mandatory 已可用时已触发提醒”。

## keep

保留手机相册独有的五分类、应用相册原布局、窄屏滚动和现有影像层级；同时保留安装实例 HMAC/启动幂等、视频导入拒绝及每次冷启动独立抽样且关闭不跨启动屏蔽的行为。

## targeted verdict · F1 / requested empty-state check

- F1 resolved。`app_launch_services.dart:27–42` 的 `coordinateLaunchChecks` 先等待更新结果，mandatory 分支在 35–38 行直接通知，不再等待匿名统计；145–150 行已接入真实启动流程。`mandatory-fix-test.log` 五项通过，包含统计仍 pending 时强制通知已经调用，以及普通更新等待概率同步。此评分仅覆盖 F1 的逻辑修复，不把尚未收到的重拍截图或旧 RAW 返回用例算作通过。
- F2 confirmed / P2。`legacy_photos.dart:882–884` 的空状态主按钮调用 `selectPhoneCategory(all)`，而 294 行对已选 all 立即返回；因此已授权、全部分类、无结果/读取错误时按钮不重新查询。搜索无结果时 query 也不清空：即使当前分类不是 all，切换 all 后仍带原搜索条件，无法兑现“查看全部”。应给空状态恢复动作独立处理：清空 query、设置 all、重置分页并重新查询首屏，允许同分类触发；真实空库也应执行明确有效的恢复动作。补一个 all 分类无搜索结果后点击主按钮，断言请求 query 为空、offset=0、refresh=true 的行为测试。

remaining: F2 open; F1 clear.

disposition: fix

## final targeted verdict · F2

- F2 resolved。`legacy_photos.dart:309–324` 新增独立 `showAllPhoneMedia()`，清空 query、设置 all、递增 generation，并重置 loading/list/total/offset/hasMore/error 后重新请求首屏。空状态按钮在 899 行直接调用该动作，不再被同分类提前返回；912–917 行在已为 all 且无搜索时明确显示“刷新”。`phone_album_categories_test.dart:114–141` 两项行为测试分别从 all/raw 的搜索无结果状态点击“查看全部”，断言恢复请求为 category=all、query=''、offset=0、refresh=true，并恢复照片显示。已核对 `android-integration-final.log` 为 14 场景通过；重新打开同一路径的五张 Android 截图，均有效，未见该修复引入的版面回归。F1 沿用此前 resolved，本次未重开检查。此结论不把额外旧 RAW 返回用例或 Apple 平台验证计为通过。

## final remaining

clear。仅覆盖已列 F1/F2 的评分；未扩展新审查。

disposition: ship
