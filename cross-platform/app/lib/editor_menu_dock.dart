part of 'editor.dart';

extension _EditorMenuDock on _EditorPageState {
  double get menuDockHeight {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    return 224 + (scale - 1) * 64;
  }

  void selectAdjustmentGroup(EditorAdjustmentGroup group) {
    if (!toolsEnabled || adjustingParameter) return;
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

  Widget menuAdjustmentDock(double scale, bool compact) {
    if (inlineColorPage case final page?) return inlineColorDock(page);
    final parameters = {
      for (final row in (widget.state.core.schema['parameters'] as List).map(
        object,
      ))
        row['index'] as int: row,
    };
    final selected = parameters[parameterIndex]!;
    final canNavigate = toolsEnabled && !adjustingParameter;
    Widget groupButton(EditorAdjustmentGroup group) {
      final active = group == adjustmentGroup;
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

    return Column(
      children: [
        Row(
          children: [
            for (final group in EditorAdjustmentGroup.values)
              groupButton(group),
          ],
        ),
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
                                  if (index == -8) {
                                    editSelection();
                                  } else if (index == -10 || index == -11) {
                                    unawaited(
                                      openLegacyTools(
                                        initialTool: index == -10 ? 2 : 1,
                                      ),
                                    );
                                  } else if (index == -12) {
                                    unawaited(
                                      editSelection(
                                        suggestedName: '主体范围（手动选择）',
                                      ),
                                    );
                                  } else if (index < 0) {
                                    unawaited(advancedTool(-index));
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
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    HueIcon(
                                      index < 0
                                          ? editorAdvancedToolIcon(index)
                                          : parameterIcon(
                                              parameters[index]!['name']
                                                  as String,
                                            ),
                                      size: 23,
                                      color: index == parameterIndex
                                          ? _editorYellow
                                          : _editorMuted,
                                    ),
                                    if (index >= 0 &&
                                        adjustmentRecipe.values[index] !=
                                            Recipe.defaultAdjustmentValue)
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
                                  index < 0
                                      ? editorMenuSpecialLabels[index]!
                                      : parameters[index]!['label'] as String,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: index == parameterIndex
                                        ? _editorYellow
                                        : _editorMuted,
                                  ),
                                ),
                              ],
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

  Widget inlineColorDock(int page) {
    final title = {
      2: '色彩 · 调色盘',
      5: '光线 · 曲线',
      6: '色彩 · HSL',
      7: '质感 · 去灰',
    }[page]!;
    return Column(
      key: const Key('editor-inline-color-panel'),
      children: [
        SizedBox(
          height: 36,
          child: Row(
            children: [
              TextButton.icon(
                key: const Key('editor-inline-color-back'),
                onPressed: toolsEnabled && !adjustingParameter
                    ? () => refreshWorkspace(() => inlineColorPage = null)
                    : null,
                style: TextButton.styleFrom(
                  foregroundColor: _editorWhite,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.chevron_left, size: 18),
                label: Text(title, style: const TextStyle(fontSize: 12)),
              ),
              const Spacer(),
              if (page == 5 && MediaQuery.textScalerOf(context).scale(1) < 1.5)
                const Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: Text(
                    '拖动控制点',
                    style: TextStyle(fontSize: 10, color: _editorMuted),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: legacyColorControls(
            page,
            paletteHeight: 108,
            compactPalette: true,
            compactEditor: true,
            showPaletteReadouts: false,
            onUndo: undo.isEmpty ? null : () => history(false),
            onRedo: redo.isEmpty ? null : () => history(true),
          ),
        ),
      ],
    );
  }
}
