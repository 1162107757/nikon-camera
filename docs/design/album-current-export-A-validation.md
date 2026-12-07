# 相册 A · 当前效果导出验证（2026-11-21）

本记录只认证 `D:/dev/ai-project/nikon-camera` 中手机相册／应用相册的 A 扩展。既有纸白／暖炭色、照片瀑布流及主导航保留；[surface](../../.impeccable/surfaces/album-current-export-A.md)记录实现结果，[审查包](../../.impeccable/review/album-export-A/review-packet.md)保存批准图引用与16张原生截图。[完成复核](../../.impeccable/review/album-export-A/finish-review.md)返回 `disposition: ship`，范围限于所供 Android 证据，无 material fixes。

## 已实现

- 双来源均有左下“已编辑”标记、独立右上选择圈、长按原位选择；选择期间保留底部主导航／侧轨。窄屏大字计数采用两行头部，深色勾选保持对比。
- 导出采用 Sync 一致的56dp炭色圆形动作、白色下载图标、计数、“导出”及“按当前效果导出”；渐隐衬底与安全区留白避让照片和主导航。更多菜单保留编辑、拼图与保护性删除，既有星标动作仍可用。
- 已编辑状态来自所有者隔离的原生草稿；手机资产依精确身份关联，旧数据只接受精确 SHA，身份不可用不生成假标记，也不为状态查询导入无关原图。
- 默认逐张导出各自当前已保存草稿；已完成任务再次导出生成新快照。未完成任务恢复固定的效果与保存位置，并明确提示后续调整不会替换本次任务。RAW 复用工作图；默认原始文件保持不变。

主要 UI：`cross-platform/app/lib/legacy_photos.dart`、`album_export_action.dart`、`photo_grid.dart`、`main.dart`。状态／导出：`album_edit_status.dart`、`domain.dart`、`batch_export.dart`、`album_batch.dart`。

## 证据与检查

日志均位于 [`.tooling/album-export-A`](../../.tooling/album-export-A/)。原生测试目标仅运行在自有 Android16Test `emulator-5560`，未安装到用户手机。

| 项目 | 最终证据与结果 |
| --- | --- |
| 原生视觉 | 审查包16张 PNG，双来源 × 浏览／选择 × 四配置；390×844、320×720深色1.7倍字号、812×375横屏1.7倍字号、900×1200。完成复核已逐张打开。 |
| 原生状态／身份 | `device-reviewed.log`：Flutter/native 场景 PASS。UI 目录元数据为 fixture，照片实际解码，草稿／状态使用原生 core；另有真实 MediaStore 资产的 `gallery.identity`、导入原图 SHA 与已编辑状态检查。 |
| shared boundary | `core-final.log`：2238项通过，其中相册编辑状态16项、相机连接69项；不把这些包含项重复相加。 |
| 相册动作与选择 | 修正后的 `album_export_a_test-corrected.log` 6/6、`album_inline_selection_test-corrected.log` 3/3。 |
| 状态／导出回归 | 隔离串行日志：`album_edit_status_test-isolated.log` 4项、`batch_export_test-isolated.log` 12项、`camera_connection_test-isolated.log` 7项；`batch-album-publish.log` 4项。与上一行合计36项。 |
| 静态分析 | `analyze-final.log`：14文件，无问题。 |
| 源码边界 | `source-check.log`：通过。 |
| 冻结清单 | 首次复核的 `inventory.log` 记录了原项目 `PhotoLiveGallery.java` 的差异。后续将完整实现移入新版覆盖层、恢复原文件后，420项校验通过，原冻结记录保持不变；见[242冻结核对记录](../migration/validation/freeze-audit-242/README.md)。首次失败日志按历史保留。 |

较早合并 worker 运行有未完成测试；最终认证采用上述修正后／隔离串行日志，不重复累计早期通过数。静态截图不独立证明导出像素、账号持久化或文件不可变；这些结论以对应状态／导出检查和原生身份场景为范围。

## 限制

iOS PhotoKit 路径有源码变更，但 Windows 环境未执行 Apple 编译或 iOS 原生截图。没有 Fuji 实体硬件；端点专项结果见[独立 QA](../qa/fujifilm-empty-endpoint-2026-11-21.md)，不纳入此视觉结论。本轮没有发布、上传安装包、安装到用户手机或进行真实相机认证。

本次只补记相册局部组件与验证，不重新生成全局设计令牌或 `.impeccable/design.json`，保留既有 `PRODUCT.md` 和其余 `DESIGN.md` 内容。
