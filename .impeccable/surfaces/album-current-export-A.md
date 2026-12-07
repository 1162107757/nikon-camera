# Album current-effect export — approved A

## Authority and boundary

- Mode: Operate；既有自适应 Flutter 原生相册的局部扩展，保留纸白／暖炭色与照片瀑布流，不建立新视觉世界。
- 用户批准 A：`C:/Users/11621/.codex/generated_images/01a1df75-09aa-7711-b729-54e32ff2ab72/exec-dd46d7b0-9201-473b-b6de-94dc0e800c2f.png`。该图是双手机展示板，原生复现按其中手机界面区域比较。
- 唯一工作目录：`D:/dev/ai-project/nikon-camera`。本轮没有发布、安装到用户手机或改变包标识；只在自有 `emulator-5560` 运行 Android debug 测试目标。

## Built surface

- 手机相册与应用相册均显示左下调节图标＋“已编辑”，右上选择圈与其独立。长按进入原位选择，保留网格和滚动状态；选中使用现有单色描边与勾选，深色主题有反向对比。
- 选择头部保留取消、完整计数、更多与全选。窄屏大字时计数独占第二行；短横屏收起已锁定的来源／上下文控件。紧凑屏底部主导航和扩展屏侧轨在选择态持续可见，保留四个主目的地。
- 手机双列瀑布流及既有扩展尺寸列数保留。选择更多菜单保留编辑、拼图和保护性删除，既有星标动作仍可用。
- 单一导出动作为 Sync 风格的56dp炭色圆、白色下载图标、叠加计数徽标，下方“导出”，旁边“按当前效果导出”。渐隐衬底维持照片上文案可读，安全区和滚动留白避让主导航。

## Built state and export behavior

- “已编辑”来自账号所有者隔离的原生草稿，重开时重新读取；退出／切换账号会清除旧状态。手机照片依精确资产身份匹配已有原图库，旧数据回退仅接受精确 SHA；不以文件名关联，不为查询状态导入无关原图，身份不可用时不虚报已编辑。
- 导出默认 `currentEffects`，逐张使用各自已保存的调节、几何、局部编辑和边框，产生新成品，原始文件保留。完成过的同组选图重新导出会建立新的效果快照；未完成任务继续其冻结快照，并明确提示“之后新增的调整不会替换本次任务”。RAW 沿用已有工作图复用路径。
- UI 实现：`cross-platform/app/lib/{legacy_photos,album_export_action,photo_grid,main}.dart`；状态／导出实现：`album_edit_status.dart`、`domain.dart`、`batch_export.dart`、`album_batch.dart`。

## Observed validation

- [审查包](../review/album-export-A/review-packet.md)中的16张 Android 原生图覆盖双来源的浏览／选择：390×844、320×720 深色1.7倍字号、812×375 1.7倍字号、900×1200。照片真实解码；UI 目录元数据为 fixture，草稿与状态经过实际原生 core；另有真实 MediaStore 资产身份、导入 SHA 和已编辑状态检查。
- [完成复核](../review/album-export-A/finish-review.md)结论 `ship`，限定上述 Android 证据，无 material fixes。2238项 shared boundary、36项定向 Dart 回归、14文件静态分析及原生场景的日志范围见[验证记录](../../docs/design/album-current-export-A-validation.md)。
- iOS PhotoKit 仅源码变更，未进行 Apple 编译或截图；无 Fuji 实体硬件验证。首次相册复核时，冻结清单因另行修改的 `app/src/main/java/cc/huevia/album/PhotoLiveGallery.java` 失败。后续已将相同实现移入新版覆盖层、恢复原文件的固定 Git 对象；420项冻结清单与源码检查均通过，原冻结记录保持不变，见[242冻结核对记录](../../docs/migration/validation/freeze-audit-242/README.md)。初次失败日志按历史保留。
