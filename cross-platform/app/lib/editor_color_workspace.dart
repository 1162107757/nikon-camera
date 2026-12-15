part of 'editor.dart';

/// The original colour dialogs keep a photograph above a compact control pane.
/// Changes remain tentative until Apply; Back and Cancel restore the entry state.
extension _EditorColorWorkspace on _EditorPageState {
  bool get colorFrameMatchesRecipe {
    final size = displayedPhotoSize;
    if (preview == null ||
        size == null ||
        !size.width.isFinite ||
        !size.height.isFinite ||
        displayedRevision != revision ||
        detailRefreshPending ||
        rendering ||
        (debounce?.isActive ?? false) ||
        displayedOverlay?['recipe'] is! Map) {
      return false;
    }
    // Compare the complete accepted recipe: local edits, RAW settings,
    // geometry and border all determine the displayed pixels and image plane.
    // The render queue adds an empty localData even to recipes without one.
    final accepted = object(displayedOverlay!['recipe']);
    final expected = recipe.clone().data;
    accepted.putIfAbsent('localData', () => '');
    expected.putIfAbsent('localData', () => '');
    return jsonEncode(accepted) == jsonEncode(expected);
  }

  void beginColorGesture() {
    if (!toolsEnabled) return;
    checkpoint();
    beginParameterGesture();
  }

  Widget compactColorControls(
    int page, {
    bool showPaletteReadouts = false,
    VoidCallback? onUndo,
    VoidCallback? onRedo,
  }) => legacyColorControls(
    page,
    paletteHeight: 108,
    compactPalette: true,
    compactEditor: true,
    showPaletteReadouts: showPaletteReadouts,
    onUndo: onUndo,
    onRedo: onRedo,
  );

  Widget legacyColorControls(
    int page, {
    double paletteHeight = 208,
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    ValueChanged<bool>? onExpanded,
    bool compactPalette = false,
    bool showPaletteReadouts = true,
    bool compactEditor = false,
  }) {
    if (page == 5) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: CurveControl(
          compact: compactEditor,
          curves:
              (adjustmentRecipe.data['curves'] as List? ??
                      List.generate(4, (_) => [0, 0, 255, 255]))
                  .map((row) => List<int>.from(row as List))
                  .toList(),
          enabled: toolsEnabled,
          onStart: beginColorGesture,
          onEnd: endParameterGesture,
          onChanged: (value) => changeAdjustment(
            () => adjustmentRecipe.data['curves'] = value,
            snapshot: false,
          ),
        ),
      );
    }
    if (page == 6) {
      return LegacyHslControls(
        compact: compactEditor,
        values: List<int>.from(
          adjustmentRecipe.data['hsl'] as List? ?? List.filled(24, 0),
        ),
        selectedBand: hslBand,
        onBandChanged: (band) {
          if (!toolsEnabled) return;
          refreshWorkspace(() => hslBand = band);
          panelRevision.value++;
        },
        enabled: toolsEnabled,
        onStart: beginColorGesture,
        onEnd: endParameterGesture,
        onChanged: (values) => changeAdjustment(
          () => adjustmentRecipe.data['hsl'] = values,
          snapshot: false,
        ),
      );
    }
    if (page == 2) {
      final value = object(adjustmentRecipe.data['palette'] ?? {});
      return LegacyPaletteControls(
        color: value['color'] as int? ?? 0,
        tone: value['tone'] as int? ?? 0,
        amount: value['amount'] as int? ?? 100,
        scope: adjustmentScope,
        padHeight: paletteHeight,
        compact: compactPalette,
        showReadouts: showPaletteReadouts,
        enabled: toolsEnabled,
        onStart: beginColorGesture,
        onEnd: endParameterGesture,
        onUndo: onUndo,
        onRedo: onRedo,
        onChanged: (color, tone, amount) => changeAdjustment(() {
          adjustmentRecipe.data['palette'] = {
            'color': color,
            'tone': tone,
            'amount': amount,
          };
        }, snapshot: false),
        onReset: resetPalette,
      );
    }
    final value = object(adjustmentRecipe.data['cleanup'] ?? {});
    return LegacyCleanupControls(
      amount: value['amount'] as int? ?? 0,
      haze: value['haze'] as int? ?? 100,
      noise: value['noise'] as int? ?? 100,
      hasAnalysis:
          (adjustmentRecipe.data['cleanupData'] as String? ?? '').isNotEmpty,
      analyzing: analyzingCleanup,
      enabled: toolsEnabled,
      onStart: beginColorGesture,
      onEnd: endParameterGesture,
      onUndo: onUndo,
      onRedo: onRedo,
      onExpandedChanged: onExpanded,
      onAnalyze: () => unawaited(analyzeCleanup()),
      onCancelAnalysis: analyzingCleanup && activeJob != null
          ? () => unawaited(widget.state.core.cancel(activeJob!))
          : null,
      onChanged: (amount, haze, noise) => changeAdjustment(() {
        adjustmentRecipe.data['cleanup'] = {
          'amount': amount,
          'haze': haze,
          'noise': noise,
        };
      }, snapshot: false),
      onReset: () {
        beginColorGesture();
        changeAdjustment(() {
          adjustmentRecipe.data.remove('cleanupData');
          adjustmentRecipe.data['cleanup'] = {
            'amount': 0,
            'haze': 100,
            'noise': 100,
          };
        }, snapshot: false);
        endParameterGesture();
      },
    );
  }

  Future<void> advancedColorTool(int page) async {
    if (!toolsEnabled || colorToolActive) return;
    if (widget.workbench == null) {
      refreshWorkspace(() {
        tab = 1;
        inlineColorPage = page;
      });
      if (page == 7 &&
          (adjustmentRecipe.data['cleanupData'] as String? ?? '').isEmpty) {
        unawaited(analyzeCleanup());
      }
      return;
    }
    refreshWorkspace(() => colorToolActive = true);
    try {
      await settleLocalAdjustments();
      if (mounted && toolsEnabled && !colorFrameMatchesRecipe) {
        await render(readOnly: true);
      }
    } catch (failure) {
      if (mounted) {
        refreshWorkspace(() => colorToolActive = false);
        report(context, failure);
      }
      return;
    }
    if (!mounted || !toolsEnabled || !colorFrameMatchesRecipe) {
      if (mounted) refreshWorkspace(() => colorToolActive = false);
      return;
    }
    final before = recipe.clone(), regionBefore = selectedRegionId;
    final savedUndo = undo.map((v) => v.clone()).toList();
    final savedRedo = redo.map((v) => v.clone()).toList();
    final beforeCompare = compare;
    final entryOverlay = object(jsonDecode(jsonEncode(displayedOverlay)));
    String? entryImage;
    final entry = preview;
    if (entry != null &&
        p.isWithin(p.join(widget.state.core.root, 'previews'), entry)) {
      try {
        final copy = p.join(
          widget.state.core.root,
          'previews',
          'colour-entry-${DateTime.now().microsecondsSinceEpoch}${p.extension(entry)}',
        );
        entryImage = (await File(entry).copy(copy)).path;
      } on FileSystemException {
        /* The normal photo preview remains available. */
      }
    }
    if (!mounted || !sameOwner) {
      if (mounted) refreshWorkspace(() => colorToolActive = false);
      await discardPreview(entryImage);
      return;
    }
    debounce?.cancel();
    undo.clear();
    redo.clear();
    refreshWorkspace(() {
      colorToolActive = true;
      compare = false;
    });
    var working = false, closing = false;
    final title = switch (page) {
      2 => '调色盘',
      5 => '曲线',
      6 => 'HSL',
      7 => '去灰',
      _ => _editorColorPanelTitle(page),
    };
    if (page == 7 &&
        (adjustmentRecipe.data['cleanupData'] as String? ?? '').isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && sameOwner && colorToolActive && !closing) {
          unawaited(analyzeCleanup());
        }
      });
    }
    bool? applied;
    int? nextColorTool;
    var changed = false;
    try {
      applied = await openEmbeddedWorkspace<bool>(
        (complete, backReady) => Builder(
          builder: (toolContext) => StatefulBuilder(
            builder: (_, refresh) {
              Future<void> finish(bool accept, {int? next}) async {
                if (working || closing) return;
                refresh(() {
                  working = true;
                });
                if (!accept && analyzingCleanup) {
                  final job = activeJob;
                  refreshWorkspace(() {
                    activeJob = null;
                    analyzingCleanup = false;
                  });
                  if (job != null) {
                    try {
                      await widget.state.core.cancel(job);
                    } catch (_) {
                      /* The retired analysis cannot install its result. */
                    }
                  }
                }
                if (accept && mounted && sameOwner) {
                  try {
                    await settleLocalAdjustments();
                    if (jsonEncode(recipe.data) != jsonEncode(before.data) ||
                        !colorFrameMatchesRecipe) {
                      await render(readOnly: true);
                    }
                    if (!mounted ||
                        !sameOwner ||
                        error != null ||
                        displayedRevision != revision) {
                      if (toolContext.mounted) refresh(() => working = false);
                      return;
                    }
                  } catch (failure) {
                    if (mounted && sameOwner) {
                      refreshWorkspace(() => error = '$failure');
                    }
                    if (toolContext.mounted) refresh(() => working = false);
                    panelRevision.value++;
                    return;
                  }
                }
                if (!toolContext.mounted) return;
                refresh(() => closing = true);
                await WidgetsBinding.instance.endOfFrame;
                if (toolContext.mounted) {
                  nextColorTool = accept && sameOwner ? next : null;
                  complete(accept && sameOwner);
                }
              }

              Future<void> stepHistory(bool forward) async {
                if (working || !toolsEnabled) return;
                refresh(() => working = true);
                await history(forward);
                if (toolContext.mounted) refresh(() => working = false);
              }

              Future<void> editPaletteNumber(
                BuildContext dialogContext,
                bool color,
              ) async {
                final palette = object(adjustmentRecipe.data['palette'] ?? {});
                final key = color ? 'color' : 'tone';
                final number = await showLegacyColorNumberInput(
                  dialogContext,
                  title: color ? '颜色 · 清淡至鲜艳' : '影调 · 低对比至高对比',
                  value: palette[key] as int? ?? 0,
                  min: -100,
                  max: 100,
                );
                if (!toolContext.mounted ||
                    !sameOwner ||
                    !toolsEnabled ||
                    working ||
                    closing ||
                    number == null) {
                  return;
                }
                beginColorGesture();
                changeAdjustment(() {
                  adjustmentRecipe.data['palette'] = {
                    'color': color ? number : palette['color'] as int? ?? 0,
                    'tone': color ? palette['tone'] as int? ?? 0 : number,
                    'amount': palette['amount'] as int? ?? 100,
                  };
                }, snapshot: false);
                endParameterGesture();
              }

              backReady(() => unawaited(finish(false)));
              return Theme(
                data: workspaceTheme,
                child: ValueListenableBuilder<int>(
                  valueListenable: panelRevision,
                  builder: (_, _, _) {
                    Widget controls() => AbsorbPointer(
                      absorbing: working || closing || !sameOwner,
                      child: SingleChildScrollView(
                        key: const Key('legacy-color-controls-scroll'),
                        child: compactColorControls(
                          page,
                          onUndo: undo.isNotEmpty
                              ? () => unawaited(stepHistory(false))
                              : null,
                          onRedo: redo.isNotEmpty
                              ? () => unawaited(stepHistory(true))
                              : null,
                        ),
                      ),
                    );
                    Widget photo() => photoViewport(
                      viewContext: toolContext,
                      compareButtonAtBottom: page == 2 || page == 7,
                      compareReadOnly: true,
                    );
                    final ready = !working && !closing && sameOwner;
                    return embeddedWorkspaceLayout(
                      toolContext,
                      KeyedSubtree(
                        key: const Key('legacy-color-photo-stage'),
                        child: photo(),
                      ),
                      EditorColorPanel(
                        key: const Key('workbench-color-panel'),
                        backKey: const Key('workbench-color-panel-back'),
                        title: sameOwner ? title : '账号已改变',
                        hint: page == 5 ? '拖动控制点' : null,
                        onBack: ready ? () => unawaited(finish(false)) : null,
                        controls: editorHorizontalLayout
                            ? Align(
                                alignment: Alignment.topCenter,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 330,
                                  ),
                                  child: controls(),
                                ),
                              )
                            : controls(),
                        footer: EditorColorPanelActions(
                          applyKey: page == 2
                              ? const Key('palette-apply')
                              : null,
                          working: working,
                          onCancel: ready
                              ? () => unawaited(finish(false))
                              : null,
                          onApply: ready && !analyzingCleanup
                              ? () => unawaited(finish(true))
                              : null,
                          middle: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Builder(
                                builder: (anchor) => WorkbenchToolAction(
                                  icon: Icons.brush_outlined,
                                  label: '涂抹范围，当前$adjustmentScope',
                                  onPressed: ready && toolsEnabled
                                      ? () => unawaited(
                                          showRegionScope(
                                            anchorContext: anchor,
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                              if (page == 2)
                                Builder(
                                  builder: (anchor) =>
                                      PopupMenuButton<VoidCallback>(
                                        key: const Key(
                                          'workbench-palette-menu',
                                        ),
                                        tooltip: '调色盘更多操作',
                                        enabled:
                                            ready &&
                                            toolsEnabled &&
                                            !adjustingParameter,
                                        icon: const Icon(
                                          Icons.more_horiz,
                                          size: 18,
                                        ),
                                        onSelected: (action) => action(),
                                        itemBuilder: (_) => [
                                          PopupMenuItem(
                                            value: () => unawaited(
                                              editPaletteNumber(anchor, true),
                                            ),
                                            child: const Text('颜色数值'),
                                          ),
                                          PopupMenuItem(
                                            value: () => unawaited(
                                              editPaletteNumber(anchor, false),
                                            ),
                                            child: const Text('影调数值'),
                                          ),
                                          PopupMenuItem(
                                            value: () =>
                                                unawaited(stepHistory(false)),
                                            enabled: undo.isNotEmpty,
                                            child: const Text('撤销调色盘'),
                                          ),
                                          PopupMenuItem(
                                            value: () =>
                                                unawaited(stepHistory(true)),
                                            enabled: redo.isNotEmpty,
                                            child: const Text('重做调色盘'),
                                          ),
                                          PopupMenuItem(
                                            value: resetPalette,
                                            child: const Text('重置调色盘'),
                                          ),
                                          const PopupMenuDivider(),
                                          for (final (id, label) in const [
                                            (5, '曲线'),
                                            (6, 'HSL'),
                                            (7, '去灰'),
                                          ])
                                            PopupMenuItem(
                                              value: () => unawaited(
                                                finish(true, next: id),
                                              ),
                                              child: Text(label),
                                            ),
                                        ],
                                      ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      );
      if (!mounted || !sameOwner) return;
      await settleLocalAdjustments();
      if (!mounted || !sameOwner) return;
      changed = jsonEncode(recipe.data) != jsonEncode(before.data);
      if (changed) refreshWorkspace(() => managingTools = true);
      if (applied != true && changed) {
        debounce?.cancel();
        previewGeneration++;
        previewQueue.reset();
        revision++;
        refreshWorkspace(() {
          recipe = before.clone();
          selectedRegionId = regionBefore;
          compare = beforeCompare;
          if (entryImage != null) {
            final discarded = preview;
            preview = entryImage;
            entryImage = null;
            displayedOverlay = entryOverlay;
            displayedRevision = revision;
            if (discarded != null && discarded != preview) {
              unawaited(discardPreview(discarded));
            }
          }
        });
        await reloadLocalState();
      } else if (applied != true) {
        refreshWorkspace(() {
          selectRegion(regionBefore);
          compare = beforeCompare;
        });
      }
      undo
        ..clear()
        ..addAll(savedUndo);
      redo
        ..clear()
        ..addAll(savedRedo);
      if (applied == true && changed) {
        undo.add(before);
        if (undo.length > 40) undo.removeAt(0);
        redo.clear();
      }
    } finally {
      unawaited(discardPreview(entryImage));
      if (mounted && sameOwner) {
        if (applied == true && changed) {
          try {
            await saveDraft();
          } catch (failure) {
            if (mounted && sameOwner) report(context, failure);
          }
        }
        if (mounted && sameOwner) {
          refreshWorkspace(() {
            colorToolActive = false;
            adjustingParameter = false;
            managingTools = false;
          });
          panelRevision.value++;
          if (changed) unawaited(render());
        }
      }
    }
    if (nextColorTool != null && applied == true && mounted && sameOwner) {
      await advancedColorTool(nextColorTool!);
    }
  }

  void resetPalette() {
    if (!toolsEnabled) return;
    beginColorGesture();
    changeAdjustment(
      () => adjustmentRecipe.data['palette'] = {
        'color': 0,
        'tone': 0,
        'amount': 100,
      },
      snapshot: false,
    );
    endParameterGesture();
  }
}
