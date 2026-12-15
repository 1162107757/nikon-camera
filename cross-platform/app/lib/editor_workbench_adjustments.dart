part of 'editor.dart';

extension _EditorWorkbenchAdjustments on _EditorPageState {
  Widget workbenchAdjustments() => _WorkbenchAdjustmentPane(editor: this);
}

// PhotoAdjustments.Parameter ordinals are shared with the adjustment recipe.
enum _WorkbenchAdjustmentSection {
  light('光线', [1, 2, 3, 4, 5, 6, 0]),
  color('色彩', [7, 9, 8, 10]),
  detail('质感', [11, 12, 13, 14, 15, 16]),
  advanced('进阶', []);

  const _WorkbenchAdjustmentSection(this.label, this.parameters);

  final String label;
  final List<int> parameters;
}

class _WorkbenchAdjustmentPane extends StatefulWidget {
  const _WorkbenchAdjustmentPane({required this.editor});

  final _EditorPageState editor;

  @override
  State<_WorkbenchAdjustmentPane> createState() =>
      _WorkbenchAdjustmentPaneState();
}

class _WorkbenchAdjustmentPaneState extends State<_WorkbenchAdjustmentPane> {
  final _scrolls = <_WorkbenchAdjustmentSection, ScrollController>{};
  late var _section =
      _controller?._adjustmentSection ?? _WorkbenchAdjustmentSection.light;
  int? _dragging;

  _EditorPageState get editor => widget.editor;
  EditorWorkbenchController? get _controller =>
      editor.widget.workbench?.controller;

  ScrollController _scrollFor(_WorkbenchAdjustmentSection section) =>
      _scrolls.putIfAbsent(section, () {
        final scroll = ScrollController(
          initialScrollOffset: _controller?._adjustmentOffsets[section] ?? 0,
          keepScrollOffset: false,
        );
        scroll.addListener(() {
          if (scroll.hasClients) {
            _controller?._adjustmentOffsets[section] = scroll.offset;
          }
        });
        return scroll;
      });

  void _selectSection(_WorkbenchAdjustmentSection section) {
    if (_section == section || _dragging != null) return;
    _controller?._adjustmentSection = section;
    setState(() => _section = section);
  }

  void _start(int index) {
    if (_dragging != null ||
        editor.adjustingParameter ||
        !editor.toolsEnabled) {
      return;
    }
    _dragging = index;
    editor.widget.workbench?.onEditing();
    editor.checkpoint();
    editor.beginParameterGesture();
  }

  void _end(int index) {
    if (_dragging != index) return;
    _dragging = null;
    editor.endParameterGesture();
  }

  void _change(int index, double next) {
    final value = next.round();
    if (_dragging != index || editor.adjustmentRecipe.values[index] == value) {
      return;
    }
    editor.changeAdjustment(
      () => editor.adjustmentRecipe.setValue(index, value),
      snapshot: false,
    );
  }

  @override
  void dispose() {
    for (final scroll in _scrolls.values) {
      scroll.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scroll = _scrollFor(_section);
    final parameters = {
      for (final row
          in (editor.widget.state.core.schema['parameters'] as List? ?? []).map(
            object,
          ))
        row['index'] as int: row,
    };
    final values = editor.adjustmentRecipe.values;
    final canUseTools = editor.toolsEnabled && _dragging == null;
    final advanced = _section == _WorkbenchAdjustmentSection.advanced;
    final scope = _tool(
      '调节范围：${editor.adjustmentScope}',
      Icons.crop_free_rounded,
      colors,
      canUseTools ? editor.showRegionScope : null,
      key: editor.scopeAnchor,
    );
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context)
          .copyWith(overscroll: false, scrollbars: false),
      child: Column(
        children: [
          _sectionPicker(context, colors),
          if (advanced)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: scope,
            ),
          Expanded(
            child: ClipRect(
              key: const Key('workbench-adjustment-viewport'),
              child: Scrollbar(
                key: const Key('workbench-adjustment-scroll'),
                controller: scroll,
                radius: const Radius.circular(3),
                thickness: 3,
                child: SingleChildScrollView(
                  key: PageStorageKey('workbench-adjustment-${_section.name}'),
                  controller: scroll,
                  primary: false,
                  clipBehavior: Clip.hardEdge,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  // Ink for values and tools paints on this scrolling surface,
                  // so it is clipped with the rows instead of painting on the
                  // inspector behind the fixed section bar.
                  child: Material(
                    key: const Key('workbench-adjustment-scroll-surface'),
                    type: MaterialType.transparency,
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: colors.primary,
                        inactiveTrackColor: colors.outlineVariant,
                        thumbColor: colors.primary,
                        overlayColor: colors.primary.withValues(alpha: .12),
                        trackHeight: 2,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                        padding: EdgeInsets.zero,
                        trackShape: const RectangularSliderTrackShape(),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!advanced && editor.selectedRegionId != null) ...[
                            scope,
                            const SizedBox(height: 6),
                          ],
                          if (advanced)
                            _advancedTools(colors, canUseTools)
                          else
                            for (final index in _section.parameters)
                              if (parameters[index] case final parameter?
                                  when index < values.length)
                                _parameter(
                                  parameter,
                                  index,
                                  values[index],
                                  colors,
                                ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionPicker(BuildContext context, ColorScheme colors) {
    final sections = _WorkbenchAdjustmentSection.values;
    final labelsWidth = MediaQuery.textScalerOf(context).scale(12) * 2;
    final minWidth = math.max(44.0, labelsWidth + 12) * sections.length;
    return ColoredBox(
      key: const Key('workbench-adjustment-section-bar'),
      color: colors.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: colors.outlineVariant)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 5, 12, 6),
          child: LayoutBuilder(
            builder: (context, bounds) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: math.max(bounds.maxWidth, minWidth),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Row(
                      children: [
                        for (final section in sections)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 1,
                              ),
                              child: _sectionButton(section, colors),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionButton(
    _WorkbenchAdjustmentSection section,
    ColorScheme colors,
  ) {
    final selected = _section == section;
    final shape = BorderRadius.circular(8);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? colors.secondaryContainer : Colors.transparent,
        borderRadius: shape,
        child: InkWell(
          key: ValueKey('workbench-adjustment-section-${section.index}'),
          borderRadius: shape,
          onTap: _dragging == null ? () => _selectSection(section) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
            child: Text(
              section.label,
              textAlign: TextAlign.center,
              maxLines: 1,
              style: TextStyle(
                color: selected
                    ? colors.onSecondaryContainer
                    : colors.onSurfaceVariant,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _advancedTools(ColorScheme colors, bool enabled) {
    return LayoutBuilder(
      builder: (context, bounds) {
        const gap = 4.0;
        final minWidth = math.max(
          64.0,
          MediaQuery.textScalerOf(context).scale(11) * 3 + 16,
        );
        final columns = ((bounds.maxWidth + gap) / (minWidth + gap))
            .floor()
            .clamp(1, 3);
        final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (index, label, action) in <(int, String, VoidCallback)>[
              for (final index in [
                -5,
                -6,
                -2,
                -7,
                ...EditorAdjustmentGroup.local.items,
              ])
                (
                  index,
                  editorMenuSpecialLabels[index]!,
                  () => editor.openEditorMenuTool(index),
                ),
              (-9, '修补', () => editor.openRetouch(patch: true)),
            ])
              SizedBox(
                width: width,
                child: Semantics(
                  button: true,
                  enabled: enabled,
                  child: InkWell(
                    key: ValueKey('workbench-advanced-tool-$index'),
                    onTap: enabled ? action : null,
                    borderRadius: BorderRadius.circular(8),
                    child: Ink(
                      decoration: BoxDecoration(
                        color: colors.surfaceContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          HueIcon(
                            editorAdvancedToolIcon(index),
                            size: 19,
                            color: enabled
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          const SizedBox(height: 5),
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: enabled
                                  ? colors.onSurface
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _parameter(Json parameter, int index, int value, ColorScheme colors) {
    final label = parameter['label'] as String;
    final enabled = editor.toolsEnabled;
    final canTapLabel = enabled && _dragging == null;
    final min = (parameter['min'] as num).toDouble();
    final max = (parameter['max'] as num).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: canTapLabel
                    ? () => editor.parameterHelp(parameter)
                    : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 13, color: colors.onSurface),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: '点击输入数值，长按恢复此项',
              child: InkWell(
                key: ValueKey('workbench-adjustment-value-$index'),
                onTap: canTapLabel
                    ? () => editor.exactParameter(parameter)
                    : null,
                onLongPress:
                    canTapLabel && value != Recipe.defaultAdjustmentValue
                    ? () => editor.resetAdjustment(index)
                    : null,
                borderRadius: BorderRadius.circular(6),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 36,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Ink(
                      decoration: BoxDecoration(
                        color: value == 0
                            ? colors.surfaceContainer
                            : colors.primaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      padding: const EdgeInsets.symmetric(
                        vertical: 3,
                        horizontal: 7,
                      ),
                      child: Text(
                        editor.parameterValue(parameter, value),
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: value == 0
                              ? colors.onSurfaceVariant
                              : colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        Semantics(
          label: label,
          child: SizedBox(
            height: 44,
            child: _AdjustmentSlider(
              onReset: () => editor.resetAdjustment(index),
              slider: Slider(
                key: ValueKey('workbench-adjustment-slider-$index-$enabled'),
                min: min,
                max: max,
                value: value.toDouble().clamp(min, max),
                semanticFormatterCallback: (next) =>
                    editor.parameterValue(parameter, next.round()),
                onChangeStart: enabled ? (_) => _start(index) : null,
                onChangeEnd: (_) => _end(index),
                onChanged: enabled ? (next) => _change(index, next) : null,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _tool(
    String label,
    IconData icon,
    ColorScheme colors,
    VoidCallback? onTap, {
    Key? key,
  }) => InkWell(
    key: key,
    borderRadius: BorderRadius.circular(8),
    onTap: onTap,
    child: Ink(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Icon(icon, size: 15, color: colors.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: onTap == null
                      ? colors.onSurfaceVariant
                      : colors.onSurface,
                  fontSize: 12,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 15,
              color: colors.onSurfaceVariant,
            ),
          ],
        ),
      ),
    ),
  );
}
