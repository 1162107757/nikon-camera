---
name: 拼图工作区 · 237
description: 基于最终实现与 Android 运行截图的限定设计交接
---

# Design System: 拼图工作区 · 237

## Overview

本记录只描述 237 拼图工作区已经实现的视觉与交互规则。用户提供的[参考图](../../../design-review/collage-20261117/user-reference.jpg)和[本轮 surface 合同](../../../../.impeccable/surfaces/collage-237.md)确定本页方向；实际值以 `collage_workspace.dart`、`collage_composition.dart`、`photo_collage.dart` 为依据。[design-tokens.json](design-tokens.json)是本交接的机器可读值记录。此文件不替代根 `DESIGN.md`，也不更新全局 `.impeccable/design.json`。

工作区采用照片优先的操作界面：炭色顶栏与预览背景、黑色工具面板、白色主操作、灰色未选项，以及荧光绿当前工具和下划线。照片本身提供画面色彩。相册四分类与槽位删除后停留九宫格属于同轮功能补充，沿用各自页面的既有视觉语言。

**Key Characteristics:**

- 顶栏、照片预览、三模式、工具内容与固定底部四工具构成清晰的操作顺序。
- 比例括角与真实布局线图保留参考图的密度；触摸范围独立于可见图形尺寸。
- 预览与完整输出共用几何、裁切、滤镜和文字绘制，原图保留。
- 此处的 `ship` 仅关闭 F1、F2 及直接回归，范围见下文证据表。

## Colors

主色只承担操作状态；中性色为照片提供安静背景。精确色值及来源位置记录于 JSON 的 `colors` 与 `extensions.evidence`。

### Primary

- **荧光绿（`accent`）**：当前底部工具文字及下划线、调节轨道、选中色点边框与模板的既有 `New` 标记。

### Neutral

- **黑色面板（`panel`）**：模式行、工具内容及底部工具区域。
- **炭色工作区（`workspace`）**：顶栏与预览背景。
- **白色前景（`foreground`）**：主操作、当前模式、当前比例和选中布局；照片管理标题显式使用白色。
- **灰色次要信息（`muted`）**：未选模式、比例、工具及辅助说明。
- **深色控件底（`control-surface`）**：选中模式和文字输入框。色点的中性描边另由 `swatch-border` 记录。

**The Current Tool Rule.** 底部当前工具同时显示荧光绿文字和下划线；模式、比例及布局保留各自已有的白色选择反馈。

## Typography

字体继承应用的 Flutter `textTheme`，本页未声明新的字体家族或展示字体。JSON 只记录源码显式采用的字号、字重和行高，不将默认字体或默认行高推断成固定令牌。界面单位为 Flutter 逻辑像素；字号按系统文本缩放生效。

### Hierarchy

- **Mode**：三模式名称，使用较醒目的半粗体。
- **Tool**：底部工具与工具区小标题。
- **Body**：参数名称与常规操作说明。
- **Label**：数值、滤镜名称和辅助说明；比例文字在组件内另有半粗体及紧凑行高。
- 照片管理标题的组件特定字号与字重保留在 JSON 扩展中；它不是新的全局标题级别。

**The Explicit Sheet Title Rule.** 照片管理弹层的标题显式指定白色，不依赖外层页面主题推导前景色。F1 已按实际截图关闭。

## Layout

顶栏保留关闭、帮助、去修图、下载四个入口。预览占可用内容高度的一部分，并设最小与最大高度；工具区填充余下空间。工具面板顶角圆润，内容在宽屏中限制最大宽度，底部工具行始终位于可滚动内容之外。

| 区域 | 已实现规则 |
| --- | --- |
| 三模式 | 拼图／模板 `New`／长图拼接，模式行可横向滚动 |
| 画布比例 | 固定顺序：3:4、1:1、9:16、2:3、1:2、4:3、3:2、16:9；窄屏与大字号可横滑 |
| 布局网格 | 5 列；随照片数量提供真实缩略图，4 张照片时为 19 种；内容可滚动 |
| 可见布局图形 | 保留 30×40 的线图，不随触摸范围放大 |
| 布局触摸行 | 行高 56；最终运行断言检查布局及另外三类受修正控件的宽、高均至少 48 |
| 比例触摸范围 | 高 48，宽限制在 48–55；比例轨道可横滑 |
| 色点触摸范围 | 底色与文字颜色均为 48×48；可见圆点分别保持 23／24 |
| 底部工具 | 固定布局／滤镜／调节／文字；当前项有绿色下划线 |
| 预览浏览 | 按画布宽度显示；竖向内容可滚动，横向长图可水平浏览；保存覆盖完整画布 |

表中尺寸是源码与本轮运行证据中的逻辑像素；截图文件的像素尺寸不是触摸尺寸的测量依据。没有为本页虚构新的响应断点。

**The Small Drawing, Full Target Rule.** 保持括角、线图和色点的可见比例，以外层命中框提供触摸空间。F2 关闭的是比例、布局、底色、文字颜色四类命中框，不代表整应用触摸范围审计。

## Elevation & Depth

工作区主要通过黑色／炭色底、选中模式的深色块、细分隔线及白色／灰色前景形成层次。照片管理使用已有 Material 模态底部弹层和遮罩。当前实现没有可提取的新自定义阴影或动效词汇，因此本交接不生成阴影、动效或合成色阶令牌。

## Shapes

布局与比例使用真实几何线图。模式按钮沿用 Material 圆润形态；文字框和滤镜外框使用已有的小圆角。工具面板只圆润顶部，色点保持圆形。工具面板顶角、色点和下划线等组件特定尺寸记录在 JSON 扩展中，不提升为全局圆角量表。

## Components

| 组件与源码 | 交接规则 |
| --- | --- |
| [CollageWorkspace](../../../../cross-platform/app/lib/collage_workspace.dart) | 负责顶栏、预览窗口、模式、工具内容与固定底部导航；本页自行建立深色主题 |
| `modes()`／`layouts()` | 三模式、八比例、数量相关布局；可见线图与外层命中框分离 |
| `filters()`／`adjustments()`／`texts()` | 六种滤镜、间距／底色／亮度等参数及可编辑文字；色点保留选中描边 |
| `photos()` | 显示照片数量、添加、移除和拖动排序；标题显式白色，达到九张时禁用添加 |
| `CollageCanvasPreview` | 单张选中后可拖动／缩放，再点同张取消；文字可在预览中移动 |
| [CollageStyle／共享绘制](../../../../cross-platform/app/lib/collage_composition.dart) | 保存模式、比例、布局、照片变换、滤镜、参数和文字；预览与输出共享绘制规则 |
| [PhotoCollagePage](../../../../cross-platform/app/lib/photo_collage.dart) | 管理 2–9 张来源、异步失效与导出；去修图生成独立图片，下载接现有手机相册链路 |

保留原图不改写、RAW 先显影、全分辨率来源配方、最长边 4096／12MP 输出限制及解码预算。账号改变、返回和取消后的异步失效保护属于功能约束，不作为新视觉规则。

同轮补充的[手机分类](../../../../cross-platform/app/lib/phone_album_categories.dart)及[相册适配](../../../../cross-platform/app/lib/legacy_photos.dart)仅保留「全部／图片／实况／RAW」；旧视频偏好回退全部，全部与目录计数只包含可读取照片。Android 不声明或请求 `READ_MEDIA_VIDEO`，原生只查询图片 MediaStore；iOS PhotoKit 只匹配图片。236 的五分类原型保留为历史，不能据此恢复视频分类。

[槽位页](../../../../cross-platform/app/lib/camera_slots.dart)在删除读回核对目标为空后，保持 C1–C9 九宫格并提示可继续选择。它通过既有关闭／重新读取接口更新一次性操作会话；下一次删除仍需逐项确认。只读重连失败保留九宫格和重试，未核对的结果沿用原核对流程。此行为不更换槽位页面的视觉语言，也不改变原生删除指令或自动执行第二次删除。

### Evidence and review boundary

以下 11 张图为本轮已存在的 Android 运行截图。照片使用项目示例 JPG；槽位画面来自受控协议夹具，不能作为实体相机验证。

| 证据 | 展示内容 |
| --- | --- |
| [phone-layout.png](phone-layout.png) | 手机布局、八比例与 5 列线图 |
| [phone-template.png](phone-template.png) | 六个模板入口 |
| [phone-long.png](phone-long.png) | 长图模式与方向选择 |
| [phone-filter.png](phone-filter.png) | 六种滤镜及选择反馈 |
| [phone-adjust.png](phone-adjust.png) | 调节、底色及色点 |
| [phone-text.png](phone-text.png) | 输入、字号、文字颜色与删除 |
| [phone-photos.png](phone-photos.png) | 白色照片标题、添加、移除与排序 |
| [large-layout.png](large-layout.png) | 大字号布局、比例横滑与固定底部工具 |
| [tablet-layout.png](tablet-layout.png) | 宽屏内容约束及布局 |
| [phone-gallery-four-categories.png](phone-gallery-four-categories.png) | 手机相册四分类 |
| [phone-slots-after-delete.png](phone-slots-after-delete.png) | 夹具删除后停留九宫格 |

| 记录 | 结果与限定范围 |
| --- | --- |
| [最终 finish review](../../../../.tooling/collage237/finish-review.md) | F1 照片标题对比度、F2 四类命中框均 resolved；`disposition: ship` 仅覆盖这两项及直接回归 |
| [native-review-tests.log](native-review-tests.log) | PASS 32 scenario(s)，按该脚本范围记录 |
| [logcat-review.log](logcat-review.log) | 最终 `+40: All tests passed!`，包括 tearDown；与 32 scenario 不合并为独立场景数 |
| [gallery-tests.log](gallery-tests.log) | `+11: All tests passed!`，相册分类测试单独记录 |
| [slots-tests.log](slots-tests.log) | `+12: All tests passed!`，槽位测试单独记录；槽位新增功能未纳入 F1／F2 评分 |
| [analyze-final.log](analyze-final.log) | 11 项静态分析 clean |

最终复核对原路径的布局、大小字号／平板、调节、文字、照片弹层六图重新取证并关闭 F1／F2。该结论不是拼图全表面、槽位连续删除、整应用、完整无障碍或硬件认证。iOS 源码同步没有 Apple 平台运行证据。最终 APK、包名、签名与哈希以同目录 [verification.json](verification.json) 为准；此设计记录不重复安装包身份或声明公开发布。

## Do's and Don'ts

### Do:

- **Do** 维护本页黑／炭／白／灰／荧光绿的既定分工，保留参考图的三模式、八比例、5 列布局和四工具结构。
- **Do** 在窄屏与大字号时允许比例横滑、工具内容滚动，保持底部工具可达。
- **Do** 保留照片标题显式白色、受修正控件的完整命中框与可见选择标记。
- **Do** 分开记录示例素材、协议夹具、运行平台、脚本统计与最终包身份。

### Don't:

- **Don't** 把本页改回纸白 ChoiceChip／纵向表单，或将本页深色语言扩散到未重做的相册和槽位页。
- **Don't** 为满足触摸尺寸而放大 30×40 线图或 23／24 色点，也不要用截图像素替代实际命中框断言。
- **Don't** 将参考图里的照片硬编码成产品内容，或把受控槽位数据描述为真实相机证据。
- **Don't** 将限定 `ship`、共享 Flutter 源码或本地构建扩大成全表面、Apple 平台、实体手机／相机或公开发布结论。

刻意未提升为系统规则：示例 JPG 的摄影风格、模板缩略图的示意色、`New` 的单次小标记样式、组件局部尺寸及未显式声明的系统字体／阴影／动效；这些不足以成为其他页面应继承的全局语言。
