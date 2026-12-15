import 'package:flutter/material.dart';

import 'camera_workbench_layout.dart';

class EditorToolBackButton extends StatelessWidget {
  const EditorToolBackButton({
    super.key,
    required this.title,
    required this.onPressed,
  });

  final String title;
  final VoidCallback? onPressed;
  static const height = 36.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: '返回上一级',
      child: TextButton.icon(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: theme.brightness == Brightness.dark
              ? const Color(0xfff4f5f7)
              : theme.colorScheme.onSurface,
          minimumSize: const Size(0, height),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
        icon: const Icon(Icons.chevron_left, size: 18),
        label: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}

/// The image editor's inline colour panel, also used inside the workbench.
class EditorColorPanel extends StatelessWidget {
  const EditorColorPanel({
    super.key,
    required this.title,
    required this.onBack,
    required this.controls,
    this.backKey,
    this.hint,
    this.trailing,
    this.footer,
  });

  final String title;
  final VoidCallback? onBack;
  final Widget controls;
  final Key? backKey;
  final String? hint;
  final Widget? trailing, footer;

  static const _muted = Color(0xffc8cdca);

  @override
  Widget build(BuildContext context) {
    final workbench = WorkbenchColors.maybeOf(context);
    final showHint =
        hint != null && MediaQuery.textScalerOf(context).scale(1) < 1.5;
    return Column(
      children: [
        if (workbench != null)
          WorkbenchToolHeader(
            title: title,
            leading: WorkbenchSubtoolBack(key: backKey, onPressed: onBack),
            actions: [
              if (showHint)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: Text(
                    hint!,
                    style: TextStyle(fontSize: 11, color: workbench.muted),
                  ),
                ),
              ?trailing,
            ],
          )
        else
          SizedBox(
            height: EditorToolBackButton.height,
            child: Row(
              children: [
                Flexible(
                  flex: 2,
                  child: EditorToolBackButton(
                    key: backKey,
                    title: title,
                    onPressed: onBack,
                  ),
                ),
                const Spacer(),
                if (showHint)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Text(
                      hint!,
                      style: const TextStyle(fontSize: 10, color: _muted),
                    ),
                  ),
                ?trailing,
              ],
            ),
          ),
        Expanded(child: controls),
        ?footer,
      ],
    );
  }
}

/// Keep transactional actions reachable even while the tool contents scroll.
class EditorColorPanelActions extends StatelessWidget {
  const EditorColorPanelActions({
    super.key,
    required this.onCancel,
    required this.onApply,
    this.applyKey,
    this.working = false,
    this.middle,
  });

  final VoidCallback? onCancel, onApply;
  final Key? applyKey;
  final bool working;
  final Widget? middle;

  @override
  Widget build(BuildContext context) {
    final workbench = WorkbenchColors.maybeOf(context);
    final applyLabel = working
        ? const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Text('应用');
    final cancel = TextButton(
      key: const Key('workbench-color-cancel'),
      onPressed: onCancel,
      style: TextButton.styleFrom(
        foregroundColor: workbench?.ink ?? EditorColorPanel._muted,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        minimumSize: const Size(48, 48),
      ),
      child: const Text('取消'),
    );
    final row = Padding(
      padding: EdgeInsets.symmetric(horizontal: workbench == null ? 8 : 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          cancel,
          if (middle case final tools?)
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: tools,
              ),
            ),
          if (workbench != null)
            FilledButton(
              key: applyKey ?? const Key('workbench-color-apply'),
              onPressed: onApply,
              style: FilledButton.styleFrom(
                minimumSize: const Size(52, 34),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: applyLabel,
            )
          else
            TextButton(
              key: applyKey ?? const Key('workbench-color-apply'),
              onPressed: onApply,
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xffffe335),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(48, 48),
              ),
              child: applyLabel,
            ),
        ],
      ),
    );
    return workbench == null
        ? row
        : DecoratedBox(
            decoration: BoxDecoration(
              color: workbench.surface,
              border: Border(top: BorderSide(color: workbench.line)),
            ),
            child: row,
          );
  }
}
