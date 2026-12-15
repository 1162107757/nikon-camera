part of 'editor.dart';

extension _EmbeddedEditorTools on _EditorPageState {
  Future<T?> openEmbeddedWorkspace<T>(
    Widget Function(
      ValueChanged<T?> finish,
      ValueChanged<VoidCallback?> backReady,
    )
    builder,
  ) {
    if (embeddedTool != null || !mounted || !sameOwner) return Future.value();
    widget.workbench?.onEditing();
    final result = Completer<T?>();
    final epoch = ++embeddedToolEpoch;
    embeddedPhotoViewportSize = editorPhotoViewportSize;
    void finish(T? value, {bool rebuild = true}) {
      if (result.isCompleted) return;
      if (epoch == embeddedToolEpoch) {
        void clear() {
          embeddedTool = null;
          embeddedBack = null;
          retireEmbeddedTool = null;
        }

        if (rebuild && mounted) {
          refreshWorkspace(clear);
        } else {
          clear();
        }
      }
      result.complete(value);
    }

    retireEmbeddedTool = () => finish(null, rebuild: false);
    final workspace = builder((value) => finish(value), (back) {
      if (epoch == embeddedToolEpoch && !result.isCompleted) {
        embeddedBack = back;
      }
    });
    refreshWorkspace(() => embeddedTool = workspace);
    return result.future;
  }

  Widget embeddedWorkspaceLayout(
    BuildContext context,
    Widget photo,
    Widget panel,
  ) {
    if (widget.workbench == null && panel is EditorPortraitMenuPanel) {
      final changed = (embeddedMenuCommit != null) != (panel.onCommit != null);
      embeddedMenuCommit = panel.onCommit;
      if (changed) {
        final epoch = embeddedToolEpoch;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && epoch == embeddedToolEpoch && embeddedTool != null) {
            refreshWorkspace(() {});
          }
        });
      }
      return LayoutBuilder(
        builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context)
              .scale(1)
              .clamp(1.0, 2.0);
          final controls = Column(
            children: [
              panel.history,
              modeStrip(
                scale,
                selectedMode: 8,
                enabled: panel.onCommit != null && !embeddedMenuCommitting,
                onSelect: (next) => unawaited(switchPortraitMenuMode(next)),
              ),
              Expanded(child: panel),
            ],
          );
          Widget fitControls(double height) {
            final minHeight = 48 + 67 * scale + 44 + 12 * (scale - 1) + 148;
            if (height >= minHeight) return controls;
            return LayoutBuilder(
              builder: (context, size) => FittedBox(
                fit: BoxFit.fill,
                child: SizedBox(
                  width: size.maxWidth,
                  height: minHeight,
                  child: controls,
                ),
              ),
            );
          }

          if (editorHorizontalLayout) {
            return Row(
              children: [
                Expanded(
                  child: KeyedSubtree(
                    key: const Key('editor-photo-viewport'),
                    child: photo,
                  ),
                ),
                SizedBox(
                  width: bounds.maxWidth * .46,
                  child: fitControls(bounds.maxHeight),
                ),
              ],
            );
          }
          final height =
              (embeddedPhotoViewportSize.height > 0
                      ? embeddedPhotoViewportSize.height
                      : bounds.maxHeight * .55)
                  .clamp(64.0, math.max(64.0, bounds.maxHeight - 180))
                  .toDouble();
          return Column(
            children: [
              SizedBox(
                height: height,
                child: KeyedSubtree(
                  key: const Key('editor-photo-viewport'),
                  child: photo,
                ),
              ),
              Expanded(child: fitControls(bounds.maxHeight - height)),
            ],
          );
        },
      );
    }
    if (widget.workbench != null) {
      if (panel is WorkbenchPortraitPanel) {
        widget.workbench?.controller._portraitSection = panel.section;
      }
      workbenchPortraitCommit = panel is WorkbenchPortraitPanel
          ? panel.onCommit
          : null;
      return workbenchScene(
        KeyedSubtree(key: const Key('editor-photo-viewport'), child: photo),
        panel,
        childTool: true,
      );
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        if (editorHorizontalLayout) {
          return Row(
            children: [
              Expanded(
                child: KeyedSubtree(
                  key: const Key('editor-photo-viewport'),
                  child: photo,
                ),
              ),
              SizedBox(width: bounds.maxWidth * .46, child: panel),
            ],
          );
        }
        final height =
            (embeddedPhotoViewportSize.height > 0
                    ? embeddedPhotoViewportSize.height
                    : panel is EditingToolPanel
                    ? bounds.maxHeight -
                          panel.preferredHeight.clamp(
                            math.min(96.0, bounds.maxHeight * .55),
                            bounds.maxHeight * .55,
                          )
                    : bounds.maxHeight * .61)
                .clamp(
                  math.min(100.0, math.max(0.0, bounds.maxHeight - 72)),
                  math.max(0.0, bounds.maxHeight - 72),
                )
                .toDouble();
        return Column(
          children: [
            SizedBox(
              height: height,
              child: KeyedSubtree(
                key: const Key('editor-photo-viewport'),
                child: photo,
              ),
            ),
            Expanded(child: panel),
          ],
        );
      },
    );
  }

  Future<void> switchPortraitMenuMode(int next) async {
    final commit = embeddedMenuCommit, task = editorPortraitMenuTask;
    if (next == 8 || embeddedMenuCommitting || commit == null || task == null) {
      return;
    }
    refreshWorkspace(() => embeddedMenuCommitting = true);
    try {
      if (!await commit()) return;
      await task;
      if (mounted && sameOwner && !leaving) selectWorkspaceMode(next);
    } finally {
      if (mounted) refreshWorkspace(() => embeddedMenuCommitting = false);
    }
  }

  bool get portraitMenuActionReady =>
      embeddedMenuMode == 8 &&
      embeddedMenuCommit != null &&
      !embeddedMenuCommitting;

  Future<void> finishPortraitMenuAction(Future<void> Function() action) async {
    final commit = embeddedMenuCommit, task = editorPortraitMenuTask;
    if (!portraitMenuActionReady || commit == null || task == null) return;
    refreshWorkspace(() => embeddedMenuCommitting = true);
    try {
      if (!await commit()) return;
      await task;
      if (mounted && sameOwner && !leaving) await action();
    } finally {
      if (mounted) refreshWorkspace(() => embeddedMenuCommitting = false);
    }
  }

  Json? get embeddedInitialFrame => preview == null
      ? null
      : {
          'path': preview,
          'width': displayedPhotoSize?.width.toInt() ?? 1,
          'height': displayedPhotoSize?.height.toInt() ?? 1,
          'sourceWidth':
              displayedOverlay?['sourceWidth'] ??
              widget.photo.info['width'] ??
              1,
          'sourceHeight':
              displayedOverlay?['sourceHeight'] ??
              widget.photo.info['height'] ??
              1,
          '_viewportContentRect': {
            'left': histogramContentRect.left,
            'top': histogramContentRect.top,
            'right': histogramContentRect.right,
            'bottom': histogramContentRect.bottom,
          },
          'sourceSha': sourceSha,
          'recipe': jsonDecode(
            jsonEncode(displayedOverlay?['recipe'] ?? recipe.data),
          ),
          '_detailRecipe': jsonDecode(
            jsonEncode(displayedOverlay?['recipe'] ?? recipe.data),
          ),
          '_detailRevision': displayedRevision,
          '_borrowedEditorFrame': true,
        };
}
