import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'camera_workbench_layout.dart';
import 'editor_color_panel.dart';
import 'editor_creative_controller.dart';
import 'recipe_cards_page.dart';

class EditorCreativeDock extends StatelessWidget {
  const EditorCreativeDock({
    super.key,
    required this.controller,
    required this.onFinish,
    required this.onMask,
  });
  final EditorCreativeController controller;
  final ValueChanged<bool> onFinish;
  final ValueChanged<bool> onMask;
  Future<void> share(BuildContext context) async {
    final c = controller;
    if (c.busy || !c.current) return;
    c.busy = true;
    c.error = null;
    c.changed();
    try {
      final files = await c.generateCard();
      if (!context.mounted || !c.current) return;
      final send = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('配方卡已保存到「我的配方卡」'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380, maxHeight: 430),
            child: Image.file(File(files.image), fit: BoxFit.contain),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('返回编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('分享配方卡与配方包'),
            ),
          ],
        ),
      );
      if (send == true && context.mounted && c.current) {
        final box = context.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(files.image), XFile(files.bundle)],
            text: '${c.name} · Huevia 调色配方。可在照片编辑的「调色配方卡」中导入原图卡片或配方包。',
            sharePositionOrigin: box == null
                ? null
                : box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      }
    } catch (f) {
      if (c.current) c.error = '$f';
    } finally {
      if (c.current) {
        c.busy = false;
        c.changed();
      }
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final c = controller;
      final scheme = Theme.of(context).colorScheme;
      final palette = WorkbenchColors.maybeOf(context);
      final accent = palette?.accent ?? const Color(0xffffe335);
      final muted = palette?.muted ?? const Color(0xffb8c1b9);
      final title = switch (c.mode) {
        'local' => '智能局部预设',
        'health' => '预设体检',
        _ => '调色配方卡',
      };
      Widget chip(String label, bool selected, VoidCallback callback) =>
          ChoiceChip(
            label: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: selected ? palette?.accent : palette?.ink,
              ),
            ),
            backgroundColor: palette?.film,
            selectedColor: palette?.selection,
            checkmarkColor: palette?.accent,
            side: palette == null ? null : BorderSide(color: palette.line),
            selected: selected,
            onSelected: c.current && (!c.busy || c.mode == 'local')
                ? (_) => callback()
                : null,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.padded,
          );
      Widget action(String label, VoidCallback callback) => FilledButton(
        onPressed: c.busy || !c.current ? null : callback,
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: palette == null
              ? const Color(0xff202416)
              : scheme.onPrimary,
          minimumSize: const Size(48, 36),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12)),
      );
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: palette == null ? 12 : 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (palette != null)
              WorkbenchToolHeader(
                title: title,
                leading: WorkbenchSubtoolBack(onPressed: () => onFinish(false)),
                actions: [
                  TextButton(
                    onPressed: c.busy ? null : () => onFinish(true),
                    child: const Text('完成', style: TextStyle(fontSize: 12)),
                  ),
                ],
              )
            else
              SizedBox(
                height: EditorToolBackButton.height,
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: EditorToolBackButton(
                          title: title,
                          onPressed: () => onFinish(false),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: c.busy ? null : () => onFinish(true),
                      child: const Text('完成', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: SingleChildScrollView(
                padding: palette == null
                    ? null
                    : const EdgeInsets.fromLTRB(10, 6, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (c.mode == 'local') ...[
                      Wrap(
                        spacing: 5,
                        children: [
                          for (final e in workflowRegionLabels.entries)
                            chip(e.value, c.region == e.key, () {
                              c.selectRegion(e.key);
                            }),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButton<String>(
                              value: c.style,
                              isExpanded: true,
                              underline: const SizedBox(),
                              dropdownColor: palette?.surface,
                              style: TextStyle(
                                fontSize: 12,
                                color: palette?.ink ?? Colors.white,
                              ),
                              items: [
                                for (final name in c.localStyles)
                                  DropdownMenuItem(
                                    value: name,
                                    child: Text(name),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  c.style = v;
                                  unawaited(c.updateLocal());
                                }
                              },
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () {
                              c.showMask = !c.showMask;
                              onMask(c.showMask);
                              c.changed();
                            },
                            icon: Icon(
                              c.showMask
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                              size: 17,
                            ),
                            label: Text(
                              c.showMask ? '隐藏选区' : '显示选区',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          const Text('局部强度', style: TextStyle(fontSize: 11)),
                          Expanded(
                            child: Slider(
                              value: c.amount,
                              max: 100,
                              onChanged: (v) {
                                c.amount = v;
                                c.changed();
                                unawaited(c.updateLocal());
                              },
                            ),
                          ),
                          Text(
                            '${c.amount.round()}%',
                            style: TextStyle(fontSize: 11, color: accent),
                          ),
                        ],
                      ),
                      action(
                        c.busy
                            ? '正在识别区域…'
                            : '应用到${workflowRegionLabels[c.region]}',
                        c.commitLocal,
                      ),
                    ],
                    if (c.mode == 'health') ...[
                      if (c.busy)
                        const LinearProgressIndicator()
                      else if (!c.highRisk && !c.skinRisk)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '未发现明显的高光与肤色饱和风险。',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                        ),
                      Wrap(
                        spacing: 5,
                        children: [
                          if (c.highRisk)
                            chip(
                              '高光位置',
                              c.risk == 'highlight',
                              () => unawaited(c.showRisk('highlight')),
                            ),
                          if (c.skinRisk)
                            chip(
                              '肤色位置',
                              c.risk == 'skin',
                              () => unawaited(c.showRisk('skin')),
                            ),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          chip('保护高光', c.protectHighlights, () {
                            c.protectHighlights = !c.protectHighlights;
                            c.updateHealth();
                          }),
                          chip('保护肤色', c.protectSkin, () {
                            c.protectSkin = !c.protectSkin;
                            c.updateHealth();
                          }),
                        ],
                      ),
                      Row(
                        children: [
                          const Text('预设强度', style: TextStyle(fontSize: 11)),
                          Expanded(
                            child: Slider(
                              value: c.amount,
                              max: 100,
                              onChanged: c.busy
                                  ? null
                                  : (v) {
                                      c.amount = v;
                                      c.updateHealth();
                                    },
                            ),
                          ),
                          Text(
                            '${c.amount.round()}%',
                            style: TextStyle(fontSize: 11, color: accent),
                          ),
                        ],
                      ),
                      action(
                        c.protectHighlights || c.protectSkin
                            ? '带保护套用预设'
                            : '应用当前效果',
                        () => onFinish(true),
                      ),
                    ],
                    if (c.mode == 'recipe') ...[
                      TextFormField(
                        enabled: !c.busy,
                        initialValue: c.name,
                        maxLength: 40,
                        style: const TextStyle(fontSize: 12),
                        decoration: const InputDecoration(
                          labelText: '配方名称',
                          counterText: '',
                          isDense: true,
                          contentPadding: EdgeInsets.all(8),
                        ),
                        onChanged: (v) => c.name = v,
                      ),
                      Wrap(
                        spacing: 5,
                        children: [
                          for (final row in [
                            ('预设', c.includePreset),
                            ('基础调节', c.includeBasic),
                            ('局部调节', c.includeLocal),
                            ('拍摄参数', c.includeExif),
                          ])
                            chip(row.$1, row.$2, () {
                              switch (row.$1) {
                                case '预设':
                                  c.includePreset = !c.includePreset;
                                case '基础调节':
                                  c.includeBasic = !c.includeBasic;
                                case '局部调节':
                                  c.includeLocal = !c.includeLocal;
                                case '拍摄参数':
                                  c.includeExif = !c.includeExif;
                              }
                              c.changed();
                            }),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: action(
                              c.busy ? '正在生成…' : '生成配方卡',
                              () => unawaited(share(context)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: c.busy
                                ? null
                                : () async {
                                    try {
                                      await c.importCard();
                                    } catch (f) {
                                      if (c.current) {
                                        c.error = '$f';
                                        c.changed();
                                      }
                                    }
                                  },
                            child: const Text(
                              '导入配方卡',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                      if (c.message != null)
                        action('应用导入的配方', () => onFinish(true)),
                      TextButton.icon(
                        onPressed: c.busy
                            ? null
                            : () async {
                                final source = await Navigator.of(context)
                                    .push<String>(
                                      MaterialPageRoute(
                                        builder: (_) => RecipeCardsPage(
                                          state: c.state,
                                          choose: true,
                                        ),
                                      ),
                                    );
                                if (source != null && c.current) {
                                  try {
                                    await c.importCard(source: XFile(source));
                                  } catch (e) {
                                    if (c.current) {
                                      c.error = '$e';
                                      c.changed();
                                    }
                                  }
                                }
                              },
                        icon: const Icon(
                          Icons.collections_bookmark_outlined,
                          size: 18,
                        ),
                        label: const Text('我的配方卡'),
                      ),
                    ],
                    if (c.error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text(
                          c.error!,
                          style: TextStyle(
                            fontSize: 11,
                            color: palette == null
                                ? const Color(0xffffac94)
                                : scheme.error,
                          ),
                        ),
                      ),
                    if (c.message != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text(
                          c.message!,
                          style: TextStyle(fontSize: 11, color: muted),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}
