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

extension _EditorPortraitMenu on _RetouchWorkspaceState {
  bool get menuPortraitIdle => workbenchPortraitIdle && !menuTransition;
  int get menuPortraitSection => patchMode
      ? 4
      : toolIntent == 'natural'
      ? 3
      : tab;

  Future<bool> commitEditorPortrait() async {
    if (!menuPortraitIdle || !originalPortraitReady) return false;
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
    if (!menuPortraitIdle || section == menuPortraitSection) return;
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
        if (!hasUsableSkin(data)) {
          await perform('media.retouchAnalyze', {
            'mode': 'skin',
          }, remember: false);
        }
      } else {
        await originalSection(section);
      }
    } finally {
      if (mounted && !exitRequested) {
        refreshPortrait(() => menuTransition = false);
      }
    }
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
            originalValue(
              '精修强度',
              'NATURAL',
              skin,
              action: 'skin',
              permitted: hasUsableSkin(data),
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
            SizedBox(
              height: math.max(44, 32 + 12 * scale),
              child: LayoutBuilder(
                builder: (context, bounds) => SingleChildScrollView(
                  key: const Key('editor-portrait-categories'),
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final entry in editorPortraitMenuEntries)
                        if (editingRegionId?.isNotEmpty != true ||
                            ![2, 4].contains(entry.$1))
                          SizedBox(
                            width: math.max(bounds.maxWidth / 5, 64 * scale),
                            child: TextButton(
                              key: ValueKey(
                                'editor-portrait-section-${entry.$1}',
                              ),
                              onPressed: idle
                                  ? () => unawaited(
                                      selectEditorPortraitSection(entry.$1),
                                    )
                                  : null,
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                foregroundColor: menuPortraitSection == entry.$1
                                    ? retouchOriginalAccent
                                    : retouchOriginalMuted,
                                minimumSize: const Size(44, 44),
                              ),
                              child: Text(
                                entry.$2,
                                maxLines: 1,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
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
