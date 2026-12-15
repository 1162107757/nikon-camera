part of 'retouch_workspace.dart';

/// The editor owns the surrounding navigation; this panel owns portrait edits.
class EditorPortraitMenuPanel extends EditingToolPanel {
  const EditorPortraitMenuPanel({
    super.key,
    required super.preferredHeight,
    required super.child,
    required this.onCommit,
    required this.history,
  });
  final Future<bool> Function()? onCommit;
  final Widget history;
}

/// Shared by the local portrait workspace and the editor's AI image flow.
class EditorPortraitCategories extends StatelessWidget {
  const EditorPortraitCategories({
    super.key,
    required this.selected,
    required this.enabled,
    required this.inRegion,
    required this.onSelect,
  });

  final int selected;
  final bool enabled, inRegion;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    return SizedBox(
      height: math.max(44, 32 + 12 * scale),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final unit = bounds.maxWidth / (inRegion ? 4.7 : 6.7);
          Widget category(int id, String label) {
            final wide = id == 3 || id == 5;
            return SizedBox(
              width: math.max(
                unit * (wide ? 1.35 : 1),
                (wide ? 60 : 43) * scale,
              ),
              child: TextButton(
                key: ValueKey('editor-portrait-section-$id'),
                onPressed: enabled ? () => onSelect(id) : null,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  foregroundColor: selected == id
                      ? retouchOriginalAccent
                      : retouchOriginalMuted,
                  minimumSize: const Size(44, 44),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (id == 5)
                        const Icon(Icons.auto_awesome_outlined, size: 14),
                      Text(
                        label,
                        maxLines: 1,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          return SingleChildScrollView(
            key: const Key('editor-portrait-categories'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (id, label, _) in editorPortraitMenuEntries)
                  if (!inRegion || (id != 2 && id != 4)) category(id, label),
              ],
            ),
          );
        },
      ),
    );
  }
}

extension _EditorPortraitMenu on _RetouchWorkspaceState {
  Json get portraitImageSize {
    final width =
        frame?['sourceWidth'] ?? frame?['width'] ?? widget.photo.info['width'];
    final height =
        frame?['sourceHeight'] ??
        frame?['height'] ??
        widget.photo.info['height'];
    return width is num && height is num && width > 1 && height > 1
        ? {'width': width.toInt(), 'height': height.toInt()}
        : {};
  }

  bool get menuPortraitIdle => workbenchPortraitIdle && !menuTransition;
  int get menuPortraitSection => patchMode
      ? 4
      : toolIntent == 'natural'
      ? 3
      : tab;

  Future<bool> commitEditorPortrait() async {
    if (!menuPortraitIdle || !originalPortraitReady) {
      return false;
    }
    refreshPortrait(() => menuTransition = true);
    try {
      await finishToneSelection();
      if (patchChildOpen) await finishInlinePatch(true);
      if (bodyStart != null) await finishOriginalBody(true);
      if (regionStart != null) await finishInlineRegion(true);
      if (!workbenchPortraitIdle ||
          patchChildOpen ||
          bodyStart != null ||
          regionStart != null) {
        return false;
      }
      applyWorkspace();
      return exitRequested;
    } finally {
      if (mounted && !exitRequested) {
        refreshPortrait(() => menuTransition = false);
      }
    }
  }

  Future<void> selectEditorPortraitSection(int section) async {
    if (!menuPortraitIdle || section == menuPortraitSection) {
      return;
    }
    if (section == 5) {
      widget.onPortraitAi?.call();
      return;
    }
    refreshPortrait(() => menuTransition = true);
    try {
      await finishToneSelection();
      if (patchChildOpen) await finishInlinePatch(true);
      if (bodyStart != null) await finishOriginalBody(true);
      if (!current || busy || patchChildOpen || bodyStart != null) return;
      if (section == 4) {
        await openOriginalPatch();
      } else if (section == 3) {
        // Opening a menu never silently applies a new look.
        refreshPortrait(() {
          tab = 1;
          choosingGroup = false;
          toolIntent = 'natural';
          skinParameter = 'NATURAL';
          manual = healMode = photoSampling = false;
        });
      } else {
        await originalSection(section);
      }
    } finally {
      if (mounted && !exitRequested) {
        refreshPortrait(() => menuTransition = false);
      }
    }
  }

  Future<void> openMenuBatchPortrait() async {
    if (!menuPortraitIdle || !canShowBatchPortrait) return;
    if (faces.isEmpty) {
      await detectFaces();
      if (!menuPortraitIdle || error != null) return;
      if (!canOpenBatchPortrait) {
        refreshPortrait(() => notice = '未识别到适合批量精修的人脸。');
        return;
      }
    }
    await openBatchPortrait();
  }

  Future<void> applyMenuNaturalLook(String name) async {
    if (!menuPortraitIdle) return;
    refreshPortrait(() => menuTransition = true);
    final settings = <String, int>{
      'smoothing': 0,
      'SHINE': 0,
      'EVENNESS': 0,
      'TEXTURE': 0,
      ...switch (name) {
        '清透' => {'NATURAL': 35, 'SHINE': 25, 'EVENNESS': 15},
        '柔和' => {'NATURAL': 45, 'smoothing': 25, 'TEXTURE': 25},
        _ => {'NATURAL': 50},
      },
    };
    try {
      await originalNatural(settings: settings);
      if (current && error == null) {
        refreshPortrait(() => menuNaturalLook = name);
      }
    } finally {
      if (mounted && !exitRequested) {
        refreshPortrait(() => menuTransition = false);
      }
    }
  }

  Widget buildEditorPortraitMenu() {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    if (skinToolActive) {
      return EditorPortraitMenuPanel(
        preferredHeight: 312 + (scale - 1) * 40,
        onCommit: null,
        history: const SizedBox.shrink(),
        child: buildPortraitSkinPanel(),
      );
    }
    final idle = menuPortraitIdle;
    final natural = menuPortraitSection == 3;
    final controls = patchMode
        ? <Widget>[
            Row(
              children: [
                Expanded(child: originalAction('修补', null, selected: true)),
                Expanded(
                  child: originalAction(
                    '还原上一笔',
                    idle && (data?['patchCount'] as int? ?? 0) > 0
                        ? () => unawaited(
                            perform('media.retouchChange', {
                              'action': 'removePatch',
                              'index': (data!['patchCount'] as int) - 1,
                            }),
                          )
                        : null,
                  ),
                ),
              ],
            ),
            originalBrushSlider(patch: true),
            const Center(
              child: Text(
                '单指涂抹 · 双指缩放和移动',
                style: TextStyle(fontSize: 11, color: retouchOriginalMuted),
              ),
            ),
          ]
        : natural
        ? <Widget>[
            SizedBox(
              height: 78,
              child: Row(
                children: [
                  for (final look in ['自然', '清透', '柔和'])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: TextButton(
                          key: ValueKey('editor-portrait-look-$look'),
                          onPressed: idle
                              ? () => unawaited(applyMenuNaturalLook(look))
                              : null,
                          style: TextButton.styleFrom(
                            foregroundColor: menuNaturalLook == look
                                ? retouchOriginalAccent
                                : retouchOriginalText,
                            backgroundColor: menuNaturalLook == look
                                ? const Color(0x252a3923)
                                : const Color(0x16101412),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const RetouchOriginalGlyph('natural', size: 23),
                              const SizedBox(height: 6),
                              Text(look, style: const TextStyle(fontSize: 11)),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (hasUsableSkin(data))
              originalValue('精修强度', 'NATURAL', skin, action: 'skin')
            else
              RetouchOriginalSlider(
                label: '精修强度',
                value: 0,
                min: 0,
                max: 100,
                // The slider tracks the pending value. Analyse just once
                // on release, then use the regular live slider above.
                onChanged: idle ? (_) {} : null,
                onChangeEnd: (value) {
                  if (menuPortraitIdle &&
                      menuPortraitSection == 3 &&
                      value.round() > 0) {
                    unawaited(
                      originalNatural(settings: {'NATURAL': value.round()}),
                    );
                  }
                },
              ),
            if (canShowBatchPortrait)
              workbenchPortraitAction(
                '同一人物批量精修',
                idle && (faces.isEmpty || canOpenBatchPortrait)
                    ? () => unawaited(openMenuBatchPortrait())
                    : null,
              ),
          ]
        : tab == 0
        ? originalFaceControls()
        : tab == 1
        ? originalSkinControls()
        : originalBodyControls();
    return EditorPortraitMenuPanel(
      key: const Key('editor-portrait-menu-panel'),
      preferredHeight: 224 + (scale - 1) * 64,
      onCommit: idle && originalPortraitReady ? commitEditorPortrait : null,
      history: SizedBox(
        height: 48,
        child: patchMode ? originalPatchUtilities() : originalUtilities(),
      ),
      child: ColoredBox(
        color: const Color(0xff232b26),
        child: Column(
          children: [
            EditorPortraitCategories(
              selected: menuPortraitSection,
              enabled: idle,
              inRegion: editingRegionId?.isNotEmpty == true,
              onSelect: (id) => unawaited(selectEditorPortraitSection(id)),
            ),
            Expanded(
              child: SingleChildScrollView(
                key: PageStorageKey(
                  'editor-portrait-controls-${menuPortraitSection == 4 ? 'patch' : toolIntent}',
                ),
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (error case final message?)
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: Text(
                          message,
                          style: const TextStyle(
                            color: Color(0xffffb4ab),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ...controls,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
