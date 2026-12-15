part of 'editor.dart';

extension _EditorDetailPreview on _EditorPageState {
  bool get generatedPhoto =>
      widget.aiReplacement ||
      AiPhotoSource.linked(widget.photo) ||
      (sourceSha.length == 64 &&
          widget.photo.name == 'AI-${sourceSha.substring(0, 10)}.jpg');

  /// The generation reference may already have a filter or portrait draft.
  /// Only its file identity is relevant when the user asks for the original.
  AiPhotoSource comparisonSource() {
    if (!mounted || !sameOwner || leaving) throw const AppFailure('请重新打开照片。');
    final base = widget.aiImageBase;
    if (!generatedPhoto) return AiPhotoSource(widget.photo, owner, sourceSha);
    const unavailable = AppFailure('无法找到或验证最初的原片，已保留当前效果。');
    try {
      final source = base == null
          ? AiPhotoSource.resolve(widget.photo, widget.state, owner)
          : AiPhotoSource(base.photo, base.owner, base.sourceSha);
      if ((base != null && base.owner != owner) ||
          !source.matches(widget.photo) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(source.sourceSha) ||
          AiPhotoSource.linked(source.original) ||
          source.original.path == widget.photo.path) {
        throw unavailable;
      }
      return source;
    } on AppFailure {
      throw unavailable;
    }
  }

  Future<_OriginalFrame> renderOriginalFrame(
    Json current, {
    required String job,
    required int maxEdge,
    bool readOnly = true,
  }) async {
    final source = comparisonSource();
    final neutral = Recipe().data;
    final linked = source.original.path != widget.photo.path;
    // Only a same-file comparison can share crop coordinates. A generated
    // working image may have an entirely different composition and size.
    if (!linked) {
      for (final key in ['geometry', 'border']) {
        if (current[key] != null) neutral[key] = current[key];
      }
    }
    try {
      final result = await widget.state.core.call(
        linked || readOnly ? 'media.reviewPreview' : 'media.preview',
        {
          'path': source.original.path,
          'recipe': neutral,
          'owner': owner,
          'maxEdge': maxEdge,
          if (source.sourceSha.isNotEmpty) ...{
            'snapshot': true,
            'expectedSourceSha': source.sourceSha,
          },
        },
        job,
      );
      final path = result['path'] as String;
      if (!p.isWithin(p.join(widget.state.core.root, 'previews'), path)) {
        throw const AppFailure('无法读取原片预览。');
      }
      if (linked &&
          result['sourceSha'] != null &&
          result['sourceSha'] != source.sourceSha) {
        unawaited(discardPreview(path, waitForDecode: false));
        throw const AppFailure('原片已改变。');
      }
      final width = result['width'], height = result['height'];
      return (
        path: path,
        source: source,
        recipe: neutral,
        size: width is num && height is num && width > 0 && height > 0
            ? Size(width.toDouble(), height.toDouble())
            : null,
      );
    } catch (_) {
      if (!linked) rethrow;
      throw const AppFailure('无法读取最初的原片，请检查文件是否已移动或更改。已保留当前效果。');
    }
  }

  bool get editorFrameMatchesRecipe {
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
    final accepted = object(displayedOverlay!['recipe']);
    final expected = recipe.clone().data;
    accepted.putIfAbsent('localData', () => '');
    expected.putIfAbsent('localData', () => '');
    return jsonEncode(accepted) == jsonEncode(expected);
  }

  void pauseEditorDetails({bool retire = false}) {
    detailRefreshPending = true;
    for (final controller in [effectDetails, comparisonDetails, heldDetails]) {
      if (retire) controller?.invalidate();
      controller?.setEnabled(false);
    }
  }

  Size? get displayedPhotoSize {
    final width = displayedOverlay?['outputWidth'];
    final height = displayedOverlay?['outputHeight'];
    if (width is! num || height is! num || width <= 0 || height <= 0) {
      return null;
    }
    return Size(width.toDouble(), height.toDouble());
  }

  EditingDetailPreviewController makeEditorDetails({String? originalPath}) {
    final working = widget.photo.path;
    final source = originalPath ?? working;
    return EditingDetailPreviewController(
      core: widget.state.core,
      owner: owner,
      sourcePath: source,
      maxTileEdge: 2048,
      isCurrent: () =>
          mounted && sameOwner && !leaving && widget.photo.path == working,
    );
  }

  void restoreEditorDetailHandoff(
    EditingDetailPreviewController? controller,
    EditingDetailHandoff? handoff, {
    required bool knownViewport,
  }) {
    if (handoff == null) return;
    if (controller == null || !editorFrameMatchesRecipe) {
      handoff.dispose();
      return;
    }
    final size = displayedPhotoSize!, bounds = editorPhotoViewportSize;
    if (!knownViewport || bounds.isEmpty) {
      // A rotated/resized window has no measured base-editor viewport yet.
      // Stage the clone until SplitCompare reports its real layout.
      controller.setViewport(
        visibleRegion: Rect.zero,
        zoom: 1,
        viewportPixelSize: Size.zero,
      );
      controller.adoptHandoff(handoff);
      return;
    }
    final imageRect = Alignment.center.inscribe(
      applyBoxFit(BoxFit.contain, size, bounds).destination,
      Offset.zero & bounds,
    );
    final plane = EditingViewportPlane.fromRecipe(
      object(displayedOverlay!['recipe']),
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
    );
    final matrix = editingViewport.matrixFor(
      viewport: bounds,
      imageRect: imageRect,
      plane: plane,
    );
    final inverse = Matrix4.inverted(matrix);
    final visible = Rect.fromPoints(
      MatrixUtils.transformPoint(inverse, Offset.zero),
      MatrixUtils.transformPoint(inverse, Offset(bounds.width, bounds.height)),
    ).intersect(imageRect);
    final scale = matrix.getMaxScaleOnAxis();
    controller.setViewport(
      visibleRegion: visible.isEmpty
          ? Rect.zero
          : Rect.fromLTRB(
              (visible.left - imageRect.left) / imageRect.width,
              (visible.top - imageRect.top) / imageRect.height,
              (visible.right - imageRect.left) / imageRect.width,
              (visible.bottom - imageRect.top) / imageRect.height,
            ),
      zoom: scale,
      viewportPixelSize:
          visible.size * scale * MediaQuery.devicePixelRatioOf(context),
    );
    controller.adoptHandoff(handoff);
  }

  ({
    EditingDetailPreviewController? effect,
    EditingDetailPreviewController? original,
  })
  editorDetailBindings({
    required BuildContext viewContext,
    String? heldComparison,
    Json? heldComparisonRecipe,
  }) {
    final size = displayedPhotoSize;
    if (!sameOwner || leaving || preview == null || size == null) {
      return (effect: null, original: null);
    }
    final held = heldComparison != null;
    if (held && heldComparisonRecipe == null) {
      return (effect: null, original: null);
    }
    // The maintained editor route and a full-screen colour workspace share
    // the recipe, but only the visible route may choose the detail viewport.
    if (!TickerMode.valuesOf(viewContext).enabled ||
        ModalRoute.of(viewContext)?.isCurrent == false) {
      return (
        effect: held ? heldDetails : effectDetails,
        original: compare && !held ? comparisonDetails : null,
      );
    }
    final frozen = held
        ? heldComparisonRecipe!
        : object(displayedOverlay?['recipe']);
    final effect = held
        ? (heldDetails ??= makeEditorDetails())
        : (effectDetails ??= makeEditorDetails());
    effect.configure(
      recipe: frozen,
      revision: displayedRevision,
      frameIdentity: heldComparison ?? preview!,
      outputSize: size,
      expectedSourceSha: sourceSha,
    );
    final enabled =
        !detailRefreshPending &&
        !exporting &&
        !analyzingCleanup &&
        (!managingTools ||
            (retouchDetailHandoffPending && editorFrameMatchesRecipe));
    effect.setEnabled(enabled);
    EditingDetailPreviewController? original;
    final reference = originalFrame;
    if (!held && compare && reference != null) {
      final path = reference.source.original.path;
      if (comparisonDetails?.sourcePath != path) {
        comparisonDetails?.dispose();
        comparisonDetails = makeEditorDetails(originalPath: path);
      }
      original = comparisonDetails!;
      original.configure(
        recipe: reference.recipe,
        revision: displayedRevision,
        frameIdentity: reference.path,
        outputSize: reference.size ?? size,
        expectedSourceSha: reference.source.sourceSha,
      );
      original.setEnabled(enabled);
    }
    return (effect: effect, original: original);
  }
}
