# 调色盘 B（233）设计交接

记录日期：2026-11-16。唯一项目目录：`D:\dev\ai-project\nikon-camera`。实施工作树：该目录下 `.tooling/palette233`。代码依据：`91ea2107b6951f6df22538c5c9a9bbc1f232c445`。

## 交付结论

最终 finish disposition 为 `ship`，覆盖 F1–F4 与本次修正的直接回归；不是整个编辑器或所有平台的全面验收。局部设计规则记录在 `.impeccable/surfaces/palette-touchpad-b-233.md`，根 `PRODUCT.md`、`DESIGN.md` 与全局设计 sidecar 保持原有权威。

| 项目 | 实现与结论 |
| --- | --- |
| F1 宽幅与 Y 轴行程 | 色场保持横向；短横屏大字时把数值／历史移到照片侧，保留二维操作空间；已解决。 |
| F2 稳定深色控件底 | 展开、收起及移位读数区均使用不透明森林炭黑底；已解决。 |
| F3 范围入口 | 取消旁恢复独立范围／画笔入口，接回带锚点的 `showRegionScope(...)`；已解决。 |
| F4 批准稿尺寸复现 | `.impeccable/review/hero-repro.png` 为实际 830×1894 原生展开截图，与批准稿尺寸一致；已解决。 |
| 直接回归 | 本次复核未发现；原场色、双轴、点位／读数、整条工具栏隐藏及恢复继续成立。 |

最新用户要求优先：展开隐藏整个下方工具栏；收起恢复工具栏并保留效果、数值与点位。较早批准展开图中的工具栏不再是实现要求。收起不应用、不取消、不重置；明确应用／取消、owner 校验、预览就绪和父历史一次提交边界继续沿用现有流程。

## 实现入口

- `cross-platform/app/lib/palette_workspace.dart`：固定照片／面板布局、稳定控件底、范围动作、展开／收起与工具栏。
- `cross-platform/app/lib/legacy_color_controls.dart`：原版连续色场、XY 映射、精确读数、强度与指针／键盘／语义处理。
- `cross-platform/app/lib/editor_color_workspace.dart`：范围回调、暂存编辑、owner 与预览约束、应用／取消、历史和保存边界。

## 截图与验证

`.tooling/screenshots/` 的十二张实际 PNG 按下表组成。每组均为展开、收起、再次拖动三态。

| 文件前缀 | 视口 | 文字倍率 |
| --- | --- | --- |
| `phone-small-` | 320×720 | 1.3 |
| `phone-` | 390×844 | 默认 |
| `tablet-` | 1024×768 | 1.3 |
| `landscape-large-text-` | 812×375 | 2.0 |

最终 finish reviewer 重新读取了这十二个 PNG 和独立 hero checkpoint，确认命名状态、尺寸、稳定控件底、范围入口与工具栏覆盖要求。平板色场约 286×136，短横屏大字色场约 230×84；最小深度／横向比例断言来自原生验证记录，不是仅凭静态图推导。

- Android API31 原生验证：24 个场景通过；结果见 `.tooling/device-result.json` 与对应 `.tooling/device.log`、`.tooling/device-flutter.log`。
- 独立 830×1894 hero 原生验证：1 个场景通过；见 `.tooling/hero-device-result.json`、`.tooling/hero-device.log`。
- 静态分析记录 `.tooling/233-analyze.log` 为无问题。`.tooling/233-palette-widget.log` 记录 6 项通过；`.tooling/233-legacy_color_controls_test.log` 记录 7 项通过。
- Windows `.tooling/233-editor_color_workspace_test.log` 的 host 以 `-1073741819`（访问冲突）退出；不能声称整个 Windows 测试集全绿。Android 结果不改写这条限制。
- `.tooling/finish-review.md` 保留首轮问题，`.tooling/finish-verdict.md` 才是本批修正后的最终视觉处置。

## 证据边界

截图使用项目既有 `app/src/main/assets/preset-showcase/neon-street.jpg` 样片及截图 frame provider，验证的是实际原生 UI 布局和操作链路。它们不证明原生照片像素渲染准确性、实体相机能力、硬件手势性能或 TalkBack 实机体验。调试标题、DEBUG 横幅与夹具照片不属于待继承的设计系统。

本轮没有 iOS233 构建或在线发布。该文档不增加这些结论，也不扩大到新的视觉方向或额外缺陷排查。
