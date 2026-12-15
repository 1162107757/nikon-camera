import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';

class _ThumbnailFrame {
  const _ThumbnailFrame(this.bytes, [this.edge = 512]);
  final Uint8List? bytes;
  final int? edge;
}

/// Bounded, read-only work for visible thumbnails. No originals are imported,
/// drafts saved or export versions created while browsing.
class _ThumbnailCache {
  static final caches = Expando<_ThumbnailCache>();
  static int serial = 0;
  static _ThumbnailCache forCore(HueviaCore core) =>
      caches[core] ??= _ThumbnailCache();
  final frames = <String, _ThumbnailFrame>{};
  Future<void> tail = Future.value();
  String? owner;
  int bytes = 0;

  void evict(String key) {
    final frame = frames.remove(key);
    final data = frame?.bytes;
    bytes -= data?.length ?? 0;
    if (data != null) {
      unawaited(
        ResizeImage.resizeIfNeeded(
          frame!.edge,
          null,
          MemoryImage(data),
        ).evict(),
      );
    }
  }

  _ThumbnailFrame? cached(String key, String nextOwner) {
    if (owner != nextOwner) {
      for (final key in frames.keys.toList()) {
        evict(key);
      }
      owner = nextOwner;
    }
    final frame = frames.remove(key);
    if (frame != null) frames[key] = frame;
    return frame;
  }

  Future<_ThumbnailFrame?> load({
    required AppState state,
    required String owner,
    required Photo photo,
    required Photo? aiResult,
    required Json? recipe,
    required String key,
    required String job,
    required int edge,
    required bool fullFrame,
    required bool Function() current,
  }) {
    final result = tail.then((_) async {
      if (!current()) return null;
      // Let a route transition retire offscreen work before doing native IO.
      await Future<void>.delayed(const Duration(milliseconds: 16));
      if (!current()) return null;
      final hit = cached(key, owner);
      if (hit != null) return hit;
      Future<Json> draft(Photo input) => state.core.call('draft.load', {
        'owner': owner,
        'path': input.path,
      }, job);
      var input = photo;
      var saved = await draft(photo);
      if (!current()) return null;
      final sourceSha = saved['sourceSha'];
      if (aiResult != null &&
          sourceSha is String &&
          state.activeAiResult(photo, owner, sourceSha: sourceSha)?.path ==
              aiResult.path) {
        // A replacement is a new editing base. Only its own draft applies.
        input = aiResult;
        saved = await draft(input);
        if (!current()) return null;
      }
      final settings =
          recipe ?? (saved['recipe'] == null ? null : object(saved['recipe']));
      Uint8List? image;
      final rawOriginal =
          fullFrame && input.info['raw'] == true && settings == null;
      if (settings != null || rawOriginal || input != photo) {
        final sha = saved['sourceSha'];
        if (sha is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) {
          throw const AppFailure('调整预览的原图身份无效。');
        }
        final Json rendered;
        try {
          rendered = await state.core.call('media.reviewPreview', {
            'owner': owner,
            'path': input.path,
            'recipe': settings ?? Recipe().data,
            'maxEdge': edge,
            'snapshot': true,
            'expectedSourceSha': sha,
          }, job);
        } on AppFailure {
          // A RAW without a full camera JPEG can still have a usable catalog
          // preview. Never substitute that for a saved edit.
          if (!rawOriginal || !current()) rethrow;
          return const _ThumbnailFrame(null);
        }
        final file = rendered['path'];
        if (file is! String ||
            !p.isAbsolute(file) ||
            !p.isWithin(p.join(state.core.root, 'previews'), file) ||
            await FileSystemEntity.isLink(file)) {
          throw const AppFailure('调整预览的临时图片路径无效。');
        }
        final temporary = File(file);
        try {
          if (!current()) return null;
          final length = await temporary.length();
          if (length < 1 || length > 4 * 1024 * 1024) {
            throw const AppFailure('调整预览的图片大小无效。');
          }
          image = await temporary.readAsBytes();
        } finally {
          try {
            await temporary.delete();
          } catch (_) {
            /* Disposable native preview. */
          }
        }
      }
      if (!current() || this.owner != owner) return null;
      // Native previews already respect the requested long edge. Specifying
      // only cacheWidth would enlarge portrait frames beyond that bound.
      final frame = _ThumbnailFrame(image, fullFrame ? null : edge);
      evict(key);
      frames[key] = frame;
      bytes += image?.length ?? 0;
      while (frames.length > 32 || bytes > 8 * 1024 * 1024) {
        evict(frames.keys.first);
      }
      return frame;
    });
    tail = result.then<void>((_) {}, onError: (_, _) {});
    return result;
  }
}

class AdjustedPhotoThumbnail extends StatefulWidget {
  const AdjustedPhotoThumbnail({
    super.key,
    required this.state,
    required this.row,
    required this.phone,
    required this.original,
    this.recipe,
    this.owner,
    this.edge = 512,
    this.fit = BoxFit.cover,
    this.useSourceDraft = false,
  });
  final AppState state;
  final Json row;
  final bool phone;
  final Widget original;
  final Json? recipe;
  final String? owner;
  final int edge;
  final BoxFit fit;
  // The workbench saves its draft on the camera original, even for RAW.
  final bool useSourceDraft;
  @override
  State<AdjustedPhotoThumbnail> createState() => _AdjustedPhotoThumbnailState();
}

class _AdjustedPhotoThumbnailState extends State<AdjustedPhotoThumbnail> {
  String? identity, expectedOwner, source, job;
  HueviaCore? jobCore;
  Json? recipeInput, frozenRecipe;
  String recipeKey = '';
  _ThumbnailFrame? frame;
  bool failed = false, active = false;
  int generation = 0;
  String get owner => widget.state.session['user']?['id'] as String? ?? '';
  _ThumbnailCache get cache => _ThumbnailCache.forCore(widget.state.core);

  @override
  void initState() {
    super.initState();
    widget.state.addListener(changed);
    widget.state.core.editRevision.addListener(changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    active =
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    update();
  }

  @override
  void didUpdateWidget(covariant AdjustedPhotoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state != oldWidget.state) {
      oldWidget.state.removeListener(changed);
      oldWidget.state.core.editRevision.removeListener(changed);
      widget.state.addListener(changed);
      widget.state.core.editRevision.addListener(changed);
      identity = null;
    }
    if (oldWidget.row['id'] != widget.row['id'] ||
        oldWidget.phone != widget.phone) {
      frame = null;
    }
    update();
  }

  void changed() {
    if (mounted) setState(update);
  }

  void retire() {
    generation++;
    if (job != null) {
      unawaited(jobCore?.cancel(job!).catchError((Object _) {}));
    }
    job = null;
    jobCore = null;
  }

  void update() {
    if (widget.state.session['logoutPending'] == true ||
        expectedOwner != null && expectedOwner != owner ||
        widget.owner != null && widget.owner != owner) {
      retire();
      identity = null;
      frame = null;
      failed = false;
      expectedOwner = owner;
      if (!active ||
          widget.state.session['logoutPending'] == true ||
          widget.owner != null && widget.owner != owner) {
        return;
      }
    }
    if (!active) {
      retire();
      identity = null;
      // A sheet above the album must not turn its edited thumbnails back into originals.
      return;
    }
    Photo? photo;
    for (final candidate in widget.state.photos) {
      if (widget.phone
          ? widget.state.phonePhotoMatches(candidate, widget.row)
          : candidate.path == widget.row['id']) {
        photo = candidate;
        break;
      }
    }
    if (photo == null && !widget.phone && widget.recipe != null) {
      photo = Photo(
        widget.row['id'] as String,
        widget.row['name'] as String? ?? '',
        widget.row,
      );
    }
    Photo? aiResult;
    if (photo != null && !widget.useSourceDraft) {
      // Explicit recipes describe a particular source, not the album's edit.
      if (widget.recipe == null) {
        aiResult = widget.state.activeAiResult(photo, owner);
      }
      if (aiResult == null && photo.info['raw'] == true) {
        photo = widget.state.workingPhotoFor(photo);
        if (photo != null && widget.recipe == null) {
          aiResult = widget.state.activeAiResult(photo, owner);
        }
      }
    }
    if (photo == null) {
      retire();
      identity = null;
      failed = false;
      frame = const _ThumbnailFrame(null);
      return;
    }
    if (!identical(recipeInput, widget.recipe)) {
      recipeInput = widget.recipe;
      final encoded = jsonEncode(widget.recipe);
      frozenRecipe = widget.recipe == null ? null : object(jsonDecode(encoded));
      recipeKey = sha256.convert(utf8.encode(encoded)).toString();
    }
    final key = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              owner,
              photo.path,
              aiResult?.path,
              widget.state.core.editRevision.value,
              widget.edge,
              widget.fit.name,
              widget.useSourceDraft,
              recipeKey,
            ]),
          ),
        )
        .toString();
    if (identity == key) return;
    retire();
    final displayPath = aiResult?.path ?? photo.path;
    if (source != displayPath || expectedOwner != owner) frame = null;
    source = displayPath;
    expectedOwner = owner;
    identity = key;
    failed = false;
    final hit = cache.cached(key, owner);
    if (hit != null) {
      frame = hit;
      return;
    }
    final token = generation;
    final currentJob =
        'album-adjusted-${DateTime.now().microsecondsSinceEpoch}-${_ThumbnailCache.serial++}';
    job = currentJob;
    jobCore = widget.state.core;
    bool current() =>
        mounted &&
        active &&
        generation == token &&
        expectedOwner == owner &&
        widget.state.session['logoutPending'] != true;
    unawaited(
      cache
          .load(
            state: widget.state,
            owner: owner,
            photo: photo,
            aiResult: aiResult,
            recipe: frozenRecipe,
            key: key,
            job: currentJob,
            edge: widget.edge,
            fullFrame: widget.fit == BoxFit.contain,
            current: current,
          )
          .then(
            (value) {
              if (current() && value != null) {
                setState(() {
                  frame = value;
                  job = null;
                });
              }
            },
            onError: (Object _) {
              if (current()) {
                setState(() {
                  failed = true;
                  job = null;
                });
              }
            },
          ),
    );
  }

  @override
  void dispose() {
    retire();
    widget.state.removeListener(changed);
    widget.state.core.editRevision.removeListener(changed);
    super.dispose();
  }

  Widget retry() => Center(
    child: IconButton(
      tooltip: '调整后的预览暂不可用，点按重试',
      icon: const Icon(Icons.refresh),
      onPressed: () => setState(() {
        if (identity != null) cache.evict(identity!);
        identity = null;
        failed = false;
        update();
      }),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (failed) return retry();
    final bytes = frame?.bytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        fit: widget.fit,
        gaplessPlayback: true,
        cacheWidth: frame!.edge,
        errorBuilder: (_, _, _) => retry(),
      );
    }
    if (frame != null || !active && !widget.useSourceDraft) {
      return widget.original;
    }
    return const Center(child: Icon(Icons.photo_outlined));
  }
}
