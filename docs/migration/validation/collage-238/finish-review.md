# 238 界面复核

Reviewer: /root/impeccable_finish_reviewer_238（fresh context, read-only）
Initial disposition: fix

## persistence
PRODUCT.md、既有DESIGN.md及238 surface contract存在。九张安卓模拟器截图有效。此轮是原界面修复，无新增视觉方案。

## fidelity
TYPE、MATERIAL、GROUND、原顶栏/三模式/四工具保持；整图查看与可收起面板为用户要求的适配。真实NativeCore导出及MediaStore JPEG记录有效。文字移动退出条件存在缺陷。

## ceiling
本次修复范围内已达成原界面语言，不需新增视觉元素。

## material_fixes
F1：清空文字后，“完成移动”被禁用，但预览仍处于文字移动模式，阻断整图拖动缩放。允许movingText为true时完成移动；验证清空→完成→恢复整图手势。

## keep
保留照片优先的预览、紧凑默认面板、明确的编辑模式、黑/炭/绿配色和原图身份校验。复核不代表最终APK、实体设备或Apple平台认证。
