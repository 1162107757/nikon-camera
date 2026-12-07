---
name: Huevia 手机相册控制区 · 236
description: 已实装原生图库控制区的局部设计记录；不替代项目全局设计系统。
colors:
  warm-surface: "#f8f7f4"
  warm-container: "#eeece6"
  warm-ink: "#242320"
  warm-secondary: "#635d53"
  warm-outline: "#e4dfd8"
  dark-surface: "#201f1d"
  dark-container: "#34312d"
  dark-ink: "#f6f1eb"
  dark-secondary: "#cac2b8"
  dark-outline: "#4c4640"
typography:
  title:
    fontFamily: "Roboto"
    fontSize: "14sp"
    fontWeight: 600
  label:
    fontFamily: "Roboto"
    fontSize: "13sp"
    lineHeight: 1.3
  metadata:
    fontFamily: "Roboto"
    fontSize: "12sp"
spacing:
  content-inset: "20dp"
  control-gap: "7dp"
  icon-label-gap: "4dp"
components:
  category-unselected:
    backgroundColor: "{colors.warm-container}"
    textColor: "{colors.warm-ink}"
    typography: "{typography.label}"
    padding: "7dp 6dp"
  category-selected:
    backgroundColor: "{colors.warm-ink}"
    textColor: "{colors.warm-surface}"
    typography: "{typography.label}"
    padding: "7dp 6dp"
  category-unselected-dark:
    backgroundColor: "{colors.dark-container}"
    textColor: "{colors.dark-ink}"
    typography: "{typography.label}"
    padding: "7dp 6dp"
  category-selected-dark:
    backgroundColor: "{colors.dark-ink}"
    textColor: "{colors.dark-surface}"
    typography: "{typography.label}"
    padding: "7dp 6dp"
---

# Design System: Huevia 手机相册控制区 · 236

## Overview

**Creative North Star: “紧凑的原生图库控制区”**

本记录描述 236 已实装的手机相册局部控件，沿用 Huevia 首页的暖白、深灰与暗色主题。照片承担主要视觉内容，控件用短高底色、清晰文字与线形图标表达当前相册、媒体类型和批量入口。这个名称是对已落地界面的描述，不新增品牌身份或全局视觉方向。

视觉依据为用户纠正图 [user-prototype-correction.png](../../../design-review/phone-album-categories-20261117/user-prototype-correction.png)。用户已拒绝原高胶囊方案，旧 A-media-types 图仅保留为历史证据。全局 `DESIGN.md` 与 `.impeccable/design.json` 不在本次写入边界；[design-tokens.json](design-tokens.json) 是本记录的局部扩展，前置 token 为规范值。Flutter 的 dp/sp 是原生单位，不应直接当作 CSS px 使用。

**Key Characteristics:**

- 上行相册、数量与右侧批量入口，下行五项媒体分类。
- 可见底色紧凑，触摸区域独立保证可用尺寸。
- 原生相册菜单左对齐、窄面板，内容来自原生目录查询。
- 仅手机相册拥有此分类控制区，应用相册沿用既有规则。

最终复核 [.tooling/phone-gallery236/prototype-review.md](../../../../.tooling/phone-gallery236/prototype-review.md) 将 F1–F5 全部标记为 resolved，`disposition: ship`。该结论仅覆盖这五项修复及直接回归，不代表全表面、全应用或实体设备认证；安装包验证另见下文证据。

## Colors

此控制区只使用既有暖中性色，通过明暗反转标出选中项，不新增装饰强调色。

### Neutral

- **暖白表面 / 暗色表面**：页面与菜单基底，选中分类的反相前景。
- **暖灰容器 / 暗灰容器**：未选分类、批量修图和日期组选择按钮的可见底色。
- **墨色 / 暗色浅墨**：主要文字、线形图标及选中分类底色。
- **次级文字**：数量、菜单标题及停用内容；分隔线使用既有 outline。

以上取自 `HuePalette(home: true)`；应用入口实际调用默认 `hueviaTheme`。本次不将编辑等其他世界的 `home: false` 色值混入图库。

## Typography

**Body Font:** 继承应用主题 Roboto；中文缺字由平台字体回退处理，不另行引入展示字体。

### Hierarchy

- **Title**：相册触发器名称，半粗字重；保持单行，长名称省略。
- **Label**：分类、批量入口、相册行名称与日期组数量。分类和批量文字使用已记录的行高，避免常规字号下控件变高。
- **Metadata**：菜单标题与相册数量；菜单选中行名称为半粗，其他行为常规字重。

**The Readable Row Rule.** 数量与右侧操作占据独立空间，相册名称利用剩余宽度；大字体下分类可横向滚动，不缩小文字来硬塞五项。

## Layout

手机相册从上到下是既有页头、来源分段、`PhoneAlbumToolbar`、`PhoneAlbumCategories`、日期分组及照片网格。上行左侧为相册名和下箭头、细分隔线、当前数量；右侧“批量修图”贴内容右缘。分类下方不重复放置统计与批量入口；排序继续在右上角更多菜单中。

分类行沿用内容侧边距，五项顺序固定为“全部 / 图片 / 实况 / RAW / 视频”。单项最小宽度由 `((availableWidth - 40 - 28) / 5).clamp(60, 82)` 计算，内容可增长；单项之间留控制间隙。常规字号下底色高度由文字行高和上下内边距共同产生，约 31dp，外层透明交互区域至少 48dp 高。字体放大后按内容自然增高，并允许横向滚动；切换选中项时将其滚入可见区域。

相册菜单锚定上行工具区下缘，向左对齐；宽度为屏幕宽度的 52%，限制在 210–260dp。纵向剩余空间不足时列表滚动，保留底部安全区。此比例和夹值属于菜单的当前实现，不是新增全局断点。

**The Visible-and-Touch Rule.** 保留短高可见底色与至少 48dp 触摸区域的区分；不能把透明命中区域画成用户已拒绝的高分类胶囊。

## Elevation & Depth

常态工具栏、分类与日期组按钮主要依靠底色区分层级。相册菜单为实体 Material 浮层，使用轻柔黑色阴影（elevation 12，shadowColor 黑色 alpha 0.2），背景遮罩透明，不让照片整体变暗。菜单进入与退出采用淡入淡出（140ms）；本次不把菜单层级扩展为全局阴影规范。

## Shapes

分类、批量及日期组选择的可见底色使用 `StadiumBorder`。菜单、行选中底色及缩略图沿用各自局部圆角，不把它们合并成一个通用胶囊尺寸。分类图标为自绘线形符号，无图标字体替代。

## Components

### PhoneAlbumToolbar / PhoneAlbumCategories

实现来源为 [phone_album_picker.dart](../../../../cross-platform/app/lib/phone_album_picker.dart) 与 [phone_album_categories.dart](../../../../cross-platform/app/lib/phone_album_categories.dart)。名称与数量在左，批量操作在右；允许空相册、未授权与停用状态。导入中或选择中停用分类；当前分类同时暴露 `Semantics.selected`。

五个 `PhoneCategoryIcon` 分别绘制四格、图片框、完整三层同心圆、带框 RAW 与矩形内播放。绘制尺寸为 17×17dp，使用 20 单位画布与 1.5 单位圆头笔画；RAW 框内文字属于图标本身，不作为正文小字规范。

### Native album menu

菜单使用 `showGeneralDialog` 和 Material 原生控件。行内呈现原生查询返回的缩略图、真实相册名称、数量与唯一选中勾；选中行使用墨色 7% 透明填充。选行即关闭，外侧点击及系统返回均可关闭。相册标题、数量和媒体条目不硬编码为演示截图内容。

在 [legacy_photos.dart](../../../../cross-platform/app/lib/legacy_photos.dart) 中，相册与媒体类型组合传入原生查询，更换相册或分类重置首屏分页并拒绝迟到响应；搜索和排序继续可用。该数据行为证据独立于截图的布局证据。

### Phone date-group header

[photo_grid.dart](../../../../cross-platform/app/lib/photo_grid.dart) 在日期标题左侧并列显示当组数量，右侧为短底色“选择”入口，触摸高度至少 48dp。视频不进入图片编辑或拼接选择；纯视频组的选择入口停用。应用相册没有新增这五项手机媒体分类。

### Evidence and handoff limits

- **布局与交互**：最终重拍 [phone.png](phone.png)、[phone-album-menu.png](phone-album-menu.png)、[phone-camera.png](phone-camera.png)、[phone-dark-large.png](phone-dark-large.png)、[tablet.png](tablet.png) 和 [app-album-unchanged.png](app-album-unchanged.png)。Android 12 模拟器运行实际 Flutter 页面；截图含已有摄影素材及受控条目，证明视觉布局和操作状态，不证明真实用户媒体或全部 metadata 识别。
- **控件验证**：[prototype-widget-tests.log](prototype-widget-tests.log) 为 11 passed，包含布局、窄屏／大字／暗色与菜单操作；31dp 可见／48dp 命中的区分依据实现与几何测试，不能只凭静态截图断言。
- **原生管线**：[prototype-native-tests-final.log](prototype-native-tests-final.log) 为 18 scenario(s) PASS；[prototype-logcat-final.log](prototype-logcat-final.log) 记录 +24 All tests passed，包含 teardown。这两个计数和 widget 数量保留各自含义，不相加为独立场景。Android MediaStore 相册、类型组合、原生目录切换及 metadata 回归采用该管线证据；实况识别依赖标准 Motion Photo 元数据，不能从文件名或示例照片推断。
- **静态检查**：[prototype-analyze.log](prototype-analyze.log) 为 No issues found。
- **后台**：[backend-deployed.json](backend-deployed.json) 记录 usage 后台已部署及相关访问检查；[admin-usage-preview.jpg](admin-usage-preview.jpg) 仅为本地示例数据预览，不能当作生产版本分布、活跃或每日使用数据。
- **安装包与平台边界**：父代理已完成最终 Android arm64 release 构建，并核对包名、236 版本及既有签名，结果保存于 [verification.json](verification.json) 和 `dist/migration236`。父代理提供的最终 SHA-256 为 `6fe23b2d506f61a7ee8a32af70a01b3f48265dd7da4e54908ea7ee2ea5b43e05`；本设计记录不重复执行构建或将包身份校验扩写为全应用认证。iOS 仅同步 PhotoKit／AVKit 适配源码，本次没有 Apple 构建、设备或运行测试证据。Android 的实况／视频预览委托系统查看器。

## Do's and Don'ts

### Do:

- **Do** 延续既有 `HuePalette`、主题字体和来源分段，复用当前原生图库组件。
- **Do** 同时维护短高可见底色、足够触摸范围和大字体横向滚动能力。
- **Do** 从原生相册和媒体查询取得名称、数量、封面与分类结果，并保留唯一选中状态。
- **Do** 分别引用布局、交互、metadata、后台部署与平台验证证据。

### Don't:

- **Don't** 在此手机相册控制区恢复用户已拒绝的高分类胶囊，或把旧 A 图重新作为验收目标。
- **Don't** 把本轮手机相册的两行组成和五项分类推广成所有页面的布局规则。
- **Don't** 向应用相册增加这组分类，或用文件名猜测实况媒体。
- **Don't** 将受控截图、后台示例数据、原生测试计数或源码同步扩写成真实用户数据、全应用通过或 Apple 平台认证。

未固化：旧高胶囊、旧 A 图与固定演示相册数据均不作为后续规范；截图中的 debug 标记及测试素材也不属于视觉系统。没有把图标内部 RAW 小字或一次性几何值扩展为全局字号、圆角或断点。
