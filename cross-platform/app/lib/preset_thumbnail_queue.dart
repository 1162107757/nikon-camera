import 'dart:async';
import 'dart:convert';

import 'domain.dart';

class PresetThumbnailRetired extends AppFailure {
  const PresetThumbnailRetired() : super('滤镜预览已更新。');
}

class PresetThumbnailLease {
  PresetThumbnailLease(this.future, this._release);
  final Future<String> future;
  final void Function() _release;
  bool _closed = false;
  void release() {
    if (!_closed) {
      _closed = true;
      _release();
    }
  }
}

class _ThumbnailWork {
  _ThumbnailWork(this.key, this.epoch, this.preset, this.recipe) {
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final String key;
  final int epoch;
  final Preset? preset;
  final Json recipe;
  final done = Completer<String>();
  final Set<int> readers = {};
  bool retired = false;
  String? path, job;
}

/// One native thumbnail at a time, with current visible consumers ahead of
/// retired work. Old slider samples never form an unbounded render backlog.
class PresetThumbnailQueue {
  PresetThumbnailQueue({
    required this.valid,
    required this.render,
    required this.cancel,
    required this.remove,
    this.debounce = const Duration(milliseconds: 160),
    this.limit = 48,
  });
  final bool Function() valid;
  final Future<String> Function(Preset?, Json, String, bool Function()) render;
  final Future<void> Function(String) cancel;
  final Future<void> Function(String) remove;
  final Duration debounce;
  final int limit;
  final Map<String, _ThumbnailWork> _entries = {};
  final Set<_ThumbnailWork> _owned = {};
  final List<_ThumbnailWork> _pending = [];
  _ThumbnailWork? _active;
  Timer? _timer;
  String? _base;
  int _epoch = 0, _serial = 0;
  bool _alive = true;

  static Json base(Json recipe) {
    final value = object(jsonDecode(jsonEncode(recipe)));
    for (final field in [
      'presetId',
      'presetName',
      'presetCameraName',
      'strength',
    ]) {
      value.remove(field);
    }
    return value;
  }

  static Json settings(Preset? preset, Json recipe) => {
    ...base(recipe),
    'presetId': preset == null
        ? ''
        : preset.online
        ? preset.data['sha256']
        : preset.id,
    'presetName': preset?.name ?? '无滤镜',
    'strength': preset == null ? 0 : 100,
  };
  static String key(Preset? preset, Json recipe) =>
      jsonEncode(settings(preset, recipe));

  PresetThumbnailLease acquire(Preset? preset, Json recipe) {
    if (!_alive || !valid()) throw const AppFailure('滤镜预览已停止。');
    final normalized = base(recipe), baseKey = jsonEncode(normalized);
    if (_base != baseKey) {
      final first = _base == null;
      _base = baseKey;
      _epoch++;
      for (final task in _owned.toList()) {
        if (task.path == null) _retire(task);
      }
      _timer?.cancel();
      _timer = Timer(first ? Duration.zero : debounce, () {
        _timer = null;
        _drain();
      });
    }
    final frozen = settings(preset, normalized), identity = jsonEncode(frozen);
    var task = _entries.remove(identity);
    if (task == null || task.retired) {
      task = _ThumbnailWork(identity, _epoch, preset, frozen);
      _owned.add(task);
      _pending.add(task);
    }
    _entries[identity] = task;
    final reader = _serial++;
    task.readers.add(reader);
    final entry = task;
    if (_timer == null) scheduleMicrotask(_drain);
    return PresetThumbnailLease(entry.done.future, () {
      entry.readers.remove(reader);
      if (entry.readers.isEmpty && entry.path == null) _retire(entry);
      _trim();
    });
  }

  bool _current(_ThumbnailWork task) =>
      _alive &&
      valid() &&
      !task.retired &&
      task.epoch == _epoch &&
      task.readers.isNotEmpty;
  void _retire(_ThumbnailWork task) {
    task.retired = true;
    _pending.remove(task);
    if (identical(_entries[task.key], task)) _entries.remove(task.key);
    if (task.job != null) {
      unawaited(cancel(task.job!).catchError((Object _) {}));
    }
    if (!task.done.isCompleted) {
      task.done.completeError(const PresetThumbnailRetired());
    }
    if (task.path == null && !identical(_active, task)) _owned.remove(task);
  }

  Future<void> _drain() async {
    if (!_alive || _active != null || _timer != null) return;
    while (_pending.isNotEmpty && _alive && _timer == null) {
      // Offscreen consumers release their work; the first visible card goes first.
      final task = _pending.removeAt(0);
      if (!_current(task)) {
        _retire(task);
        continue;
      }
      _active = task;
      final job =
          'filter-thumb-${DateTime.now().microsecondsSinceEpoch}-${_serial++}';
      task.job = job;
      try {
        final path = await render(
          task.preset,
          task.recipe,
          job,
          () => _current(task),
        );
        if (!_current(task)) {
          await remove(path);
          continue;
        }
        task.path = path;
        if (!task.done.isCompleted) task.done.complete(path);
        _trim();
      } catch (error, stack) {
        if (identical(_entries[task.key], task)) _entries.remove(task.key);
        _owned.remove(task);
        if (!task.done.isCompleted) task.done.completeError(error, stack);
      } finally {
        task.job = null;
        _active = null;
        if (task.retired) _owned.remove(task);
      }
    }
  }

  void _trim() {
    while (_entries.values.where((entry) => entry.path != null).length >
        limit) {
      final expired = _entries.values
          .where((entry) => entry.path != null && entry.readers.isEmpty)
          .firstOrNull;
      if (expired == null) return; // Keep files pinned by visible images.
      _entries.remove(expired.key);
      _owned.remove(expired);
      unawaited(remove(expired.path!));
    }
  }

  void retry() {
    for (final task in _entries.values.toList()) {
      if (task.path != null && task.readers.isEmpty) {
        _entries.remove(task.key);
        _owned.remove(task);
        unawaited(remove(task.path!));
      }
    }
  }

  void dispose() {
    _alive = false;
    _timer?.cancel();
    for (final task in _owned.toList()) {
      _retire(task);
      if (task.path != null) unawaited(remove(task.path!));
    }
    _entries.clear();
    _pending.clear();
    _owned.clear();
  }
}
