part of 'editor.dart';

extension _EditorCreative on _EditorPageState {
  void creativeChanged() {
    if (mounted) refreshWorkspace(() {});
  }

  Future<void> openCreative(String mode) async {
    if (!toolsEnabled || !sameOwner) return;
    await settleLocalAdjustments();
    if (!mounted || !sameOwner || !toolsEnabled) return;
    if (creativeController != null) closeCreative(false);
    checkpoint();
    late EditorCreativeController controller;
    controller = EditorCreativeController(
      state: widget.state,
      photo: widget.photo,
      owner: owner,
      recipe: recipe.clone().data,
      mode: mode,
      isCurrent: () =>
          mounted && sameOwner && identical(creativeController, controller),
      onPreview: (next, local) {
        if (!mounted ||
            !sameOwner ||
            !identical(creativeController, controller)) {
          return;
        }
        change(() {
          recipe = Recipe(data: next);
          if (local != null) {
            localQueue?.close();
            localQueue = null;
            localState = local;
            final regions = (local['regions'] as List? ?? [])
                    .map(object)
                    .toList(),
                index = (local['selectedIndex'] as num?)?.toInt() ?? -1;
            if (index >= 0 && index < regions.length) {
              selectedRegionId = regions[index]['id'] as String;
              regionAdjustments = Recipe(
                data: {
                  ...Recipe().data,
                  ...object(regions[index]['adjustments']),
                },
              );
            }
          }
        }, snapshot: false);
      },
    );
    refreshWorkspace(() {
      creativeReturnTab = tab;
      tab = mode == 'local' ? 1 : 0;
      selectedRegionId = null;
      regionAdjustments = null;
      clearRegionLayer();
      if (mode == 'local') regionLayerVisible = false;
      creativeController = controller;
      inlineColorPage = null;
    });
    controller.addListener(creativeChanged);
    panelRevision.value++;
    unawaited(controller.initialize());
  }

  void closeCreative(bool accept) {
    final controller = creativeController;
    if (controller == null) return;
    if (accept && controller.busy) return;
    if (accept && controller.mode == 'local') controller.commitLocal();
    final next = controller.mode == 'local'
        ? controller.committed
        : accept
        ? controller.candidate
        : controller.base;
    final restored = workflowCopy(next);
    controller.removeListener(creativeChanged);
    refreshWorkspace(() {
      creativeController = null;
      tab = creativeReturnTab ?? tab;
      creativeReturnTab = null;
    });
    controller.dispose();
    final different = jsonEncode(recipe.data) != jsonEncode(restored);
    void restore() {
      recipe = Recipe(data: restored);
      selectedRegionId = null;
      regionAdjustments = null;
      regionLayerVisible = true;
      clearRegionLayer();
    }

    if (different) {
      change(restore, snapshot: false);
    } else {
      refreshWorkspace(restore);
    }
    final fingerprint = recipe.data['localData'];
    unawaited(
      widget.state.core
          .call('local.describe', {'localData': fingerprint ?? ''})
          .then((value) {
            if (mounted &&
                sameOwner &&
                recipe.data['localData'] == fingerprint) {
              refreshWorkspace(() => localState = value);
            }
          }, onError: (Object _, StackTrace _) {}),
    );
    if (different) unawaited(saveDraft().catchError((_) {}));
    panelRevision.value++;
  }

  Widget creativeDock() {
    final dock = EditorCreativeDock(
      controller: creativeController!,
      onFinish: closeCreative,
      onMask: (visible) {
        refreshWorkspace(() => regionLayerVisible = visible);
        if (visible) {
          unawaited(refreshRegionLayer());
        } else {
          clearRegionLayer();
        }
      },
    );
    if (widget.workbench != null) return dock;
    return Container(
      height: menuDockHeight,
      decoration: const BoxDecoration(
        color: Color(0xff222d28),
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: dock,
    );
  }
}
