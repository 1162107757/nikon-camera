part of 'retouch_workspace.dart';

class WorkbenchPortraitPanel extends EditingToolPanel {
  const WorkbenchPortraitPanel({
    super.key,
    required super.preferredHeight,
    required super.child,
    required this.onCommit,
    required this.section,
  });

  final Future<bool> Function()? onCommit;
  final int section;

  @override
  Widget build(BuildContext context) =>
      RetouchDialogTheme(colors: Theme.of(context).colorScheme, child: child);
}

/// A portrait sub-tool keeps its own apply/back transaction inside the workbench.
class WorkbenchPortraitSubpanel extends EditingToolPanel {
  const WorkbenchPortraitSubpanel({
    super.key,
    required super.preferredHeight,
    required super.child,
  });

  @override
  Widget build(BuildContext context) =>
      RetouchDialogTheme(colors: Theme.of(context).colorScheme, child: child);
}

extension _WorkbenchPortrait on _RetouchWorkspaceState {
  bool get workbenchPortraitLayout => widget.workbench && widget.embedded;

  bool get workbenchPortraitRail =>
      workbenchPortraitLayout &&
      !workbenchAdvanced &&
      !skinToolActive &&
      !patchMode &&
      regionStart == null &&
      inlineSelection == null &&
      inlineBlemishes == null;

  bool get originalBodyBarsReserved =>
      tab == 2 && !choosingGroup && !workbenchPortraitLayout;

  bool get workbenchPortraitIdle =>
      current &&
      !busy &&
      !exitRequested &&
      !comparing &&
      !compareWanted &&
      data != null &&
      brushRadiusStart == null &&
      points.isEmpty &&
      scalarStart == null &&
      lightStart == null &&
      originalGestureDown == null &&
      !photoSampling;

  Future<bool> commitWorkbenchPortrait() async {
    if (workbenchTransition ||
        !workbenchPortraitRail ||
        !workbenchPortraitIdle ||
        !originalPortraitReady) {
      return false;
    }
    refreshPortrait(() => workbenchTransition = true);
    try {
      await finishToneSelection();
      if (bodyStart != null) await finishOriginalBody(true);
      if (!workbenchPortraitIdle ||
          bodyStart != null ||
          !originalPortraitReady) {
        return false;
      }
      applyWorkspace();
      return true;
    } finally {
      if (mounted && !exitRequested) {
        refreshPortrait(() => workbenchTransition = false);
      }
    }
  }

  Future<void> selectWorkbenchPortraitTab(int section) async {
    if (!workbenchPortraitIdle ||
        workbenchTransition ||
        section == tab && !choosingGroup) {
      return;
    }
    if (tab == 0 && section != 0 && faceMode != 0) _workbenchFaceMode(0);
    refreshPortrait(() => workbenchTransition = true);
    try {
      if (bodyStart != null) {
        await finishOriginalBody(true);
        if (!workbenchPortraitIdle || bodyStart != null) return;
      }
      await originalSection(section);
    } finally {
      if (mounted && !exitRequested) {
        refreshPortrait(() => workbenchTransition = false);
      }
    }
  }

  void openWorkbenchPortraitAdvanced() {
    if (!workbenchPortraitIdle) return;
    refreshPortrait(() => workbenchAdvanced = true);
  }

  Future<void> returnToWorkbenchPortrait() async {
    if (!workbenchPortraitIdle) return;
    await finishToneSelection();
    if (!workbenchPortraitIdle) return;
    refreshPortrait(() {
      workbenchAdvanced = false;
      choosingGroup = false;
      faceMode = 0;
      healMode = manual = false;
      toolIntent = ['face', 'skin', 'body'][tab];
    });
    unawaited(refreshPortraitOverlay());
  }

  void fitWorkbenchPortraitPhoto() {
    cancelOriginalPhotoGesture();
    originalGestureLocal = null;
    cancelBrushSizing();
    viewport.value = Matrix4.identity();
  }

  Widget buildWorkbenchPortraitSubpanel() {
    final idle = workbenchPortraitIdle && !workbenchTransition;
    return WorkbenchPortraitSubpanel(
      key: const Key('workbench-portrait-advanced'),
      preferredHeight: 312,
      child: Builder(
        builder: (context) {
          final colors = Theme.of(context).colorScheme;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              WorkbenchToolHeader(
                title: workbenchToolsTitle,
                leading: WorkbenchSubtoolBack(
                  key: const Key('workbench-portrait-tool-back'),
                  onPressed: exitRequested ? null : requestExit,
                ),
                actions: [
                  WorkbenchToolAction(
                    icon: Icons.fit_screen_outlined,
                    label: '适应照片',
                    onPressed: idle ? fitWorkbenchPortraitPhoto : null,
                  ),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: PageStorageKey(
                    'workbench-portrait-tool-$embeddedDockKey',
                  ),
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                  primary: false,
                  clipBehavior: Clip.hardEdge,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (busy) const LinearProgressIndicator(minHeight: 2),
                      if (error ?? notice case final message?)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            message,
                            style: TextStyle(
                              color: error == null
                                  ? colors.onSurfaceVariant
                                  : colors.error,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ...workbenchToolFields(idle),
                    ],
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface,
                  border: Border(top: BorderSide(color: colors.outlineVariant)),
                ),
                child: Row(
                  children: [
                    WorkbenchToolAction(
                      icon: Icons.undo_rounded,
                      label: '撤销',
                      onPressed:
                          idle && (undo.isNotEmpty || tonePreviewStart != null)
                          ? () => unawaited(history(false))
                          : null,
                    ),
                    WorkbenchToolAction(
                      icon: Icons.redo_rounded,
                      label: '重做',
                      onPressed:
                          idle && redo.isNotEmpty && tonePreviewStart == null
                          ? () => unawaited(history(true))
                          : null,
                    ),
                    RetouchOriginalUtilityButton(
                      icon: 'compare',
                      semanticLabel: '按住查看处理前',
                      useWorkbenchTheme: true,
                      bodyCompareTransient: bodyStart != null,
                      selected: comparing,
                      onCompare: patchMode
                          ? togglePatchComparison
                          : (value) => unawaited(originalCompare(value)),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: embeddedPortraitApply(compactWorkbench: true),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget buildWorkbenchPortraitPanel() {
    final idle = workbenchPortraitIdle && !workbenchTransition;
    return WorkbenchPortraitPanel(
      preferredHeight: 312,
      onCommit: idle && originalPortraitReady ? commitWorkbenchPortrait : null,
      section: tab,
      child: Builder(
        builder: (context) {
          final colors = Theme.of(context).colorScheme;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              workbenchPortraitTabs(idle, colors),
              Expanded(
                child: KeyedSubtree(
                  key: const Key('workbench-portrait-scroll'),
                  child: SingleChildScrollView(
                    key: PageStorageKey('workbench-portrait-fields-$tab'),
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (busy) const LinearProgressIndicator(minHeight: 2),
                        if (error ?? notice case final message?)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: Text(
                              message,
                              style: TextStyle(
                                color: error != null
                                    ? colors.error
                                    : colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ...switch (tab) {
                          1 => workbenchSkinFields(idle),
                          2 => workbenchBodyFields(idle),
                          _ => workbenchFaceFields(idle),
                        },
                      ],
                    ),
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: colors.outlineVariant)),
                ),
                child: Row(
                  children: [
                    RetouchOriginalUtilityButton(
                      icon: 'undo',
                      semanticLabel: '撤销',
                      useWorkbenchTheme: true,
                      onPressed:
                          idle && (undo.isNotEmpty || tonePreviewStart != null)
                          ? () => unawaited(history(false))
                          : null,
                    ),
                    RetouchOriginalUtilityButton(
                      icon: 'redo',
                      semanticLabel: '重做',
                      useWorkbenchTheme: true,
                      onPressed:
                          idle && redo.isNotEmpty && tonePreviewStart == null
                          ? () => unawaited(history(true))
                          : null,
                    ),
                    const Spacer(),
                    RetouchOriginalUtilityButton(
                      icon: 'compare',
                      semanticLabel: '按住查看处理前',
                      visibleLabel: '原图',
                      useWorkbenchTheme: true,
                      bodyCompareTransient: bodyStart != null,
                      selected: comparing,
                      onCompare: (value) => unawaited(originalCompare(value)),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget workbenchPortraitTabs(bool idle, ColorScheme colors) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Row(
          children: [
            for (final (index, label) in ['面部', '皮肤', '身形'].indexed)
              Expanded(
                child: Semantics(
                  selected: tab == index,
                  child: TextButton(
                    key: ValueKey('workbench-portrait-tab-$index'),
                    style: TextButton.styleFrom(
                      backgroundColor: tab == index
                          ? colors.secondaryContainer
                          : Colors.transparent,
                      foregroundColor: tab == index
                          ? colors.primary
                          : colors.onSurfaceVariant,
                      disabledForegroundColor: tab == index
                          ? colors.primary
                          : colors.onSurfaceVariant.withValues(alpha: .55),
                      minimumSize: const Size(0, 34),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(7),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    onPressed: idle
                        ? () => unawaited(selectWorkbenchPortraitTab(index))
                        : null,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget workbenchPortraitGroup(String title, {Widget? action}) => Row(
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
          ),
        ),
      ),
      ?action,
    ],
  );

  Widget workbenchPortraitAction(
    String label,
    VoidCallback? onPressed, {
    bool highlighted = false,
    bool selected = false,
  }) => Builder(
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      final emphasized = highlighted || selected;
      return Semantics(
        selected: selected,
        child: TextButton(
          onPressed: onPressed == null
              ? null
              : () {
                  cancelBrushSizing();
                  onPressed();
                },
          style: TextButton.styleFrom(
            minimumSize: const Size(40, 32),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            textStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w400,
            ),
            foregroundColor: emphasized
                ? colors.primary
                : colors.onSurfaceVariant,
            disabledForegroundColor: selected ? colors.primary : null,
            backgroundColor: emphasized ? colors.secondaryContainer : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
          ),
          child: Text(label),
        ),
      );
    },
  );

  Widget workbenchPortraitDetails(
    String title,
    List<Widget> controls, {
    bool enabled = true,
    ValueChanged<bool>? onExpansionChanged,
  }) => Builder(
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      return ExpansionTile(
        key: PageStorageKey('workbench-portrait-details-$title'),
        enabled: enabled,
        onExpansionChanged: onExpansionChanged,
        title: Text(
          title,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
        minTileHeight: 44,
        tilePadding: const EdgeInsets.symmetric(horizontal: 6),
        childrenPadding: const EdgeInsets.symmetric(horizontal: 6),
        collapsedTextColor: colors.onSurfaceVariant,
        textColor: colors.primary,
        collapsedIconColor: colors.onSurfaceVariant,
        iconColor: colors.primary,
        shape: Border(top: BorderSide(color: colors.outlineVariant)),
        collapsedShape: Border(top: BorderSide(color: colors.outlineVariant)),
        children: controls,
      );
    },
  );

  Widget workbenchFaceChooser(bool idle) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    spacing: 4,
    children: [
      Builder(
        builder: (anchor) => workbenchPortraitAction(
          faces.isEmpty ? '选择人脸' : '人脸 ${selected + 1} / ${faces.length}',
          idle && faces.isNotEmpty
              ? () => unawaited(chooseOriginalFace(anchor))
              : null,
        ),
      ),
      Builder(
        builder: (anchor) => workbenchPortraitAction(
          '自动选脸',
          idle ? () => unawaited(detectFaces(anchor: anchor)) : null,
        ),
      ),
    ],
  );

  void setWorkbenchFaceTool({required bool blemish, bool inline = false}) {
    if (!workbenchPortraitIdle) return;
    cancelBrushSizing();
    refreshPortrait(() {
      notice = null;
      showOverlay = true;
      manual = !blemish;
      faceMode = blemish ? 2 : 1;
      healMode = blemish;
      selectionBrush = 0;
      if (!inline) workbenchAdvanced = true;
    });
  }

  List<Widget> workbenchFaceFields(bool idle) {
    const common = {
      'brightness': '提亮',
      'smoothing': '磨皮',
      'texture': '纹理保留',
      'light': '面部光影',
    };
    const fine = ['UNDER_EYE', 'EYE_DETAIL', 'EYE_WHITE', 'FILL', 'TEETH'];
    return [
      workbenchFaceChooser(idle),
      if (canShowBatchPortrait)
        workbenchPortraitAction(
          '同一人物批量精修',
          idle && canOpenBatchPortrait
              ? () => unawaited(openBatchPortrait())
              : null,
        ),
      workbenchPortraitGroup(
        '面部调整',
        action: workbenchPortraitAction(
          showOverlay ? '隐藏选框' : '显示选框',
          idle
              ? () {
                  refreshPortrait(() => showOverlay = !showOverlay);
                  unawaited(refreshPortraitOverlay());
                }
              : null,
        ),
      ),
      for (final f in originalFaceFields)
        if (common[f.$2] case final label?)
          originalValue(label, f.$2, chosen, action: 'face', min: f.$4),
      workbenchPortraitDetails('五官与补光', [
        if (faces.isNotEmpty && chosen['hasLandmarks'] != true)
          workbenchPortraitAction(
            '分析五官',
            idle ? () => unawaited(detectFaces()) : null,
          ),
        for (final f in originalFaceFields)
          if (fine.contains(f.$2))
            originalValue(
              f.$1,
              f.$2,
              chosen,
              action: 'face',
              permitted: f.$2 == 'FILL' || chosen['hasLandmarks'] == true,
            ),
      ]),
      Wrap(
        spacing: 4,
        children: [
          workbenchPortraitAction(
            '手动添加人脸',
            idle ? () => setWorkbenchFaceTool(blemish: false) : null,
          ),
          workbenchPortraitAction(
            '点按祛痘',
            idle ? () => setWorkbenchFaceTool(blemish: true) : null,
          ),
        ],
      ),
      workbenchPortraitDetails(
        '更多人像工具',
        workbenchInlineFaceTools(idle),
        enabled: idle,
        onExpansionChanged: (expanded) {
          if (!expanded && faceMode != 0) _workbenchFaceMode(0);
        },
      ),
    ];
  }

  List<Widget> workbenchSkinFields(bool idle) => [
    workbenchPortraitGroup(
      '皮肤调整',
      action: workbenchPortraitAction(
        '分析皮肤',
        idle
            ? () => unawaited(perform('media.retouchAnalyze', {'mode': 'skin'}))
            : null,
        highlighted: true,
      ),
    ),
    Builder(
      builder: (context) => Text(
        '范围 · 可见皮肤',
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontSize: 11,
        ),
      ),
    ),
    if (editingRegionId?.isNotEmpty != true) ...portraitSkinEntries(idle),
    for (final (label, key) in [
      ('磨皮', 'smoothing'),
      ('匀肤', 'EVENNESS'),
      ('去油光', 'SHINE'),
      ('纹理保留', 'TEXTURE'),
    ])
      originalValue(
        label,
        key,
        skin,
        action: 'skin',
        permitted: hasUsableSkin(data),
      ),
    workbenchPortraitDetails('逐人肤色', [
      workbenchFaceChooser(idle),
      originalValue('肤色冷暖', 'warmth', chosen, action: 'face', min: -100),
      originalValue('红润', 'redness', chosen, action: 'face', min: -100),
    ]),
    Wrap(
      spacing: 4,
      children: [
        workbenchPortraitAction(
          '自动祛痘',
          idle ? () => unawaited(originalAutoBlemishes()) : null,
        ),
        workbenchPortraitAction(
          '肤色与更多工具',
          idle ? openWorkbenchPortraitAdvanced : null,
        ),
      ],
    ),
  ];

  List<Widget> workbenchBodyFields(bool idle) => [
    workbenchPortraitGroup(
      '身体塑形',
      action: workbenchPortraitAction(
        '定位身体',
        idle ? () => unawaited(originalBodyAnalysis(true)) : null,
        highlighted: true,
      ),
    ),
    Wrap(
      spacing: 6,
      children: [
        for (final (index, label) in ['瘦身', '瘦腿', '拉长'].indexed)
          workbenchPortraitAction(
            label,
            idle
                ? () => refreshPortrait(() {
                    bodyTool = index;
                    showOverlay = true;
                  })
                : null,
            selected: index == bodyTool,
          ),
      ],
    ),
    originalValue('强度', 'amount', area, action: 'body'),
    originalValue(
      '背景保护',
      'protection',
      portrait,
      action: 'body',
      permitted: portrait['hasBodyMask'] == true,
    ),
    if (portrait['hasBodyMask'] != true)
      workbenchPortraitAction(
        '分析背景',
        idle ? () => unawaited(originalBodyAnalysis(false)) : null,
      ),
    if (bodyTool == 1)
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('单腿模式'),
        value: portrait['singleLeg'] == true,
        onChanged: idle
            ? (value) => unawaited(
                change('body', {'tool': bodyTool, 'singleLeg': value}),
              )
            : null,
      ),
    workbenchPortraitAction(
      '手动调整范围',
      idle
          ? () => refreshPortrait(() {
              showOverlay = true;
              bodyExpanded = true;
              workbenchAdvanced = true;
            })
          : null,
    ),
  ];
}
