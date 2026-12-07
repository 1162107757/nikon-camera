import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;

import 'domain.dart';

Future<T?> hueRootPage<T>(BuildContext context, Route<T> route) =>
    Navigator.of(context, rootNavigator: true).push<T>(route);

// A popped dialog can still build during its exit animation. Its caller may
// release temporary text controllers only after the route has left the overlay.
Future<T?> hueDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? barrierColor,
  bool barrierDismissible = true,
}) async {
  final route = DialogRoute<T>(
    context: context,
    builder: builder,
    barrierColor: barrierColor ?? const Color(0x8a000000),
    barrierDismissible: barrierDismissible,
    themes: InheritedTheme.capture(
      from: context,
      to: Navigator.of(context, rootNavigator: true).context,
    ),
  );
  final result = await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  return result;
}

Future<T?> hueBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color barrierColor = const Color.fromRGBO(0, 0, 0, .35),
  ValueListenable<Color>? barrierColorListenable,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = _HueBottomSheetRoute<T>(
    barrierColorListenable: barrierColorListenable,
    builder: (sheet) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheet).bottom > 0
            ? MediaQuery.viewInsetsOf(sheet).bottom
            : MediaQuery.viewPaddingOf(sheet).bottom,
      ),
      child: Material(
        color: const Color(0xff242321),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(22)),
        ),
        child: MediaQuery.removePadding(
          context: sheet,
          removeBottom: true,
          child: Builder(builder: builder),
        ),
      ),
    ),
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    modalBarrierColor: barrierColor,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(22)),
    ),
  );
  final result = await navigator.push(route);
  await route.completed;
  return result;
}

/// Native windows let the uppermost modal own dimming for all lower windows.
/// Rebuild the existing route barrier rather than adding another dim layer.
class _HueBottomSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _HueBottomSheetRoute({
    required super.builder,
    super.capturedThemes,
    super.barrierLabel,
    required super.isScrollControlled,
    super.useSafeArea,
    super.showDragHandle,
    super.backgroundColor,
    super.modalBarrierColor,
    super.shape,
    this.barrierColorListenable,
  }) {
    barrierColorListenable?.addListener(barrierChanged);
  }
  final ValueListenable<Color>? barrierColorListenable;
  @override
  Color get barrierColor => barrierColorListenable?.value ?? super.barrierColor;
  void barrierChanged() => changedInternalState();
  @override
  void dispose() {
    barrierColorListenable?.removeListener(barrierChanged);
    super.dispose();
  }
}

Rect? shareAnchor(BuildContext context) {
  final box = context.findRenderObject();
  return box is RenderBox && box.hasSize && !box.size.isEmpty
      ? box.localToGlobal(Offset.zero) & box.size
      : null;
}

void report(BuildContext context, Object error) {
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$error'), behavior: SnackBarBehavior.floating),
    );
  }
}

class PresetImage extends StatelessWidget {
  const PresetImage({
    super.key,
    required this.preset,
    this.core,
    this.owner = '',
    this.original = false,
    this.showBadge = false,
    this.detail = false,
  });
  final Preset preset;
  final HueviaCore? core;
  final String owner;
  final bool original, showBadge, detail;
  @override
  Widget build(BuildContext context) {
    if (core != null && (!preset.online || preset.preview.isEmpty)) {
      return _LocalPresetImage(
        preset: preset,
        core: core!,
        owner: owner,
        original: original,
        showBadge: showBadge,
        detail: detail,
      );
    }
    Widget fallback() => core != null
        ? _LocalPresetImage(
            preset: preset,
            core: core!,
            owner: owner,
            original: original,
            showBadge: showBadge,
            detail: detail,
          )
        : ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Center(
              child: Text(
                preset.format,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          );
    final uri = Uri.tryParse(preset.preview);
    if (uri == null) return fallback();
    if (uri.scheme == 'https' && uri.userInfo.isEmpty) {
      if (core != null) {
        return _OnlinePresetImage(
          key: ValueKey(
            '$owner/${core!.publicImageGeneration}/${preset.preview}',
          ),
          preset: preset,
          core: core!,
          owner: owner,
          detail: detail,
          fallback: fallback,
        );
      }
      return Image.network(
        preset.preview,
        fit: BoxFit.cover,
        cacheWidth: 480,
        errorBuilder: (_, _, _) => fallback(),
        excludeFromSemantics: true,
      );
    }
    if (uri.scheme == 'file') {
      return Image.file(
        File.fromUri(uri),
        fit: BoxFit.cover,
        cacheWidth: 480,
        errorBuilder: (_, _, _) => fallback(),
        excludeFromSemantics: true,
      );
    }
    return fallback();
  }
}

// Share the native, validated image cache and in-flight read across tile rebuilds.
// Native HTTP can select cellular while the camera keeps its own Wi-Fi socket.
final _onlinePresetImages = <String, Future<String?>>{};
final _onlinePresetImageRequests = <String, Future<String?>>{};

Future<String?> _onlinePresetImage(
  HueviaCore core,
  Preset preset,
  String owner,
) {
  final generation = core.publicImageGeneration;
  final key = '${core.root}/$owner/$generation/${preset.preview}';
  final existing = _onlinePresetImages[key] ?? _onlinePresetImageRequests[key];
  if (existing != null) return existing;
  final pending = () async {
    try {
      final value = await core.call('online.preview', {
        'preset': preset.data,
        'owner': owner,
      });
      if (generation != core.publicImageGeneration) return null;
      return value['path'] as String?;
    } catch (_) {
      return null;
    }
  }();
  _onlinePresetImageRequests[key] = pending;
  pending.then((path) {
    if (identical(_onlinePresetImageRequests[key], pending)) {
      _onlinePresetImageRequests.remove(key);
    }
    if (path != null && generation == core.publicImageGeneration) {
      _onlinePresetImages[key] = pending;
      while (_onlinePresetImages.length > 96) {
        _onlinePresetImages.remove(_onlinePresetImages.keys.first);
      }
    }
  });
  return pending;
}

class _OnlinePresetImage extends StatelessWidget {
  const _OnlinePresetImage({
    super.key,
    required this.preset,
    required this.core,
    required this.owner,
    required this.detail,
    required this.fallback,
  });
  final Preset preset;
  final HueviaCore core;
  final String owner;
  final bool detail;
  final Widget Function() fallback;

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _onlinePresetImage(core, preset, owner),
    builder: (_, snapshot) {
      final path = snapshot.data;
      if (path != null) {
        return Image.file(
          File(path),
          fit: BoxFit.cover,
          cacheWidth: detail ? 960 : 480,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => fallback(),
        );
      }
      if (snapshot.connectionState == ConnectionState.done) return fallback();
      return ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: const Center(child: Icon(Icons.image_outlined)),
      );
    },
  );
}

Future<void> _presetPreviewQueue = Future.value();

class _LocalPresetImage extends StatefulWidget {
  const _LocalPresetImage({
    required this.preset,
    required this.core,
    required this.owner,
    required this.original,
    required this.showBadge,
    required this.detail,
  });
  final Preset preset;
  final HueviaCore core;
  final String owner;
  final bool original, showBadge, detail;
  @override
  State<_LocalPresetImage> createState() => _LocalPresetImageState();
}

class _LocalPresetImageState extends State<_LocalPresetImage> {
  late Future<String?> image = load();
  @override
  void initState() {
    super.initState();
    widget.core.previewRevision.addListener(templateChanged);
  }

  void templateChanged() {
    if (mounted) setState(() => image = load());
  }

  @override
  void dispose() {
    widget.core.previewRevision.removeListener(templateChanged);
    super.dispose();
  }

  Future<String?> load() {
    final id = widget.preset.id,
        category = widget.preset.category,
        owner = widget.owner;
    final core = widget.core,
        original = widget.original,
        detail = widget.detail;
    final pending = _presetPreviewQueue.then((_) async {
      if (!mounted ||
          widget.preset.id != id ||
          widget.owner != owner ||
          widget.original != original ||
          widget.detail != detail) {
        return null;
      }
      try {
        final value = await core.call('media.showcase', {
          'id': widget.preset.online ? widget.preset.data['sha256'] : id,
          if (widget.preset.online) 'preset': widget.preset.data,
          'category': category,
          'owner': owner,
          'original': original,
          'edge': detail ? 960 : 480,
        });
        return value['path'] as String;
      } catch (_) {
        return null;
      }
    });
    _presetPreviewQueue = pending.then<void>((_) {});
    return pending;
  }

  @override
  void didUpdateWidget(covariant _LocalPresetImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.core != widget.core) {
      oldWidget.core.previewRevision.removeListener(templateChanged);
      widget.core.previewRevision.addListener(templateChanged);
      image = load();
    }
    if (oldWidget.preset.id != widget.preset.id ||
        oldWidget.preset.category != widget.preset.category ||
        oldWidget.owner != widget.owner ||
        oldWidget.original != widget.original ||
        oldWidget.detail != widget.detail) {
      image = load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    key: ValueKey(
      '${widget.owner}/${widget.preset.id}/${widget.preset.category}/${widget.original}/${widget.detail}',
    ),
    future: image,
    builder: (_, value) {
      final pending = value.connectionState != ConnectionState.done;
      final photo = value.data == null
          ? ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    pending ? '正在生成效果…' : '效果暂不可用\n点按查看详情',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            )
          : Image.file(
              File(value.data!),
              fit: BoxFit.cover,
              cacheWidth: widget.detail ? 960 : 480,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) => ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainer,
              ),
            );
      if (!widget.showBadge) return photo;
      return Stack(
        fit: StackFit.expand,
        children: [
          photo,
          Positioned(
            top: 8,
            right: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xaa000000),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                pending
                    ? '生成中'
                    : value.data == null
                    ? '效果未生成'
                    : '模板模拟',
                style: const TextStyle(fontSize: 10, color: Colors.white),
              ),
            ),
          ),
        ],
      );
    },
  );
}
