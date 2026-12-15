part of 'editor.dart';

Widget _editorMenuToolContents(
  HueIconKind icon,
  String label, {
  required Color foreground,
  bool edited = false,
}) => Column(
  mainAxisAlignment: MainAxisAlignment.center,
  mainAxisSize: MainAxisSize.min,
  children: [
    Stack(
      clipBehavior: Clip.none,
      children: [
        HueIcon(icon, size: 23, color: foreground),
        if (edited)
          const Positioned(
            right: -5,
            top: -3,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _editorYellow,
                shape: BoxShape.circle,
              ),
              child: SizedBox.square(dimension: 4),
            ),
          ),
      ],
    ),
    const SizedBox(height: 6),
    Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: foreground),
    ),
  ],
);

String _editorColorPanelTitle(int page) => switch (page) {
  2 => '色彩 · 调色盘',
  5 => '光线 · 曲线',
  6 => '色彩 · HSL',
  7 => '质感 · 去灰',
  _ => throw ArgumentError.value(page, 'page'),
};

extension _EditorMenuDock on _EditorPageState {
  double get menuDockHeight {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    return 224 + (scale - 1) * 64;
  }

  void selectAdjustmentGroup(EditorAdjustmentGroup group) {
    if (!toolsEnabled || adjustingParameter) return;
    aiEdit.close();
    refreshWorkspace(() {
      adjustmentGroup = group;
      inlineColorPage = null;
      parameterIndex =
          rememberedParameters[group] ??
          group.items.where((index) => index >= 0).firstOrNull ??
          parameterIndex;
    });
    if (adjustmentToolsScroll.hasClients) adjustmentToolsScroll.jumpTo(0);
  }

  void openEditorMenuTool(int index) {
    switch (index) {
      case -8:
        editSelection();
      case -10:
      case -11:
        unawaited(openLegacyTools(initialTool: index == -10 ? 2 : 1));
      case -12:
        unawaited(openCreative('local'));
      default:
        unawaited(advancedTool(-index));
    }
  }

  Widget menuAdjustmentDock(double scale, bool compact) {
    if (creativeController != null) return creativeDock();
    if (inlineColorPage case final page?) return inlineColorDock(page);
    final canNavigate = toolsEnabled && !adjustingParameter;
    Widget groupButton(EditorAdjustmentGroup group) {
      final active = !aiEdit.visible && group == adjustmentGroup;
      return Expanded(
        child: TextButton(
          key: ValueKey('editor-adjustment-group-${group.name}'),
          onPressed: canNavigate ? () => selectAdjustmentGroup(group) : null,
          style: TextButton.styleFrom(
            foregroundColor: active ? _editorYellow : _editorMuted,
            minimumSize: const Size(44, 44),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            shape: const RoundedRectangleBorder(),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(group.label, style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 5),
              Container(
                width: 22,
                height: 2,
                color: active ? _editorYellow : Colors.transparent,
              ),
            ],
          ),
        ),
      );
    }

    final groups = Row(
      children: [
        for (final group in EditorAdjustmentGroup.values) groupButton(group),
        if ((defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS) &&
            widget.workbench == null)
          aiEdit.groupButton(canNavigate),
      ],
    );
    // AI owns the entire dock below the tabs, including the slider and scope row.
    if (aiEdit.visible) {
      return Column(
        children: [
          groups,
          Expanded(child: Builder(builder: aiEdit.build)),
        ],
      );
    }
    final parameters = {
      for (final row in (widget.state.core.schema['parameters'] as List).map(
        object,
      ))
        row['index'] as int: row,
    };
    final selected = parameters[parameterIndex]!;
    return Column(
      children: [
        groups,
        Expanded(
          child: SingleChildScrollView(
            key: PageStorageKey(
              'editor-adjustment-tools-${adjustmentGroup.name}',
            ),
            controller: adjustmentToolsScroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                for (final index in adjustmentGroup.items)
                  if (index < 0 || parameters.containsKey(index))
                    SizedBox(
                      width: math.max(68, 66 * scale),
                      child: Semantics(
                        button: true,
                        selected: index == parameterIndex,
                        label: index < 0
                            ? editorMenuSpecialLabels[index]
                            : parameters[index]!['label'] as String,
                        child: InkWell(
                          key: ValueKey('editor-menu-tool-$index'),
                          onTap: !canNavigate
                              ? null
                              : () {
                                  if (index < 0) {
                                    openEditorMenuTool(index);
                                  } else {
                                    refreshWorkspace(() {
                                      parameterIndex = index;
                                      rememberedParameters[adjustmentGroup] =
                                          index;
                                    });
                                  }
                                },
                          onLongPress: canNavigate && index >= 0
                              ? () => resetAdjustment(index)
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: _editorMenuToolContents(
                              index < 0
                                  ? editorAdvancedToolIcon(index)
                                  : parameterIcon(
                                      parameters[index]!['name'] as String,
                                    ),
                              index < 0
                                  ? editorMenuSpecialLabels[index]!
                                  : parameters[index]!['label'] as String,
                              foreground: index == parameterIndex
                                  ? _editorYellow
                                  : _editorMuted,
                              edited:
                                  index >= 0 &&
                                  adjustmentRecipe.values[index] !=
                                      Recipe.defaultAdjustmentValue,
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ),
        if (adjustmentGroup == EditorAdjustmentGroup.local)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '调节范围：$adjustmentScope',
                    style: const TextStyle(fontSize: 12, color: _editorMuted),
                  ),
                ),
                TextButton(
                  onPressed: canNavigate ? showRegionScope : null,
                  child: const Text('管理范围'),
                ),
              ],
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: canNavigate
                        ? () => parameterHelp(selected)
                        : null,
                    style: TextButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(44, 32),
                      foregroundColor: _editorWhite,
                    ),
                    child: Text(
                      selectedRegionId == null
                          ? selected['label'] as String
                          : '${selected['label']} · $adjustmentScope',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: canNavigate
                      ? () => exactParameter(selected)
                      : null,
                  style: TextButton.styleFrom(
                    foregroundColor: _editorYellow,
                    minimumSize: const Size(44, 32),
                    padding: EdgeInsets.zero,
                  ),
                  child: Text(
                    parameterValue(
                      selected,
                      adjustmentRecipe.values[parameterIndex],
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: _AdjustmentSlider(
                    key: ValueKey(parameterIndex),
                    onReset: () => resetAdjustment(parameterIndex),
                    slider: Slider(
                      key: ValueKey(
                        'editor-parameter-$parameterIndex-enabled-$toolsEnabled',
                      ),
                      min: (selected['min'] as num).toDouble(),
                      max: (selected['max'] as num).toDouble(),
                      value: adjustmentRecipe.values[parameterIndex].toDouble(),
                      onChangeStart: toolsEnabled
                          ? (_) {
                              widget.workbench?.onEditing();
                              beginParameterGesture();
                              checkpoint();
                            }
                          : null,
                      onChangeEnd: (_) => endParameterGesture(),
                      onChanged: toolsEnabled
                          ? (value) => changeAdjustment(
                              () => adjustmentRecipe.setValue(
                                parameterIndex,
                                value.round(),
                              ),
                              snapshot: false,
                            )
                          : null,
                    ),
                  ),
                ),
                KeyedSubtree(
                  key: scopeAnchor,
                  child: editorButton(
                    HueIconKind.brush,
                    '调节范围：$adjustmentScope',
                    canNavigate ? showRegionScope : null,
                    disk: false,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget inlineColorDock(int page) => EditorColorPanel(
    key: const Key('editor-inline-color-panel'),
    backKey: const Key('editor-inline-color-back'),
    title: _editorColorPanelTitle(page),
    hint: page == 5 ? '拖动控制点' : null,
    onBack: toolsEnabled && !adjustingParameter
        ? () => refreshWorkspace(() => inlineColorPage = null)
        : null,
    controls: compactColorControls(
      page,
      showPaletteReadouts: false,
      onUndo: undo.isEmpty ? null : () => history(false),
      onRedo: redo.isEmpty ? null : () => history(true),
    ),
  );
}
