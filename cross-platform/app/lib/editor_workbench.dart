part of 'editor.dart';

/// Binds photo selection to the active editor's draft lifecycle.
class EditorWorkbenchController {
  _WorkbenchAdjustmentSection _adjustmentSection =
      _WorkbenchAdjustmentSection.light;
  final _adjustmentOffsets = <_WorkbenchAdjustmentSection, double>{};
  _EditorPageState? _editor;
  int? _tab;
  int _portraitSection = 0;
  bool _resumePortrait = false;

  Future<bool> beforeSwitch() =>
      _editor?.prepareWorkbenchPhotoSwitch() ?? Future.value(true);
}

class EditorWorkbenchChrome {
  const EditorWorkbenchChrome({
    required this.filmstrip,
    required this.controller,
    required this.onEditing,
    this.projectName = '',
    this.initialPreview,
    this.autoPresetControl,
    this.reception,
    this.delivery,
    this.onFirstLook,
    this.follow = true,
    this.onFollow,
    this.position = '',
    this.onStarredExport,
    this.portraitBatchPhotos,
  });

  final Widget filmstrip;
  final EditorWorkbenchController controller;
  final VoidCallback onEditing;
  final String projectName, position;
  final Widget? reception;
  final Widget? delivery;
  final VoidCallback? onFirstLook;
  final bool follow;
  final VoidCallback? onFollow;
  final Future<void> Function()? onStarredExport;
  final List<Photo> Function()? portraitBatchPhotos;

  /// The selected photo's filmstrip preview, shared with its thumbnail tile.
  final Future<ImageProvider?>? initialPreview;
  final Widget Function(Recipe recipe)? autoPresetControl;
}

extension _EditorWorkbench on _EditorPageState {
  Widget workbenchPhotoViewport(EditorWorkbenchChrome chrome) {
    final initial = chrome.initialPreview;
    if (initial == null) return photoViewport(showCompareButton: false);
    return FutureBuilder<ImageProvider?>(
      key: ValueKey(widget.photo.path),
      future: initial,
      builder: (_, snapshot) {
        if (!sameOwner) return photoViewport(showCompareButton: false);
        final provider = snapshot.data;
        const loading = Center(
          child: CircularProgressIndicator(color: _editorYellow),
        );
        return photoViewport(
          showCompareButton: false,
          initialPlaceholder: provider == null
              ? loading
              : Image(
                  key: const Key('workbench-photo-first-frame'),
                  image: provider,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => loading,
                ),
        );
      },
    );
  }

  Future<bool> prepareWorkbenchPhotoSwitch({
    bool resumePortraitAfterSwitch = true,
  }) async {
    if (!mounted ||
        !sameOwner ||
        ModalRoute.of(context)?.isCurrent == false ||
        switchingListPhoto ||
        leaving ||
        preparingFilter ||
        adjustingParameter ||
        analyzingCleanup ||
        colorToolActive ||
        exporting ||
        exportWindowOpen ||
        quickJob != null) {
      return false;
    }
    final resumePortrait = workbenchPortraitTask != null;
    if (embeddedTool != null || managingTools || resumePortrait) {
      if (!resumePortrait || !await finishWorkbenchPortrait()) return false;
    }
    if (!mounted || !sameOwner || leaving) return false;
    final controller = widget.workbench?.controller;
    if (!restored || revision == 0) {
      controller?._resumePortrait = resumePortrait && resumePortraitAfterSwitch;
      return true;
    }
    refreshWorkspace(() => switchingListPhoto = true);
    debounce?.cancel();
    previewGeneration++;
    previewQueue.reset();
    try {
      if (activeJob case final job?) {
        await widget.state.core.cancel(job);
      }
      if (!mounted || !sameOwner || leaving) return false;
      await saveDraft();
      if (!mounted || !sameOwner || leaving) return false;
      controller?._resumePortrait = resumePortrait && resumePortraitAfterSwitch;
      return true;
    } catch (failure) {
      if (mounted && sameOwner && !leaving) {
        report(context, '编辑草稿未能保存：$failure');
      }
      return false;
    } finally {
      if (mounted) refreshWorkspace(() => switchingListPhoto = false);
    }
  }

  void resumeWorkbenchPortraitAfterSwitch() {
    final controller = widget.workbench?.controller;
    if (!mounted ||
        !toolsEnabled ||
        preview == null ||
        controller?._editor != this ||
        controller?._resumePortrait != true) {
      return;
    }
    controller?._resumePortrait = false;
    selectWorkbenchMode(8);
  }

  void selectWorkbenchMode(int next) {
    if (!toolsEnabled || adjustingParameter) return;
    if (next == 8) {
      if (workbenchPortraitTask != null) return;
      workbenchPortraitRender = null;
      final task = openRetouch();
      workbenchPortraitTask = task;
      unawaited(
        task.whenComplete(() {
          if (identical(workbenchPortraitTask, task)) {
            workbenchPortraitTask = null;
            workbenchPortraitCommit = null;
          }
        }),
      );
      return;
    }
    widget.workbench?.controller._tab = next;
    refreshWorkspace(() => tab = next);
  }

  Future<bool> finishWorkbenchPortrait() async {
    final task = workbenchPortraitTask;
    final commit = workbenchPortraitCommit;
    if (task == null || commit == null || workbenchPortraitCommitting) {
      return false;
    }
    workbenchPortraitCommitting = true;
    try {
      if (!await commit() || !await task) return false;
      return mounted && sameOwner && !leaving && embeddedTool == null;
    } catch (failure) {
      if (mounted && sameOwner && !leaving) report(context, failure);
      return false;
    } finally {
      workbenchPortraitCommitting = false;
    }
  }

  Future<void> switchFromWorkbenchPortrait(int next) async {
    if (await finishWorkbenchPortrait()) selectWorkbenchMode(next);
  }

  Future<void> exportFromWorkbenchPortrait() async {
    if (!await finishWorkbenchPortrait()) return;
    await workbenchPortraitRender;
    if (mounted && sameOwner && !leaving) await export();
  }

  Future<void> leaveWorkbenchPortrait() async {
    if (await finishWorkbenchPortrait()) await leaveEditor();
  }

  void closeWorkbenchTools() {
    if (adjustingParameter) return;
    widget.workbench?.controller._tab = null;
    refreshWorkspace(() => tab = 0);
  }

  void chooseWorkbenchTool(int next) {
    if (widget.workbench?.controller._tab == next && next != 8) {
      closeWorkbenchTools();
    } else {
      selectWorkbenchMode(next);
    }
  }

  void toggleWorkbenchZoom() {
    final size = editorPhotoViewportSize;
    if (size.isEmpty) return;
    if (workbenchZoom.value.getMaxScaleOnAxis() > 1.01) {
      editingViewport.reset();
      workbenchZoom.value = Matrix4.identity();
      return;
    }
    const scale = 1.75;
    workbenchZoom.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setEntry(0, 3, size.width * (1 - scale) / 2)
      ..setEntry(1, 3, size.height * (1 - scale) / 2);
  }

  void scheduleWorkbenchZoomUpdate() {
    if (workbenchZoomUpdatePending) return;
    workbenchZoomUpdatePending = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      workbenchZoomUpdatePending = false;
      if (mounted) {
        workbenchZoomed.value = workbenchZoom.value.getMaxScaleOnAxis() > 1.01;
      }
    });
    binding.ensureVisualUpdate();
  }

  Future<void> toggleWorkbenchStar() async {
    if (!sameOwner) return;
    final state = widget.state;
    final photo = widget.photo;
    try {
      await state.starPhoto(
        photo,
        !state.starredPhotos.contains(photo.starKey),
      );
    } catch (_) {
      if (mounted && sameOwner) report(context, '星标未能更新，请重试。');
    }
  }

  Widget workbenchMonitorToolbar(
    EditorWorkbenchChrome chrome, {
    required bool compact,
    required bool iconOnly,
  }) => ColoredBox(
    color: workbenchMonitorBar,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: compact
                        ? chrome.position.replaceAll(' ', '')
                        : chrome.position,
                    style: const TextStyle(
                      color: workbenchMonitorText,
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                  if (chrome.position.isNotEmpty && !compact)
                    TextSpan(
                      text: chrome.follow ? '  ·  跟随最新' : '  ·  已锁定',
                      style: const TextStyle(
                        color: workbenchMonitorMuted,
                        fontSize: 11,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (chrome.onFirstLook != null)
            _workbenchMonitorButton(
              key: const Key('workbench-first-look'),
              icon: Icons.palette_outlined,
              label: '首张定色',
              iconOnly: iconOnly,
              onPressed: chrome.onFirstLook,
            ),
          _workbenchMonitorButton(
            key: const Key('workbench-compare'),
            icon: Icons.compare_outlined,
            label: '原图对比',
            iconOnly: compact,
            selected: compare,
            onPressed:
                toolsEnabled &&
                    preview != null &&
                    widget.photo.info['raw'] != true
                ? toggleEditorComparison
                : null,
          ),
          ValueListenableBuilder<bool>(
            valueListenable: workbenchZoomed,
            builder: (_, zoomed, _) {
              return _workbenchMonitorButton(
                key: const Key('workbench-zoom'),
                icon: zoomed
                    ? Icons.fit_screen_outlined
                    : Icons.zoom_in_rounded,
                label: zoomed ? '适应' : '放大',
                iconOnly: compact,
                onPressed: preview == null ? null : toggleWorkbenchZoom,
              );
            },
          ),
        ],
      ),
    ),
  );

  Widget _workbenchMonitorButton({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    bool selected = false,
    bool iconOnly = false,
  }) => TextButton(
    key: key,
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: selected
          ? const Color(0xffffcea9)
          : workbenchMonitorText,
      disabledForegroundColor: const Color(0xff807d73),
      backgroundColor: selected ? const Color(0xff44372a) : Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      minimumSize: const Size(48, 32),
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      textStyle: const TextStyle(fontSize: 11),
    ),
    child: iconOnly
        ? Tooltip(message: label, child: Icon(icon, size: 19))
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15),
              const SizedBox(width: 4),
              Text(label),
            ],
          ),
  );

  Widget workbenchPhotoInfo({required bool compact}) => ColoredBox(
    color: workbenchMonitorBar,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Expanded(
            child: FutureBuilder<PhotoDetails>(
              future: workbenchDetails,
              initialData: PhotoDetails.local(widget.photo),
              builder: (_, snapshot) {
                final photo = snapshot.data!;
                return Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: photo.name,
                        style: const TextStyle(
                          color: workbenchMonitorText,
                          fontFamily: 'monospace',
                          fontSize: 11,
                        ),
                      ),
                      if (photo.exposureSummary.isNotEmpty)
                        TextSpan(
                          text: '   ${photo.exposureSummary}',
                          style: const TextStyle(
                            color: workbenchMonitorMuted,
                            fontSize: 11,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                );
              },
            ),
          ),
          ?widget.workbench?.delivery,
          ListenableBuilder(
            listenable: widget.state,
            builder: (_, _) {
              final starred = widget.state.starredPhotos.contains(
                widget.photo.starKey,
              );
              return _workbenchMonitorButton(
                key: const Key('workbench-star'),
                icon: starred ? Icons.star_rounded : Icons.star_border_rounded,
                label: starred ? '已加星' : '加星',
                iconOnly: compact,
                selected: starred,
                onPressed: sameOwner ? toggleWorkbenchStar : null,
              );
            },
          ),
        ],
      ),
    ),
  );

  Future<void> _selectWorkbenchExport(bool portraitOpen) async {
    final extra = widget.workbench?.onStarredExport;
    if (extra == null || widget.state.starredPhotos.isEmpty) {
      if (portraitOpen) {
        await exportFromWorkbenchPortrait();
      } else {
        await export();
      }
      return;
    }
    widget.workbench?.onEditing();
    final starred = await showDialog<bool>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('导出照片'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('当前照片'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('本项目已加星照片'),
          ),
        ],
      ),
    );
    if (!mounted || !sameOwner || starred == null) return;
    if (starred) {
      if (await prepareWorkbenchPhotoSwitch(resumePortraitAfterSwitch: false) &&
          mounted &&
          sameOwner) {
        await extra();
      }
    } else if (portraitOpen) {
      await exportFromWorkbenchPortrait();
    } else {
      await export();
    }
  }

  Widget workbenchScene(Widget photo, Widget? panel, {bool childTool = false}) {
    final chrome = widget.workbench!;
    final colors = WorkbenchColors(Theme.of(context).brightness);
    final portrait = panel is WorkbenchPortraitPanel;
    final portraitSubpanel = panel is WorkbenchPortraitSubpanel;
    final insideAdjustment = childTool && !portrait && !portraitSubpanel;
    final needsPanelBack =
        insideAdjustment &&
        panel is! EditorColorPanel &&
        creativeController == null;
    final canClosePortrait =
        portrait && panel.onCommit != null && workbenchPortraitTask != null;
    final mode = portrait || portraitSubpanel ? 8 : chrome.controller._tab;
    final panelName = switch (mode) {
      0 => '预设',
      1 => '调节',
      8 => '人像',
      _ => '',
    };
    final panelHeight =
        (panel is EditingToolPanel ? panel.preferredHeight : 275.0) +
        (needsPanelBack ? WorkbenchSubtoolBack.height : 0);
    final toolTheme = colors.toolTheme(
      hueviaTheme(
        colors.dark ? Brightness.dark : Brightness.light,
        home: false,
      ),
    );
    final dock = panel == null
        ? null
        : Theme(
            data: toolTheme,
            child: Material(
              key: const Key('workbench-tool-inspector'),
              color: colors.surface,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border:
                      MediaQuery.orientationOf(context) == Orientation.landscape
                      ? Border(left: BorderSide(color: colors.line))
                      : Border(top: BorderSide(color: colors.line)),
                ),
                child: Column(
                  children: [
                    if (!childTool || portrait)
                      WorkbenchToolHeader(
                        title: panelName,
                        actions: [
                          if (!portrait) ...[
                            WorkbenchToolAction(
                              icon: Icons.undo_rounded,
                              label: '撤销',
                              onPressed: toolsEnabled && undo.isNotEmpty
                                  ? () => unawaited(history(false))
                                  : null,
                            ),
                            WorkbenchToolAction(
                              icon: Icons.redo_rounded,
                              label: '重做',
                              onPressed: toolsEnabled && redo.isNotEmpty
                                  ? () => unawaited(history(true))
                                  : null,
                            ),
                            WorkbenchToolAction(
                              icon: Icons.restart_alt_rounded,
                              label: '恢复原图',
                              onPressed: toolsEnabled
                                  ? () {
                                      chrome.onEditing();
                                      unawaited(resetPhoto());
                                    }
                                  : null,
                            ),
                          ],
                          WorkbenchToolAction(
                            key: const Key('workbench-close-tools'),
                            icon: Icons.close_rounded,
                            label: '收起编辑工具',
                            onPressed: portrait
                                ? canClosePortrait
                                      ? () async {
                                          if (await finishWorkbenchPortrait()) {
                                            closeWorkbenchTools();
                                          }
                                        }
                                      : null
                                : adjustingParameter
                                ? null
                                : closeWorkbenchTools,
                          ),
                        ],
                      ),
                    if (needsPanelBack)
                      WorkbenchToolHeader(
                        title: '进阶',
                        leading: WorkbenchSubtoolBack(
                          key: const Key('workbench-advanced-panel-back'),
                          onPressed: () => unawaited(leaveEditor()),
                        ),
                        actions: const [],
                      ),
                    Expanded(child: panel),
                  ],
                ),
              ),
            ),
          );
    return CameraWorkbenchLayout(
      colors: colors,
      header: WorkbenchProjectHeader(
        colors: colors,
        projectName: chrome.projectName,
        reception: chrome.reception,
        onBack: childTool && !portrait
            ? null
            : portrait
            ? leaveWorkbenchPortrait
            : leaveEditor,
      ),
      viewer: ColoredBox(
        key: const Key('workbench-viewer'),
        color: workbenchMonitor,
        child: LayoutBuilder(
          builder: (context, bounds) {
            // Allow for the inspector and filmstrip, not just screen width.
            // Reserve the photo index before showing secondary button labels.
            final width = bounds.maxWidth - 12;
            final em = MediaQuery.textScalerOf(context).scale(11);
            return Column(
              children: [
                if (!childTool)
                  workbenchMonitorToolbar(
                    chrome,
                    compact: width < 90 + 17 * em,
                    iconOnly: width < 126 + 9 * em,
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: ClipRect(child: photo),
                  ),
                ),
                if (!childTool || portrait || portraitSubpanel)
                  workbenchPhotoInfo(compact: width < 64 + 13 * em),
              ],
            );
          },
        ),
      ),
      filmstrip: ValueListenableBuilder(
        valueListenable: workbenchFilmstrip,
        builder: (context, film, _) => film ?? const SizedBox.shrink(),
      ),
      inspector: dock,
      inspectorHeight: panelHeight,
      footer: WorkbenchDock(
        colors: colors,
        follow: chrome.follow,
        onFollow: chrome.onFollow,
        selectedTool: panel == null ? null : mode,
        onReturnToSelectedTool:
            insideAdjustment &&
                (embeddedBack != null || creativeController != null)
            ? () => unawaited(leaveEditor())
            : null,
        onTool: childTool
            ? canClosePortrait
                  ? (next) {
                      if (next != 8) {
                        unawaited(switchFromWorkbenchPortrait(next));
                      }
                    }
                  : null
            : toolsEnabled
            ? chooseWorkbenchTool
            : null,
        onExport:
            (portrait
                ? canClosePortrait
                : !childTool && toolsEnabled && preview != null)
            ? () => unawaited(_selectWorkbenchExport(portrait))
            : null,
      ),
    );
  }

  Widget workbenchControls(EditorWorkbenchChrome chrome) {
    final autoPreset = tab == 0 && chrome.autoPresetControl != null
        ? chrome.autoPresetControl!(recipe.clone())
        : null;
    return Column(
      children: [
        if (histogram.visible) histogramPanel(),
        Expanded(
          child: tab == 1
              ? workbenchAdjustments()
              : workbenchFilterDock(autoPreset: autoPreset),
        ),
      ],
    );
  }
}
