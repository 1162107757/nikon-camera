---
name: 拼图工作区 · 238
description: 整图查看、可收起工具面板与保存修复的限定原生交接
---

# Design System: 拼图工作区 · 238

## Overview

**Creative North Star: “先看清整图，再展开工具。”**

本记录描述 238 已实现的拼图工作区。方向来自 [238 surface 合同](../../../../.impeccable/surfaces/collage-238.md)，继承 [237 交接](../collage-237/design-handoff.md)的照片优先与黑／炭／白／灰／荧光绿语言。用户的 [238 问题截图](../../../design-review/collage-20261117/user-interaction-error-238.jpg)是问题证据。本轮没有建立新的全局视觉系统。

[design-tokens.json](design-tokens.json)记录本表面的实际值；源码为最终依据。本交接不替代根 `DESIGN.md`，不更新全局 `.impeccable/design.json`。产品层面继续保留原图，拼图作为独立图片保存或进入修图。

**Key Characteristics:**

- 默认查看完整拼图，一指平移、双指缩放，并有“适应画布”入口。
- 单张裁切和文字移动分别明确进入、明确完成，手势不与整图查看同时生效。
- 工具面板可拖动、可按钮收起，底部四工具固定可达。
- 视图矩阵、拼图内容与导出身份各自保持明确边界。

## Colors

沿用荧光绿操作状态与中性色工具环境；精确值见 JSON 的 `colors`，不从示例照片提取界面颜色。

### Primary

- **荧光绿（`accent`）**：当前底部工具文字与下划线、调节轨道及既有选中反馈。

### Neutral

- **黑色面板（`panel`）**：模式、工具内容和固定底部工具。
- **炭色工作区（`workspace`）**：顶栏与整图预览环境。
- **白色前景（`foreground`）**：主操作、当前模式及选中比例／布局。
- **灰色次要信息（`muted`）**：未选项与辅助说明。
- **深色控件底（`control-surface`）**：当前模式与文字输入；细分隔线、把手各自保持低调的灰色。

**The Current Tool Rule.** 底部当前工具同时显示荧光绿文字与下划线；不把全部选中项改成绿色。

## Typography

沿用 Flutter／Android 系统中文字形及应用 `textTheme`；本页未声明新字体家族。系统文本缩放继续生效。JSON 仅记录源码显式声明的字号与字重，不推断默认行高。

- **Mode**：半粗体三模式名称。
- **Tool / Body**：底部工具与区域小标题、参数名称。
- **Label**：比例、数值、滤镜名和手势说明；`New` 为既有局部小标记。
- **Input**：白色可编辑文字，与本页深色输入底搭配。

## Layout

顶栏仍为关闭、帮助、去修图、下载。中部在整图预览与工具面板之间分配空间；底部四工具位于中部可变高度区域之外。工具内容最大宽度为 620dp，溢出内容保持滚动。三模式、八比例与五列布局继承 237。

| 区域 | 实际行为 |
| --- | --- |
| 面板三档 | 收起（fraction 0，实际最少 68dp）、常规（可用中部高度的 42%）、展开（75%）；初始常规 |
| 高度限制 | `clamp(H × fraction, 68, max(68, H − 120))`；正常可用空间下为预览保留至少 120dp，极端小空间仍受 68dp 面板下限约束 |
| 拖动 | 把手及其标题区域接收上下拖动；松手吸附最近档位，快速下／上甩分别收起／展开 |
| 按钮 | 箭头在收起与常规间切换；已显示工具内容时点击收起 |
| 收起状态 | 保留把手、三模式与展开箭头；工具内容隐藏，固定底部四工具继续显示 |
| 内容阈值 | 面板实际高度达到 156dp 才显示工具内容，避免在小空间挤压工具 |
| 触摸范围 | 比例、布局、底色、文字颜色沿用至少 48dp 命中框；新增适应画布与面板箭头保留完整 IconButton 命中范围 |

尺寸使用 Flutter 逻辑像素（dp）；截图像素不用于代替命中框断言。可见把手为 28×4dp，拖动区域不限于这条图形。面板高度变化只重新分配查看空间，不修改拼图参数；已有手动视图保留，未手动改变的视图随可用空间适配。

**The View Is Not The Output Rule.** 缩放、平移和“适应画布”只改变查看矩阵，不能改写单张裁切、文字位置、输出尺寸或导出像素。

## Elevation & Depth

通过黑色面板、炭色预览、深色选中块、细线和前景明暗形成层次。预览上的单张操作与适应按钮使用深色覆盖底，保持照片上的辨识度。此轮没有新增可复用阴影或动画体系；不生成合成色阶、网页组件或全局动效令牌。

## Shapes

面板仅顶部圆角（15dp），把手短而圆润。比例括角与布局线图沿用 237 的紧凑比例，色点保持圆形；通过外层命中框获得触摸空间。组件局部尺寸留在 JSON 扩展中，不提升为整应用圆角或间距量表。

## Components

| 组件／模式 | 已实现规则 |
| --- | --- |
| [CollageViewport](../../../../cross-platform/app/lib/collage_viewport.dart) · 查看整图 | 默认 `InteractiveViewer` 接收一指平移与双指缩放；允许缩小到适配倍率的四分之一；“适应画布”居中并完整包含画布 |
| 选中单张 | 点击照片只选中；再次点击同张可取消。选中不抢占整图平移／缩放 |
| 调整照片 | 显式点击“调整照片”进入，显示操作提示；拖动及双指缩放只修改该格裁切。“完成调整”返回查看模式；进入时适配视图 |
| 移动文字 | 显式点击“移动文字”进入并显示提示，拖动修改文字位置；“完成移动”返回整图查看。清空文字后完成入口仍可用，避免滞留此模式 |
| [CollageWorkspace](../../../../cross-platform/app/lib/collage_workspace.dart) · 工具面板 | 可拖动把手、三档高度、明确展开／收起箭头；内容滚动与固定四工具共存 |
| [CollageStyle／共享绘制](../../../../cross-platform/app/lib/collage_composition.dart) | 拼图模式、比例、布局、单张变换、滤镜、调节与文字仍为内容状态；查看矩阵不参与导出绘制 |
| [PhotoCollagePage](../../../../cross-platform/app/lib/photo_collage.dart) · 下载 | 完整渲染后将 PNG 作为独立来源导入；标准 `ExportSettings.load()` 与 `freezeSelected()` 冻结该新来源的导出描述及身份，再由 `ExportSave` 保存。原图身份校验继续有效，不以跳过 SHA 校验消除误报 |

调整照片与移动文字互斥；编辑模式关闭整图 `panEnabled`／`scaleEnabled`。清空文字后“完成移动”的可用条件保留 `movingText`，这是最终 F1 修复。原有取消、账号边界、保存幂等与原图保护继续由原流程承担。

### Evidence and review boundary

九张截图来自 Android 12 / API31 x86_64 模拟器的原生 Flutter 渲染，照片使用项目 JPG 夹具，截图交互使用受控回调。它们不是实体手机或实体相机证据。截图配置为手机 390×844、大字号 360×800／文本 1.3、平板 900×1200；另有 320×640 控件回归，未据此声明新增响应断点。

| 证据 | 范围 |
| --- | --- |
| [phone-default.png](phone-default.png) | 默认整图与常规面板 |
| [phone-collapsed.png](phone-collapsed.png)、[phone-expanded.png](phone-expanded.png) | 收起／展开及固定四工具 |
| [phone-zoom.png](phone-zoom.png)、[phone-zoom-out.png](phone-zoom-out.png)、[phone-fit.png](phone-fit.png) | 放大、缩小和适配查看 |
| [phone-text-move.png](phone-text-move.png) | 显式文字移动模式 |
| [large-default.png](large-default.png)、[tablet-default.png](tablet-default.png) | 大字号与平板布局 |
| [finish-review.md](finish-review.md)、[finish-verdict.md](finish-verdict.md) | fresh review 的 `ship` 仅覆盖 F1 清空文字后的模式退出及直接回归 |
| [README.md](README.md)、[native-export.json](native-export.json)、[mediastore.txt](mediastore.txt) | 保存链路与真实 NativeCore／MediaStore 证据；与受控界面截图分开记录 |
| [verification.json](verification.json) | 最终 17 项 Flutter 测试通过（11 项原生 widget 场景与 6 项单元测试），包含清空文字→完成移动→逐帧实际平移；最终包身份与哈希 |

最终 ARM64 APK 为版本 238，签名保持不变，未在线发布；包身份与哈希以 `verification.json` 为准。限定 `ship` 不等于拼图全表面、整应用、完整无障碍、实体硬件或 Apple 平台认证。237 的视频移除与槽位连续删除没有纳入本轮设计复核，也不重新宣称验证。

## Do's and Don'ts

### Do:

- **Do** 保持照片优先与继承的黑／炭／白／灰／绿分工。
- **Do** 为整图查看、单张调整和文字移动提供清晰、可退出的手势模式。
- **Do** 保留至少 48dp 的目标命中范围、可见状态、滚动路径和固定四工具；独立检验触摸框与图形大小。
- **Do** 将视图适配、内容编辑、导出身份与真实保存证据分别记录。

### Don't:

- **Don't** 让选中单张立即劫持整图手势，或让空文字禁用“完成移动”。
- **Don't** 用查看倍率裁切输出，或为保存成功跳过原图身份校验。
- **Don't** 把示例照片、模拟器数据、限定评审结论提升为真实硬件或全应用认证。
- **Don't** 将本页工具布局、局部尺寸或深色语言扩散到未经重做的页面。
