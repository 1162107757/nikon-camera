import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'domain.dart';

class OpenFilesNavigationObserver extends NavigatorObserver {
  OpenFilesNavigationObserver(this.changed);
  final VoidCallback changed;
  void schedule() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => changed());
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      schedule();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      schedule();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      schedule();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      schedule();
}

/// Files may arrive before initialization, or while an editor owns the screen.
/// Native storage keeps the bytes; this only drains and presents when eligible.
class AppOpenFiles with WidgetsBindingObserver {
  AppOpenFiles({
    required this.state,
    required this.canOpen,
    required this.openPhoto,
    required this.openPreset,
    required this.message,
  });
  static const channel = MethodChannel('cc.huevia/open-files');
  final AppState state;
  final bool Function() canOpen;
  final void Function(Photo photo) openPhoto;
  final void Function(Preset preset, String request) openPreset;
  final void Function(String text) message;
  final _seen = <String>{};
  bool pending = true, processing = false, disposed = false, foreground = true;
  int _arrivalRevision = 0;
  VoidCallback? _presentation;
  (String, bool)? _presentationOwner;
  (String, bool) get identity => (
    state.session['user']?['id'] as String? ?? '',
    state.session['logoutPending'] == true,
  );
  bool get eligible =>
      !disposed &&
      foreground &&
      state.ready &&
      state.core.root.isNotEmpty &&
      canOpen();

  void attach() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'available') {
        _arrivalRevision++;
        pending = true;
        if (state.ready && foreground && !canOpen()) {
          message('文件已接收，返回相册或预设页后打开。');
        }
        changed();
      }
    });
    WidgetsBinding.instance.addObserver(this);
    state.addListener(changed);
    changed();
  }

  void changed() {
    if (eligible && !processing) unawaited(drain());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      pending = true;
      changed();
    }
  }

  Future<void> drain() async {
    if (!eligible || processing) return;
    processing = true;
    try {
      if (_presentation != null) {
        final show = _presentation, owner = _presentationOwner;
        _presentation = null;
        _presentationOwner = null;
        if (owner == identity) show!();
      }
      while (eligible && pending && _presentation == null) {
        final revision = _arrivalRevision;
        final raw = await channel.invokeMapMethod<String, dynamic>('take');
        if (disposed) return;
        if (raw == null) {
          pending = revision != _arrivalRevision;
          if (pending) continue;
          break;
        }
        final id = raw['id'], items = raw['items'];
        if (id is! String ||
            id.isEmpty ||
            id.length > 128 ||
            items is! List ||
            items.length > 32) {
          message('外部文件请求无效，请重新选择文件。');
          continue;
        }
        if (!_seen.add(id)) continue;
        if (_seen.length > 128) _seen.remove(_seen.first);
        final owner = identity;
        Photo? photo;
        Preset? preset;
        var imported = 0;
        for (final item in items) {
          if (disposed || identity != owner) break;
          try {
            if (item is! Map) throw const AppFailure('外部文件请求无效，请重新选择文件。');
            final value = object(item);
            if (value['error'] case final String error) throw AppFailure(error);
            if (value['kind'] == 'preset') {
              preset = await state.receivePreset(value);
            } else {
              final received = await state.receivePhoto(value);
              photo ??= received;
            }
            imported++;
          } catch (failure) {
            if (!disposed && identity == owner) message('$failure');
          }
        }
        if (disposed || identity != owner) continue;
        final acceptedPhoto = photo, acceptedPreset = preset;
        if (acceptedPhoto != null || acceptedPreset != null) {
          _presentationOwner = owner;
          _presentation = () {
            if (acceptedPhoto != null) {
              openPhoto(acceptedPhoto);
            } else {
              openPreset(acceptedPreset!, id);
            }
            message(acceptedPhoto != null ? '已导入 $imported 个文件' : '预设已导入我的预设');
          };
          break;
        }
      }
    } on MissingPluginException {
      pending = false;
    } on PlatformException catch (failure) {
      pending = false;
      if (!disposed) message(failure.message ?? '无法打开外部文件，请重试。');
    } finally {
      processing = false;
      if (eligible && _presentation != null) {
        final show = _presentation, owner = _presentationOwner;
        _presentation = null;
        _presentationOwner = null;
        if (owner == identity) show!();
      }
    }
  }

  void dispose() {
    disposed = true;
    state.removeListener(changed);
    WidgetsBinding.instance.removeObserver(this);
    channel.setMethodCallHandler(null);
    _presentation = null;
  }
}
