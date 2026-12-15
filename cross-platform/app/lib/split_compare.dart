import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'editing_detail_preview.dart';
import 'editing_viewport.dart';

/// Both surfaces have identical geometry. The divider clips a shared zoomed
/// scene, so switching or dragging never changes the photo's framing.
class SplitCompare extends StatefulWidget {
  const SplitCompare({
    super.key,
    required this.effect,
    this.initialPlaceholder,
    this.original,
    this.enabled = false,
    this.onRetry,
    this.selection,
    this.selectionSize,
    this.warning,
    this.warningRect = const Rect.fromLTWH(0, 0, 1, 1),
    this.warningCorner = 0,
    this.effectSize,
    this.effectPreviewWidth,
    this.framingIdentity,
    this.detailController,
    this.originalDetailController,
    this.viewportState,
    this.viewportPlane,
    this.transformationController,
    this.fitPreview = false,
    this.keepFitOnResize = false,
    this.photoFit = BoxFit.contain,
    this.effectLabel = '效果',
  });
  final String effect;
  final Widget? initialPlaceholder;
  final String? original;
  final bool enabled;
  final VoidCallback? onRetry;
  final ui.Image? selection;
  final Size? selectionSize;
  final ui.Image? warning;
  final Rect warningRect;
  final double warningCorner;
  final Size? effectSize;
  final int? effectPreviewWidth;

  /// Paint successive preview resolutions in one contained composition.
  /// Change the identity when a new photo, crop, or border changes the frame.
  final Object? framingIdentity;
  final EditingDetailPreviewController? detailController,
      originalDetailController;
  final EditingViewportState? viewportState;
  final EditingViewportPlane? viewportPlane;
  final TransformationController? transformationController;
  final bool fitPreview;
  final bool keepFitOnResize;
  final BoxFit photoFit;
  final String effectLabel;
  @override
  State<SplitCompare> createState() => _SplitCompareState();
}

class _SplitCompareState extends State<SplitCompare> {
  final _transform = TransformationController();
  TransformationController get transform =>
      widget.transformationController ?? _transform;
  TransformationController? fitTransform;
  TransformationController get displayTransform => widget.fitPreview
      ? (fitTransform ??= TransformationController())
      : transform;
  late EditingViewportBinding viewportBinding;
  final ownViewport = EditingViewportState();
  double divider = .5;
  Size viewport = Size.zero;
  Rect imageRect = Rect.zero;
  Size? _framingSize;
  bool reportScheduled = false;
  bool hasShownEffectFrame = false;
  bool _fullEffect = false;

  @override
  void initState() {
    super.initState();
    viewportBinding = EditingViewportBinding(
      shared: widget.viewportState ?? ownViewport,
      transform: transform,
      keepFitOnResize: widget.keepFitOnResize,
    );
    transform.addListener(reportViewport);
  }

  void reportViewport() {
    if (!mounted ||
        viewport.isEmpty ||
        imageRect.isEmpty ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final visible = Rect.fromPoints(
      displayTransform.toScene(Offset.zero),
      displayTransform.toScene(Offset(viewport.width, viewport.height)),
    ).intersect(imageRect);
    final scale = displayTransform.value.getMaxScaleOnAxis();
    final region = visible.isEmpty
        ? Rect.zero
        : Rect.fromLTRB(
            (visible.left - imageRect.left) / imageRect.width,
            (visible.top - imageRect.top) / imageRect.height,
            (visible.right - imageRect.left) / imageRect.width,
            (visible.bottom - imageRect.top) / imageRect.height,
          );
    final density = MediaQuery.devicePixelRatioOf(context);
    final pixels = visible.isEmpty
        ? Size.zero
        : Size(
            visible.width * scale * density,
            visible.height * scale * density,
          );
    widget.detailController?.setViewport(
      visibleRegion: region,
      zoom: scale,
      viewportPixelSize: pixels,
    );
    if (widget.enabled && widget.original != null) {
      widget.originalDetailController?.setViewport(
        visibleRegion: region,
        zoom: scale,
        viewportPixelSize: pixels,
      );
    }
  }

  void reportAfterLayout() {
    if (reportScheduled) return;
    reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      reportScheduled = false;
      if (mounted) reportViewport();
    });
  }

  @override
  void didUpdateWidget(covariant SplitCompare oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.effect != widget.effect) _fullEffect = false;
    if (oldWidget.framingIdentity != widget.framingIdentity) {
      _framingSize = null;
    }
    if (oldWidget.viewportState != widget.viewportState ||
        oldWidget.keepFitOnResize != widget.keepFitOnResize ||
        oldWidget.transformationController != widget.transformationController) {
      final previous = oldWidget.transformationController ?? _transform;
      if (previous != transform) {
        previous.removeListener(reportViewport);
        transform.addListener(reportViewport);
      }
      viewportBinding.dispose();
      viewportBinding = EditingViewportBinding(
        shared: widget.viewportState ?? ownViewport,
        transform: transform,
        keepFitOnResize: widget.keepFitOnResize,
      );
    }
  }

  @override
  void dispose() {
    viewportBinding.dispose();
    transform.removeListener(reportViewport);
    _transform.dispose();
    fitTransform?.dispose();
    super.dispose();
  }

  Widget image(
    String path, {
    bool effectSurface = false,
    EditingDetailPreviewController? details,
  }) => Stack(
    fit: StackFit.expand,
    children: [
      frameLayer(
        Image.file(
          File(path),
          cacheWidth:
              effectSurface &&
                  !_fullEffect &&
                  displayTransform.value.getMaxScaleOnAxis() <= 1.001
              ? widget.effectPreviewWidth
              : null,
          width: double.infinity,
          height: double.infinity,
          fit: layerFit,
          gaplessPlayback: true,
          frameBuilder: effectSurface && widget.initialPlaceholder != null
              ? (_, child, frame, synchronous) {
                  if (synchronous || frame != null) hasShownEffectFrame = true;
                  return hasShownEffectFrame
                      ? child
                      : widget.initialPlaceholder!;
                }
              : null,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => Center(
            child: TextButton(
              onPressed: widget.onRetry,
              child: const Text('重试预览'),
            ),
          ),
        ),
      ),
      if (details != null && !imageRect.isEmpty)
        Positioned.fromRect(
          rect: imageRect,
          child: EditingDetailTileLayer(controller: details),
        ),
    ],
  );

  bool get hasFixedFrame => _framingSize != null && !imageRect.isEmpty;

  BoxFit get layerFit => hasFixedFrame ? BoxFit.fill : widget.photoFit;

  Widget frameLayer(Widget child) => hasFixedFrame
      ? Positioned.fromRect(rect: imageRect, child: child)
      : child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      viewport = Size(box.maxWidth, box.maxHeight);
      final sampledPixels = widget.effectSize ?? widget.selectionSize;
      // Interactive and settled renders can round the same composition to
      // different aspect ratios. Keep the first displayed fit for this frame.
      if (widget.framingIdentity != null &&
          sampledPixels != null &&
          !sampledPixels.isEmpty &&
          sampledPixels.isFinite) {
        _framingSize ??= sampledPixels;
      }
      final pixels = _framingSize ?? sampledPixels;
      imageRect =
          pixels == null ||
              pixels.isEmpty ||
              !pixels.isFinite ||
              viewport.isEmpty
          ? Rect.zero
          : Alignment.center.inscribe(
              applyBoxFit(widget.photoFit, pixels, viewport).destination,
              Offset.zero & viewport,
            );
      viewportBinding.layout(
        viewport: viewport,
        imageRect: imageRect,
        plane: widget.viewportPlane,
        active:
            !widget.fitPreview &&
            TickerMode.valuesOf(context).enabled &&
            (ModalRoute.of(context)?.isCurrent ?? true),
      );
      reportAfterLayout();
      void adjust(double value) =>
          setState(() => divider = value.clamp(0.0, 1.0));
      final gestures = MediaQuery.systemGestureInsetsOf(context);
      // The clipping line can reach either endpoint; its 48dp grip stays fully
      // inside the viewport, beyond the system's edge-back gesture areas.
      final gripWidth = box.maxWidth.clamp(0.0, 48.0);
      final maxLeft = (box.maxWidth - gripWidth).clamp(0.0, double.infinity);
      final safeLeft = (gestures.left + 12).clamp(0.0, maxLeft / 2);
      final safeRight = (gestures.right + 12).clamp(0.0, maxLeft / 2);
      final gripLeft = (box.maxWidth * divider - gripWidth / 2).clamp(
        safeLeft,
        maxLeft - safeRight,
      );
      Widget surface(String path) => InteractiveViewer(
        transformationController: displayTransform,
        onInteractionUpdate: widget.effectPreviewWidth == null
            ? null
            : (_) {
                if (!_fullEffect &&
                    displayTransform.value.getMaxScaleOnAxis() > 1.001) {
                  setState(() => _fullEffect = true);
                }
              },
        panEnabled: !widget.fitPreview,
        scaleEnabled: !widget.fitPreview,
        minScale: 1,
        maxScale: 32,
        child: SizedBox(
          width: box.maxWidth,
          height: box.maxHeight,
          child: Stack(
            fit: StackFit.expand,
            children: [
              image(
                path,
                effectSurface: true,
                details: widget.detailController,
              ),
              if (!widget.enabled &&
                  widget.warning != null &&
                  widget.selectionSize != null)
                frameLayer(
                  IgnorePointer(
                    child: ExcludeSemantics(
                      child: FittedBox(
                        fit: hasFixedFrame ? BoxFit.fill : BoxFit.contain,
                        child: SizedBox(
                          width: widget.selectionSize!.width,
                          height: widget.selectionSize!.height,
                          child: Stack(
                            children: [
                              Positioned.fromRect(
                                rect: Rect.fromLTWH(
                                  widget.warningRect.left *
                                      widget.selectionSize!.width,
                                  widget.warningRect.top *
                                      widget.selectionSize!.height,
                                  widget.warningRect.width *
                                      widget.selectionSize!.width,
                                  widget.warningRect.height *
                                      widget.selectionSize!.height,
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(
                                    widget.warningCorner *
                                        widget.warningRect.width *
                                        widget.selectionSize!.width,
                                  ),
                                  child: RawImage(
                                    image: widget.warning,
                                    fit: BoxFit.fill,
                                    filterQuality: FilterQuality.none,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (!widget.enabled &&
                  widget.selection != null &&
                  widget.selectionSize != null)
                frameLayer(
                  IgnorePointer(
                    child: ExcludeSemantics(
                      child: FittedBox(
                        fit: hasFixedFrame ? BoxFit.fill : BoxFit.contain,
                        child: SizedBox(
                          width: widget.selectionSize!.width,
                          height: widget.selectionSize!.height,
                          child: RawImage(
                            image: widget.selection,
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.low,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          Semantics(
            image: true,
            label: '照片效果预览',
            child: surface(widget.effect),
          ),
          if (widget.enabled && widget.original != null) ...[
            // Only the effect surface handles pan/zoom; both read the same matrix.
            IgnorePointer(
              child: ClipRect(
                clipper: _FractionClip(divider),
                child: AnimatedBuilder(
                  animation: displayTransform,
                  builder: (_, _) => Transform(
                    transform: displayTransform.value,
                    alignment: Alignment.topLeft,
                    child: image(
                      widget.original!,
                      details: widget.originalDetailController,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: box.maxWidth * divider,
              top: 0,
              bottom: 0,
              child: const IgnorePointer(
                child: SizedBox(
                  key: ValueKey('compare-line'),
                  width: 1,
                  child: ColoredBox(color: Colors.white),
                ),
              ),
            ),
            Positioned(
              left: gripLeft,
              top: 0,
              bottom: 0,
              width: gripWidth,
              child: Focus(
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                    adjust(divider - .05);
                  } else if (event.logicalKey ==
                      LogicalKeyboardKey.arrowRight) {
                    adjust(divider + .05);
                  } else {
                    return KeyEventResult.ignored;
                  }
                  return KeyEventResult.handled;
                },
                child: Semantics(
                  label: '拖动分割线，对比原图与效果',
                  slider: true,
                  value: '${(divider * 100).round()}%',
                  increasedValue:
                      '${((divider + .05).clamp(0.0, 1.0) * 100).round()}%',
                  decreasedValue:
                      '${((divider - .05).clamp(0.0, 1.0) * 100).round()}%',
                  onIncrease: () => adjust(divider + .05),
                  onDecrease: () => adjust(divider - .05),
                  child: GestureDetector(
                    key: const ValueKey('compare-divider'),
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (details) =>
                        adjust(divider + details.delta.dx / box.maxWidth),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 36,
                          height: 48,
                          decoration: BoxDecoration(
                            color: const Color(0xd9222925),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: Colors.white),
                          ),
                          child: const Icon(
                            Icons.unfold_more,
                            color: Colors.white,
                            size: 20,
                          ).applyRotation(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const Positioned(left: 12, top: 12, child: _CompareLabel('原图')),
            Positioned(
              right: 12,
              bottom: 12,
              child: _CompareLabel(widget.effectLabel),
            ),
          ],
        ],
      );
    },
  );
}

extension on Widget {
  Widget applyRotation() => RotatedBox(quarterTurns: 1, child: this);
}

class _FractionClip extends CustomClipper<Rect> {
  _FractionClip(this.fraction);
  final double fraction;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);
  @override
  bool shouldReclip(_FractionClip old) => old.fraction != fraction;
}

class _CompareLabel extends StatelessWidget {
  const _CompareLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xb3101412),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 12),
      ),
    ),
  );
}
