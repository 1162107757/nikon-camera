---
version: 1
slug: native-photo-tools
current_version_code: 230
primary_target: cross-platform/app/lib/photo_collage.dart
related_targets:
  - cross-platform/app/lib/light_workspace.dart
  - cross-platform/app/lib/border_panel.dart
  - cross-platform/app/lib/camera.dart
  - cross-platform/app/lib/legacy_photos.dart
  - cross-platform/app/lib/album_batch.dart
  - cross-platform/app/lib/local_editor.dart
  - cross-platform/app/lib/legacy_theme.dart
---

# Current surface brief

MODE: Operate. 本简报记录本地 230 的原生照片工具；视觉权威沿用 [DESIGN.md](../../DESIGN.md) 的纸白／炭色首页、独立深色编辑区和既有 tokens。使用中文日常操作文案，不重设全局身份。

## 图片拼接

相册更多菜单的“图片拼接”可打开空工作页；多选操作的“拼接”携带当前 2–9 张照片进入。RAW 需先显影。主预览下方为可滚动控件区：横向／纵向／网格选项、带序号的缩略图、长按排序和移除、间距（0–40）、黑／白底与添加照片。默认网格、白底、间距 12；网格的“完整显示照片”默认开启，关闭后居中裁切填满单元格。控件换行与滚动承接较大字号，不压缩照片上的操作目标。

预览与保存使用同一布局规划。保存先按选中配方渲染完整来源，再生成独立 PNG 并进入编辑；输出最长边 4096、总像素不超过 12MP。每个来源的解码像素预算按来源数量分配，避免填满模式把全景图完整解码。输出尺寸与“独立图片，可继续编辑和导出”说明保留在控件区。

准备与保存期间显示进度，禁用重复保存与布局修改，保留系统／页首返回和“取消处理”。退出会使当前操作失效并取消持有的原生任务；异步来源、渲染、导入及清理后的完成路径继续核对操作／账号，拒绝取消后的相册写入或编辑页跳转。

## 光影

编辑器“光影”使用当前深色照片工作区与既有滑杆、按钮、选项材料。柔光、侧光、聚光、阴影复用源坐标蒙版：轻点照片定位，调整强度、侧光方向或其他样式的范围，以及冷暖。保留重置、对比进入前、取消、应用和失败重试；预览未就绪时应用不可用。应用沿用局部编辑的预览、草稿与输出链路。

## 边框镜头信息

边框信息区可滚动，长镜头文本占行内可用宽度并最多显示两行；旁边始终保留独立 48×48dp 的“显示镜头信息”复选目标。镜头内容取手填值，留空回退原图 EXIF；没有内容时提示“未记录 · 可手动填写”。镜头显示为显式勾选项，未勾选时不进入边框输出。编辑弹窗可滚动，输入最多 96 字符。模板缩略图通过只读预览渲染，不提交照片编辑或元数据修改。

## 断开确认

“断开相机连接？”提供“保持连接／断开连接”。有接收任务时说明停止边拍边传和接收、保留已接收照片；否则说明需要重新连接才能导入或接收。确认绑定打开弹窗时的会话；会话已改变时丢弃该确认。

## Evidence and limits

[原生截图](../review/features-six/review.md)为 Android 实际渲染的合成照片 fixture，字号倍率 1.3：`collage`、`light`、`lens` 各有 phone／tablet，另有 lens-off phone／tablet 与 collage-busy phone，共九张。它们用于观察布局与交互状态，不是实际摄影作品或实体相机证明；本次未运行网页检测器。

[本地验证记录](../../docs/migration/local-testing-230.md)覆盖 2003 项共享检查、6 项 atmosphere 背景检查、41 项生产 USB wire 检查及原生完整图像管线。较广设备轮次记录 74 pass、1 个启动时序失败；后续聚焦轮次通过 10 项检查／3 个 widget 场景，关闭该失败用例，不据此把原轮次改写为全套通过。[finish verdict](../review/features-six/verdict.md) 的 ship 只评分拼接忙碌返回／取消修复。230 仅为本地 release，未公开发布；集成 iOS 未构建，实体相机未测试。
