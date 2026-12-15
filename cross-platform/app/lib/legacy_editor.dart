part of 'editor.dart';

const _editorYellow = Color(0xffffe335);
const _editorWhite = Color(0xfff4f5f7);
const _editorMuted = Color(0xffc8cdca);
const _editorFilterSurface = Color(0xe5232b26);
const _editorActionSurface = Color(0x9c101412);

extension _LegacyWorkspace on _EditorPageState {
  Future<bool> openRetouch({bool patch = false, int section = 3}) async {
    final active = editorPortraitMenuTask;
    if (active != null) return active;
    final task = runRetouchWorkspace(patch: patch, section: section);
    editorPortraitMenuTask = task;
    try {
      return await task;
    } finally {
      if (identical(editorPortraitMenuTask, task)) {
        editorPortraitMenuTask = null;
      }
    }
  }

  Future<bool> runRetouchWorkspace({
    bool patch = false,
    int section = 3,
  }) async {
    if (!toolsEnabled) return false;
    widget.workbench?.onEditing();
    EditingDetailHandoff? initialDetails, returnDetails, returnOriginalDetails;
    bool Function()? entryCurrent;
    var changed = false;
    final entryMedia = MediaQuery.of(context);

    void discardDetails() {
      initialDetails?.dispose();
      returnDetails?.dispose();
      returnOriginalDetails?.dispose();
      initialDetails = returnDetails = returnOriginalDetails = null;
    }

    void captureDetails() {
      discardDetails();
      initialDetails = effectDetails?.captureHandoff();
      returnDetails = effectDetails?.captureHandoff();
      if (compare) returnOriginalDetails = comparisonDetails?.captureHandoff();
    }

    // Capture before the busy state can disable and clear either parent tile.
    if (editorFrameMatchesRecipe) captureDetails();
    debounce?.cancel();
    refreshWorkspace(() {
      retouchDetailHandoffPending = true;
      managingTools = true;
      workbenchPortraitOpen = widget.workbench != null;
      if (widget.workbench == null && !patch) embeddedMenuMode = 8;
    });
    try {
      await settleLocalAdjustments();
      if (activeJob != null) await widget.state.core.cancel(activeJob!);
      if (!mounted || !sameOwner) return false;
      if (!editorFrameMatchesRecipe) {
        discardDetails();
        previewGeneration++;
        previewQueue.reset();
        refreshWorkspace(() => managingTools = false);
        await render(readOnly: true);
        if (!mounted || !sameOwner) return false;
        refreshWorkspace(() => managingTools = true);
        if (!editorFrameMatchesRecipe) return false;
        captureDetails();
      } else if (initialDetails == null) {
        // An already accepted native tile may have completed while local edits
        // settled; give the first child frame that latest independent handle.
        captureDetails();
      }
      final frozen = recipe.clone().data, fingerprint = jsonEncode(recipe.data);
      final targetRegion = selectedRegionId;
      final targetName = selectedRegion?['name'] as String?;
      final acceptedPath = preview, acceptedOverlay = displayedOverlay;
      final acceptedRevision = revision, acceptedSha = sourceSha;
      final source = widget.photo.path;
      bool current() =>
          mounted &&
          sameOwner &&
          !leaving &&
          widget.photo.path == source &&
          sourceSha == acceptedSha &&
          revision == acceptedRevision &&
          preview == acceptedPath &&
          identical(displayedOverlay, acceptedOverlay) &&
          jsonEncode(recipe.data) == fingerprint &&
          selectedRegionId == targetRegion;
      entryCurrent = current;
      final workspace = openEmbeddedWorkspace<Json>(
        (finish, backReady) => RetouchWorkspace(
          state: widget.state,
          photo: widget.photo,
          owner: owner,
          recipe: frozen,
          isCurrent: current,
          patch: patch,
          regionId: patch ? null : targetRegion,
          regionName: patch ? null : targetName,
          embedded: true,
          onFinished: finish,
          onBackReady: backReady,
          viewportState: editingViewport,
          embeddedLayoutBuilder: embeddedWorkspaceLayout,
          initialFrame: embeddedInitialFrame,
          initialDetails: initialDetails,
          workbench: widget.workbench != null,
          initialWorkbenchSection:
              widget.workbench?.controller._portraitSection ?? 0,
          menuLayout: widget.workbench == null && !patch,
          initialMenuSection: section,
          onPortraitAi: () => unawaited(
            finishPortraitMenuAction(() async => aiEdit.openPortrait()),
          ),
          onBatchPortrait: (localData, face) async {
            if (!current()) return;
            final project = widget.workbench?.portraitBatchPhotos;
            final candidates =
                project?.call() ?? List<Photo>.of(widget.state.photos);
            await hueRootPage<void>(
              context,
              MaterialPageRoute(
                builder: (_) => PortraitBatchPage(
                  state: widget.state,
                  source: widget.photo,
                  sourceSha: acceptedSha,
                  recipe: {...frozen, 'localData': localData},
                  sourceFace: face,
                  candidates: candidates,
                  albumLabel: project == null ? '应用相册' : '同组照片',
                  owner: owner,
                  isSourceCurrent: current,
                ),
              ),
            );
          },
        ),
      );
      final toolEpoch = embeddedToolEpoch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            toolEpoch != embeddedToolEpoch ||
            embeddedTool == null) {
          return;
        }
        // The child has laid out and consumed its independent same-profile HD
        // clone. Only now stop the parent's native requests and release its tile.
        refreshWorkspace(() => retouchDetailHandoffPending = false);
        effectDetails?.setEnabled(false);
        comparisonDetails?.setEnabled(false);
      });
      final result = await workspace;
      if (result == null || !current()) return false;
      changed = result['localData'] != (recipe.data['localData'] ?? '');
      if (!changed) return true;
      checkpoint();
      pauseEditorDetails();
      revision++;
      refreshWorkspace(() {
        recipe.data['localData'] = result['localData'];
        if (result['regionId'] is String &&
            (result['regionId'] as String).isNotEmpty) {
          selectedRegionId = result['regionId'] as String;
        }
        installLocalState(result);
        compare = false;
      });
      panelRevision.value++;
      unawaited(saveDraft().catchError((_) {}));
      return true;
    } catch (failure) {
      if (mounted) report(context, failure);
      return false;
    } finally {
      if (mounted) {
        refreshWorkspace(() {
          retouchDetailHandoffPending = false;
          managingTools = false;
          workbenchPortraitOpen = false;
          embeddedMenuMode = null;
          embeddedMenuCommit = null;
        });
        if (changed) {
          final nextFrame = render();
          if (widget.workbench != null) workbenchPortraitRender = nextFrame;
          unawaited(nextFrame);
        } else if (entryCurrent?.call() == true && editorFrameMatchesRecipe) {
          final bindings = editorDetailBindings(viewContext: context);
          final knownViewport = MediaQuery.of(context) == entryMedia;
          restoreEditorDetailHandoff(
            bindings.effect,
            returnDetails,
            knownViewport: knownViewport,
          );
          returnDetails = null;
          restoreEditorDetailHandoff(
            bindings.original,
            returnOriginalDetails,
            knownViewport: knownViewport,
          );
          returnOriginalDetails = null;
        }
      }
      discardDetails();
    }
  }

  bool get toolsEnabled =>
      restored &&
      !aiEdit.locked &&
      !switchingListPhoto &&
      sameOwner &&
      !leaving &&
      !retouchDetailHandoffPending &&
      !exporting &&
      !managingTools &&
      !preparingFilter &&
      !analyzingCleanup;

  Widget compositionDock(double scale, bool compact) {
    final geometry = object(recipe.data['geometry'] ?? {});
    final left = geometry['left'] as int? ?? 0,
        top = geometry['top'] as int? ?? 0,
        right = geometry['right'] as int? ?? 1000000,
        bottom = geometry['bottom'] as int? ?? 1000000,
        turns = geometry['turns'] as int? ?? 0;
    var frameRatio = compositionFrame?.aspectRatio ?? 1.0;
    if ((turns - compositionFrameTurns).isOdd) frameRatio = 1 / frameRatio;
    final actual = frameRatio * (right - left) / (bottom - top);
    const choices = [
      ('原比例', 0.0),
      ('1:1', 1.0),
      ('2:3', 2 / 3),
      ('3:2', 1.5),
      ('9:16', 9 / 16),
      ('2.35:1', 2.35),
    ];
    double? selected;
    for (final c in choices) {
      if ((actual - (c.$2 == 0 ? frameRatio : c.$2)).abs() < .01) {
        selected = c.$2;
        break;
      }
    }
    final neutral =
        turns == 0 &&
        (geometry['angle'] ?? 0) == 0 &&
        (geometry['horizontalPerspective'] ?? 0) == 0 &&
        (geometry['verticalPerspective'] ?? 0) == 0 &&
        geometry['mirrored'] != true &&
        left == 0 &&
        top == 0 &&
        right == 1000000 &&
        bottom == 1000000;
    Widget action(
      String label,
      HueIconKind icon,
      VoidCallback run, {
      bool enabled = true,
    }) => Expanded(
      child: Opacity(
        opacity: toolsEnabled && enabled ? 1 : .3,
        child: TextButton(
          onPressed: toolsEnabled && enabled ? run : null,
          style: TextButton.styleFrom(
            foregroundColor: _editorWhite,
            padding: const EdgeInsets.symmetric(horizontal: 3),
            minimumSize: const Size(0, 48),
            textStyle: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              HueIcon(icon, size: 17, color: _editorWhite),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, bounds) {
              final width = bounds.maxWidth / 6 < 56
                  ? 56.0
                  : bounds.maxWidth / 6;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final c in choices)
                      SizedBox(
                        width: width,
                        height: compact ? 64 : 76 * scale,
                        child: TextButton(
                          onPressed: toolsEnabled
                              ? () => openCrop(initialRatio: c.$2)
                              : null,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.only(top: 7),
                            foregroundColor: selected == c.$2
                                ? _editorYellow
                                : const Color(0xc9ffffff),
                            textStyle: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              CropRatioIcon(
                                c.$2,
                                color: selected == c.$2
                                    ? _editorYellow
                                    : const Color(0xc9ffffff),
                              ),
                              const SizedBox(height: 5),
                              Text(c.$1, maxLines: 1),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
          Row(
            children: [
              action(
                '旋转 90°',
                HueIconKind.rotate,
                () => change(() {
                  geometry.addAll({
                    'turns': (turns + 1) % 4,
                    'left': 0,
                    'top': 0,
                    'right': 1000000,
                    'bottom': 1000000,
                  });
                  if (selected != null && selected > 0) {
                    final normalized = selected * frameRatio;
                    final w = normalized < 1 ? normalized : 1.0,
                        h = (normalized < 1 ? normalized : 1.0) / normalized;
                    geometry.addAll({
                      'left': ((1 - w) * 500000).round(),
                      'top': ((1 - h) * 500000).round(),
                      'right': ((1 + w) * 500000).round(),
                      'bottom': ((1 + h) * 500000).round(),
                    });
                  }
                  recipe.data['geometry'] = geometry;
                }),
              ),
              action(
                '水平翻转',
                HueIconKind.flipHorizontal,
                () => change(() {
                  geometry.addAll({
                    'mirrored': geometry['mirrored'] != true,
                    'left': 1000000 - right,
                    'right': 1000000 - left,
                  });
                  recipe.data['geometry'] = geometry;
                }),
              ),
              action(
                '重置',
                HueIconKind.refresh,
                () => change(() => recipe.data.remove('geometry')),
                enabled: !neutral,
              ),
            ],
          ),
          SizedBox(
            height: 40 * scale,
            width: double.infinity,
            child: Tooltip(
              message: '切换比例预览居中裁切，点击打开精细裁切、拉直与透视',
              child: InkWell(
                onTap: toolsEnabled ? openCrop : null,
                child: const Center(
                  child: Text(
                    '选择比例，拖动选框或双指缩放',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: Color(0xbdffffff)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> loadAtmosphere(String image) async {
    if (!mounted || !sameOwner || leaving) return;
    final generation = ++atmosphereGeneration;
    final source = widget.photo.path;
    bool current() =>
        mounted &&
        sameOwner &&
        !leaving &&
        generation == atmosphereGeneration &&
        source == widget.photo.path;
    atmosphereLoading = true;
    String? original;
    try {
      final neutral = await widget.state.core.call('media.originalPreview', {
        'path': widget.photo.path,
        'owner': owner,
      });
      original = neutral['path'] as String;
      if (!current()) return;
      final result = await widget.state.core.call('media.atmosphere', {
        'path': original,
        'owner': owner,
      });
      if (!current()) {
        unawaited(discardPreview(result['path']));
      } else {
        refreshWorkspace(() => atmosphere = result['path'] as String);
      }
    } catch (_) {
      // The bounded atmosphere is decorative; the photograph remains usable.
    } finally {
      if (original != null && original != preview) {
        unawaited(discardPreview(original));
      }
      if (generation == atmosphereGeneration) atmosphereLoading = false;
    }
  }

  Widget backdrop() => Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: Color(0xff242b27)),
      if (mounted && sameOwner && atmosphere != null)
        Image.file(
          File(atmosphere!),
          fit: BoxFit.cover,
          filterQuality: FilterQuality.low,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const SizedBox(),
        ),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x8917221e), Color(0x2b15211d), Color(0x9e131b1b)],
            stops: [0, .48, 1],
          ),
        ),
      ),
    ],
  );

  Widget editorButton(
    HueIconKind kind,
    String label,
    VoidCallback? action, {
    bool disk = true,
  }) => Semantics(
    button: true,
    label: label,
    enabled: action != null,
    child: Tooltip(
      message: label,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: Material(
            color: disk ? _editorActionSurface : Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: action,
              child: SizedBox(
                width: disk ? 36 : 48,
                height: disk ? 36 : 48,
                child: Center(
                  child: HueIcon(
                    kind,
                    size: 19,
                    color: action == null
                        ? _editorWhite.withValues(alpha: .3)
                        : _editorWhite,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> history(bool forward) async {
    if (toolsEnabled && !forward && undo.isEmpty && widget.aiReplacement) {
      await leaveEditor(undoAi: true);
      return;
    }
    if (!toolsEnabled || (forward ? redo : undo).isEmpty) return;
    widget.workbench?.onEditing();
    pauseEditorDetails();
    debounce?.cancel();
    revision++;
    refreshWorkspace(() => managingTools = true);
    Photo? restoredImage;
    try {
      await settleLocalAdjustments();
      if (!mounted || !sameOwner) return;
      final source = forward ? redo : undo;
      final previous = forward ? null : aiEdit.resetResults[source.last];
      if (previous != null) {
        final base = comparisonSource();
        for (final entry in [
          (base.original, base.sourceSha),
          (previous.photo, previous.sha),
        ]) {
          final checked = await widget.state.core.call('source.inspect', {
            'path': entry.$1.path,
            'owner': owner,
            'expectedSourceSha': entry.$2,
          });
          if (checked['sourceSha'] != entry.$2 ||
              !mounted ||
              !sameOwner ||
              leaving) {
            throw const AppFailure('照片已变化，无法撤销还原。');
          }
        }
        await widget.state.restoreAiReplacement(
          previous.photo,
          base,
          isCurrent: () => mounted && sameOwner && !leaving,
        );
        if (!mounted || !sameOwner) return;
        restoredImage = previous.photo;
      }
      (forward ? undo : redo).add(recipe.clone());
      final next = source.removeLast();
      refreshWorkspace(() {
        recipe = next;
        compare = false;
      });
      await reloadLocalState();
      panelRevision.value++;
    } catch (failure) {
      if (mounted) report(context, failure);
    } finally {
      if (mounted) {
        refreshWorkspace(() => managingTools = false);
        unawaited(render());
        if (restoredImage != null && sameOwner && !leaving) {
          aiEdit._showReplacement(
            restoredImage,
            AiRetouchPhoto(
              core: widget.state.core,
              photo: widget.photo,
              owner: owner,
              sourceSha: sourceSha,
              recipe: recipe.clone().data,
              references: aiEdit.references,
            ),
          );
        }
      }
    }
  }

  Future<void> openLinkedRaw() async {
    if (!toolsEnabled) return;
    pauseEditorDetails();
    debounce?.cancel();
    revision++;
    refreshWorkspace(() => managingTools = true);
    bool forwarded = false;
    try {
      await settleLocalAdjustments();
      if (activeJob != null) await widget.state.core.cancel(activeJob!);
      if (!mounted || !sameOwner) return;
      await saveDraft();
      if (!mounted || !sameOwner) return;
      final source = widget.photo.info['rawSource'];
      if (source is! String || source.isEmpty) {
        throw const AppFailure('原始 RAW 来源不可用，请返回相册重新选择。');
      }
      final expected = widget.photo.info['rawSourceSha'];
      final inspected = await widget.state.core.call('source.inspect', {
        'owner': owner,
        'path': source,
        if (expected is String && expected.isNotEmpty)
          'expectedSourceSha': expected,
      });
      if (!mounted || !sameOwner) return;
      if (!const {
            'NEF',
            'NRW',
            'DNG',
            'ARW',
            'CR2',
            'CR3',
            'RAF',
            'RW2',
            'ORF',
            'PEF',
            'SRW',
          }.contains(inspected['format']) ||
          (expected is String &&
              expected.isNotEmpty &&
              inspected['sourceSha'] != expected)) {
        throw const AppFailure('原始 RAW 已改变或不可用，请返回相册重新核对。');
      }
      final matches = widget.state.photos.where(
        (photo) => photo.path == source,
      );
      final raw = matches.isNotEmpty
          ? matches.first
          : Photo(source, p.basename(source), {'raw': true});
      bool current() =>
          mounted && sameOwner && widget.photo.info['rawSource'] == source;
      forwarded =
          await openEmbeddedWorkspace<bool>(
            (finish, backReady) => RawDevelopPage(
              state: widget.state,
              photo: raw,
              isCurrent: current,
              viewportState: editingViewport,
              embedded: true,
              onFinished: finish,
              onBackReady: backReady,
              embeddedLayoutBuilder: embeddedWorkspaceLayout,
              initialFrame: embeddedInitialFrame,
            ),
          ) ==
          true;
    } catch (failure) {
      if (mounted) report(context, failure);
    } finally {
      if (mounted) {
        refreshWorkspace(() => managingTools = false);
        if (!forwarded) unawaited(render());
      }
    }
  }

  Widget _editorBackButton() {
    final inTool =
        aiEdit.portrait ||
        creativeController != null ||
        (embeddedTool != null && embeddedMenuMode != 8) ||
        (widget.aiReplacement &&
            (embeddedTool != null ||
                aiEdit.visible ||
                inlineColorPage != null));
    final toOriginal = aiEdit.previewingImage;
    return EditorHeaderButton(
      icon: toOriginal || inTool ? HueIconKind.back : HueIconKind.close,
      label: toOriginal
          ? '返回生成前的照片'
          : inTool
          ? '返回上一级工具'
          : '返回相册',
      onPressed: embeddedMenuMode == 8
          ? portraitMenuActionReady
                ? () => unawaited(finishPortraitMenuAction(leaveEditor))
                : null
          : leaveEditor,
    );
  }

  Widget editorHeader() => SizedBox(
    height:
        56 + (MediaQuery.textScalerOf(context).scale(1) - 1).clamp(0, 1) * 16,
    child: Padding(
      padding: const EdgeInsets.only(left: 14, right: 19),
      child: Row(
        children: [
          _editorBackButton(),
          Builder(
            builder: (anchor) => EditorHeaderButton(
              icon: HueIconKind.more,
              label: '更多照片操作和重置',
              onPressed: portraitMenuActionReady
                  ? () => unawaited(
                      finishPortraitMenuAction(() async {
                        if (anchor.mounted) await editorOptions(anchor);
                      }),
                    )
                  : toolsEnabled && embeddedTool == null
                  ? () => editorOptions(anchor)
                  : null,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Builder(
              builder: (anchor) => GestureDetector(
                onTap: toolsEnabled && embeddedTool == null
                    ? () => editorOptions(anchor)
                    : null,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    EditorMiddleTitle(
                      sameOwner
                          ? widget.photo.info['editingBase'] ==
                                        'RAW_LINEAR_16' &&
                                    widget.photo.info['rawSource'] is String
                                ? (widget.photo.info['rawSource'] as String)
                                      .replaceAll('\\', '/')
                                      .split('/')
                                      .last
                                : widget.photo.name
                          : '账号已改变',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: _editorWhite,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      sameOwner
                          ? photoEditorFormatLabel(
                              filePath: widget.photo.path,
                              name: widget.photo.name,
                              rawSourcePath:
                                  widget.photo.info['rawSource'] as String?,
                              rawReference:
                                  widget.photo.info['editingBase'] ==
                                  'RAW_LINEAR_16',
                              cameraOriginal:
                                  widget.photo.info['rawColorStatus'] ==
                                  'CAMERA_ORIGINAL',
                            )
                          : '请返回相册',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        color: Color(0xbeffffff),
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 80,
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _editorYellow,
                  foregroundColor: const Color(0xff191e17),
                  disabledBackgroundColor: _editorYellow.withValues(alpha: .4),
                  minimumSize: Size.zero,
                  padding: EdgeInsets.zero,
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                onPressed: portraitMenuActionReady
                    ? () => unawaited(finishPortraitMenuAction(export))
                    : toolsEnabled && embeddedTool == null && preview != null
                    ? export
                    : null,
                child: const Text('导出'),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  bool get canSwitchListPhoto =>
      widget.onListPhotoChanged != null &&
      toolsEnabled &&
      !compare &&
      !colorToolActive &&
      embeddedTool == null &&
      !exportWindowOpen &&
      quickJob == null &&
      editingViewport.zoom <= 1.001;

  Future<void> switchListPhoto(int direction) async {
    if (!canSwitchListPhoto) return;
    final location = widget.photoList!;
    bool current() =>
        mounted &&
        sameOwner &&
        !leaving &&
        (ModalRoute.of(context)?.isCurrent ?? false);
    refreshWorkspace(() => switchingListPhoto = true);
    try {
      final id = await location.list.adjacent(location.id, direction);
      if (id == null || !current()) return;
      final photo = await location.list.resolve(id);
      if (!current()) return;
      await saveDraft();
      if (!mounted || !current()) return;
      closingDraftQueued = true;
      if (widget.aiReplacement) {
        // Close only the generated layer; the list host owns the new location.
        Navigator.of(context).pop();
      }
      widget.onListPhotoChanged!(photo, PhotoListLocation(location.list, id));
    } catch (failure) {
      if (mounted && current()) report(context, failure);
    } finally {
      if (mounted) refreshWorkspace(() => switchingListPhoto = false);
    }
  }

  Widget photoViewport({
    Widget? initialPlaceholder,
    String? heldComparison,
    Json? heldComparisonRecipe,
    BuildContext? viewContext,
    bool showCompareButton = true,
    bool compareButtonAtBottom = false,
    bool compareReadOnly = false,
  }) {
    final aiPath = aiEdit.effectPath;
    final details = editorDetailBindings(
      viewContext: viewContext ?? context,
      heldComparison: aiPath ?? heldComparison,
      heldComparisonRecipe: heldComparisonRecipe,
    );
    final frameRecipe = object(displayedOverlay?['recipe'] ?? recipe.data);
    final border = object(frameRecipe['border'] ?? {});
    return LayoutBuilder(
      key: embeddedTool == null ? const Key('editor-photo-viewport') : null,
      builder: (context, bounds) {
        if (embeddedTool == null &&
            (ModalRoute.of(context)?.isCurrent ?? true)) {
          editorPhotoViewportSize = Size(bounds.maxWidth, bounds.maxHeight);
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            if (preview != null)
              PhotoSwipeSurface(
                canSwipe: () => canSwitchListPhoto && heldComparison == null,
                onPrevious: () => unawaited(switchListPhoto(-1)),
                onNext: () => unawaited(switchListPhoto(1)),
                child: SplitCompare(
                  effect: aiPath ?? heldComparison ?? preview!,
                  effectPreviewWidth: aiEdit._prepared?.previewWidth(
                    bounds.biggest,
                    MediaQuery.devicePixelRatioOf(context),
                  ),
                  initialPlaceholder: initialPlaceholder,
                  original: aiPath != null ? aiEdit.comparisonPath : comparison,
                  enabled: aiPath != null
                      ? aiEdit.split
                      : heldComparison == null && compare,
                  effectLabel: aiPath != null ? 'AI 效果' : '效果',
                  effectSize: aiEdit.outputSize ?? displayedPhotoSize,
                  framingIdentity: widget.workbench == null
                      ? null
                      : (
                          widget.photo.path,
                          jsonEncode(frameRecipe['geometry']),
                          border['template'] ?? 0,
                          border['margin'] ?? 100,
                          border['showLens'] == true,
                        ),
                  detailController: details.effect,
                  originalDetailController: details.original,
                  viewportState: editingViewport,
                  transformationController: widget.workbench == null
                      ? null
                      : workbenchZoom,
                  fitPreview: tab == 4 && embeddedTool == null,
                  keepFitOnResize: widget.workbench != null,
                  viewportPlane: EditingViewportPlane.fromRecipe(
                    frameRecipe,
                    sourceSize: Size(
                      (displayedOverlay?['sourceWidth'] as num? ??
                              widget.photo.info['width'] as num? ??
                              1)
                          .toDouble(),
                      (displayedOverlay?['sourceHeight'] as num? ??
                              widget.photo.info['height'] as num? ??
                              1)
                          .toDouble(),
                    ),
                    contentRect: histogramContentRect,
                  ),
                  warning: aiPath != null
                      ? null
                      : creativeController?.overlay ??
                            (histogram.visible &&
                                    histogram.warningCurrent &&
                                    !histogram.updating &&
                                    displayedRevision == revision
                                ? histogram.warning
                                : null),
                  warningRect: creativeController?.overlay != null
                      ? const Rect.fromLTWH(0, 0, 1, 1)
                      : histogramContentRect,
                  warningCorner:
                      (object(recipe.data['border'] ?? {})['template']
                                  as int? ??
                              0) <
                          3
                      ? .025 *
                            (object(recipe.data['border'] ?? {})['corner']
                                    as num? ??
                                100) /
                            100
                      : 0,
                  selection: aiPath != null ? null : regionLayer,
                  selectionSize:
                      displayedOverlay == null ||
                          displayedOverlay!['outputWidth'] is! num ||
                          displayedOverlay!['outputHeight'] is! num
                      ? null
                      : Size(
                          (displayedOverlay!['outputWidth'] as num).toDouble(),
                          (displayedOverlay!['outputHeight'] as num).toDouble(),
                        ),
                  onRetry: render,
                ),
              )
            else if (initialPlaceholder != null)
              initialPlaceholder
            else if (sameOwner)
              const Center(
                child: CircularProgressIndicator(color: _editorYellow),
              ),
            if (canShowRegionLayer)
              Positioned(
                right: 72,
                bottom: 12,
                child: WorkspaceTool(
                  icon: 'eye',
                  selected: regionLayerVisible,
                  tooltip: regionLayerVisible ? '隐藏选区，保留调整' : '显示选区',
                  onPressed: () {
                    refreshWorkspace(
                      () => regionLayerVisible = !regionLayerVisible,
                    );
                    unawaited(refreshRegionLayer());
                  },
                ),
              ),
            if (showCompareButton)
              Positioned(
                top: compareButtonAtBottom ? null : 9,
                bottom: compareButtonAtBottom ? 12 : null,
                right: math.max(
                  12,
                  MediaQuery.systemGestureInsetsOf(context).right + 8,
                ),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Material(
                    color: const Color(0x9c101412),
                    shape: const CircleBorder(),
                    child: IconButton(
                      key: const Key('editor-compare-toggle'),
                      tooltip: (aiPath != null ? aiEdit.split : compare)
                          ? '显示效果'
                          : '对比原图',
                      onPressed: aiPath != null
                          ? aiEdit.toggleSplit
                          : toolsEnabled && widget.photo.info['raw'] != true
                          ? () => toggleEditorComparison(
                              readOnly: compareReadOnly,
                            )
                          : null,
                      icon: const HueIcon(
                        HueIconKind.splitCompare,
                        size: 21,
                        color: _editorWhite,
                      ),
                    ),
                  ),
                ),
              ),
            // Continuous previews already update the visible photograph. A progress
            // strip per frame flashes; reserve it for initial loading and explicit work.
            if ((rendering && preview == null) ||
                exporting ||
                analyzingCleanup ||
                switchingListPhoto)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: progress > 0 ? progress : null,
                  minHeight: 2,
                  color: _editorYellow,
                  backgroundColor: Colors.transparent,
                ),
              ),
            if (error != null)
              Positioned(
                bottom: 6,
                left: 20,
                right: 20,
                child: Material(
                  color: const Color(0xd9262925),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          error!,
                          style: const TextStyle(
                            color: _editorWhite,
                            fontSize: 12,
                          ),
                        ),
                        TextButton(
                          onPressed: toolsEnabled ? render : null,
                          child: const Text('重试预览'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  void toggleEditorComparison({bool readOnly = false}) {
    widget.workbench?.onEditing();
    refreshWorkspace(() => compare = !compare);
    revision++;
    debounce?.cancel();
    unawaited(render(readOnly: readOnly));
  }

  Widget historyBar({bool workbench = false}) => SizedBox(
    height: 48,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          editorButton(
            HueIconKind.undo,
            '撤销',
            toolsEnabled && canUndoEdit ? () => history(false) : null,
            disk: false,
          ),
          editorButton(
            HueIconKind.redo,
            '重做',
            toolsEnabled && redo.isNotEmpty ? () => history(true) : null,
            disk: false,
          ),
          Expanded(
            child: Center(
              child: aiEdit.effectPath != null
                  ? Text(
                      aiEdit.previewTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: _editorWhite),
                    )
                  : PresetDisplayName(
                      state: widget.state,
                      title: recipe.data['presetId'] == ''
                          ? (generatedPhoto ? 'AI 生成图' : '原图')
                          : '${recipe.data['presetName']}',
                      preset: selectedFilter,
                      presetId: recipe.data['presetId'] as String? ?? '',
                      cameraName:
                          recipe.data['presetCameraName'] as String? ?? '',
                      textAlign: TextAlign.center,
                      cameraStyle: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                      ),
                      style: const TextStyle(color: _editorWhite, fontSize: 11),
                    ),
            ),
          ),
          if (workbench)
            editorButton(
              HueIconKind.splitCompare,
              compare ? '显示效果' : '对比原图',
              toolsEnabled && widget.photo.info['raw'] != true
                  ? toggleEditorComparison
                  : null,
              disk: false,
            ),
          editorButton(
            HueIconKind.refresh,
            '恢复原图',
            toolsEnabled
                ? () {
                    widget.workbench?.onEditing();
                    unawaited(resetPhoto());
                  }
                : null,
          ),
        ],
      ),
    ),
  );

  void selectWorkspaceMode(int next) {
    if (!toolsEnabled) return;
    if (next == 8 && aiEdit.portrait) return;
    aiEdit.close();
    if (creativeController != null) closeCreative(false);
    if (next == 10) {
      unawaited(openLegacyTools(lighting: true));
      return;
    }
    if (next == 8) {
      unawaited(openRetouch());
      return;
    }
    refreshWorkspace(() => tab = next);
  }

  Widget modeStrip(
    double scale, {
    int? selectedMode,
    bool? enabled,
    ValueChanged<int>? onSelect,
  }) => SizedBox(
    height: 67 * scale,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          for (final entry in [
            (0, '滤镜', HueIconKind.filter),
            (1, '调节', HueIconKind.adjust),
            (10, '补光', HueIconKind.brightness),
            (3, '裁切', HueIconKind.crop),
            (8, '人像', HueIconKind.person),
            (4, '边框', HueIconKind.frame),
          ])
            Expanded(
              child: ShapedToolEntry(
                label: entry.$2,
                selected: (selectedMode ?? embeddedMenuMode ?? tab) == entry.$1,
                onTap: (enabled ?? toolsEnabled)
                    ? () => (onSelect ?? selectWorkspaceMode)(entry.$1)
                    : null,
                background:
                    (selectedMode ?? embeddedMenuMode ?? tab) == entry.$1
                    ? const Color(0xe6111713)
                    : const Color(0x9c101412),
                foreground:
                    (selectedMode ?? embeddedMenuMode ?? tab) == entry.$1
                    ? _editorYellow
                    : _editorWhite,
                labelHeight: 20 * scale,
                icon: HueIcon(
                  entry.$3,
                  size: 21,
                  color: (selectedMode ?? embeddedMenuMode ?? tab) == entry.$1
                      ? _editorYellow
                      : _editorWhite,
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget adjustmentDock(double scale, bool compact) =>
      menuAdjustmentDock(scale, compact);

  HueIconKind parameterIcon(String name) => editorParameterIcon(name);

  Future<void> advancedTool(int page) async {
    if (page == 0) {
      await openFilterPicker();
    } else if ({2, 5, 6, 7}.contains(page)) {
      await advancedColorTool(page);
    }
  }

  Widget borderDock() => BorderPanel(
    state: widget.state,
    photo: widget.photo,
    owner: owner,
    recipe: recipe.data,
    enabled: toolsEnabled,
    settingsInDock: true,
    canUndo: canUndoEdit,
    canRedo: redo.isNotEmpty,
    onUndo: () => history(false),
    onRedo: () => history(true),
    onDragStart: checkpoint,
    onChanged: (border, snapshot) =>
        change(() => recipe.data['border'] = border, snapshot: snapshot),
  );

  ThemeData get workspaceTheme =>
      hueviaTheme(Brightness.dark, home: false).copyWith(
        brightness: Brightness.dark,
        canvasColor: const Color(0xff292724),
        cardColor: const Color(0xff292724),
        iconTheme: const IconThemeData(color: _editorWhite),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: _editorYellow,
            foregroundColor: const Color(0xff191e17),
            minimumSize: const Size(48, 48),
            shape: const StadiumBorder(),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: _editorWhite,
            backgroundColor: _editorActionSurface,
            side: BorderSide.none,
            minimumSize: const Size(48, 48),
            shape: const StadiumBorder(),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: _editorWhite,
            minimumSize: const Size(48, 48),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xff33302c),
          labelStyle: const TextStyle(color: _editorMuted),
          hintStyle: const TextStyle(color: _editorMuted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xff4c4640)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xff4c4640)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: _editorYellow),
          ),
        ),
        colorScheme: const ColorScheme.dark(
          primary: _editorYellow,
          onPrimary: Color(0xff191e17),
          surface: Color(0xff292724),
          onSurface: _editorWhite,
          secondary: _editorYellow,
        ),
        textTheme: Theme.of(context).textTheme
            .apply(bodyColor: _editorWhite, displayColor: _editorWhite),
        sliderTheme: SliderTheme.of(context).copyWith(
          activeTrackColor: _editorYellow,
          inactiveTrackColor: const Color(0x66ffffff),
          thumbColor: Colors.white,
          trackHeight: 2,
          thumbShape: const RoundSliderThumbShape(
            enabledThumbRadius: 7,
            elevation: 0,
            pressedElevation: 0,
          ),
        ),
        scaffoldBackgroundColor: Colors.transparent,
      );

  Widget legacyWorkspace(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    final compact =
        MediaQuery.sizeOf(context).width < 600 &&
        MediaQuery.sizeOf(context).height < 720;
    final theme = workspaceTheme;
    return Theme(
      data: theme,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: Brightness.light,
          systemNavigationBarContrastEnforced: false,
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              backdrop(),
              SafeArea(
                top: widget.workbench == null,
                bottom: widget.workbench == null,
                left: widget.workbench == null,
                right: widget.workbench == null,
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final horizontal = bounds.maxWidth > bounds.maxHeight;
                    editorHorizontalLayout = horizontal;
                    final workbench = widget.workbench;
                    if (embeddedTool != null) {
                      if (workbench != null) return embeddedTool!;
                      return Column(
                        children: [
                          editorHeader(),
                          Expanded(child: embeddedTool!),
                        ],
                      );
                    }
                    if (workbench != null) {
                      if (creativeController != null) {
                        return workbenchScene(
                          workbenchPhotoViewport(workbench),
                          creativeDock(),
                          childTool: true,
                        );
                      }
                      return workbenchScene(
                        workbenchPhotoViewport(workbench),
                        workbench.controller._tab == null
                            ? null
                            : workbenchControls(workbench),
                      );
                    }
                    Widget dock() {
                      if (aiEdit.portrait) {
                        return SizedBox(
                          height: menuDockHeight,
                          child: aiEdit.portraitDock(),
                        );
                      }
                      if (tab == 0) {
                        return SizedBox(
                          height: menuDockHeight,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              color: _editorFilterSurface,
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(20),
                              ),
                            ),
                            child: SingleChildScrollView(child: filterDock()),
                          ),
                        );
                      }
                      return SizedBox(
                        height: tab == 9
                            ? (compact ? 160.0 : 184 * scale)
                                  .clamp(120 + 22 * scale, double.infinity)
                                  .toDouble()
                            : menuDockHeight,
                        child: tab == 9
                            ? quickDock()
                            : tab == 1
                            ? adjustmentDock(scale, compact)
                            : tab == 4
                            ? borderDock()
                            : tab == 3
                            ? compositionDock(scale, compact)
                            : SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                child: controls(),
                              ),
                      );
                    }

                    Widget controlsBelowPhoto() => Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (histogram.visible) histogramPanel(),
                        historyBar(),
                        modeStrip(
                          scale,
                          selectedMode: aiEdit.portrait ? 8 : null,
                        ),
                        dock(),
                      ],
                    );

                    Widget controlsViewport() {
                      if (!aiEdit.visible) {
                        return SingleChildScrollView(
                          child: controlsBelowPhoto(),
                        );
                      }
                      // Keep the same footprint as the previous dock. In a
                      // short viewport fit the controls, never the photo.
                      return LayoutBuilder(
                        builder: (context, box) => FittedBox(
                          alignment: Alignment.topCenter,
                          fit: BoxFit.scaleDown,
                          child: SizedBox(
                            width: box.maxWidth,
                            child: controlsBelowPhoto(),
                          ),
                        ),
                      );
                    }

                    return Column(
                      children: [
                        editorHeader(),
                        Expanded(
                          child: horizontal
                              ? Row(
                                  children: [
                                    Expanded(child: photoViewport()),
                                    SizedBox(
                                      width: bounds.maxWidth * .46,
                                      child: controlsViewport(),
                                    ),
                                  ],
                                )
                              : LayoutBuilder(
                                  builder: (context, portrait) {
                                    final photoSpace = math.min(
                                      96.0,
                                      portrait.maxHeight / 3,
                                    );
                                    return Column(
                                      children: [
                                        Expanded(child: photoViewport()),
                                        ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxHeight:
                                                portrait.maxHeight - photoSpace,
                                          ),
                                          child: controlsViewport(),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                        ),
                        if (exporting)
                          TextButton(
                            onPressed: () {
                              if (activeJob != null) {
                                widget.state.core.cancel(activeJob!);
                              }
                            },
                            child: Text('取消导出 ${(progress * 100).round()}%'),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
