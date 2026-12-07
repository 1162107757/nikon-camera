import 'dart:async';

import 'package:flutter/foundation.dart';

import 'domain.dart';

bool cameraLocalIpv4(String value) {
  final parts = value.split('.');
  if (parts.length != 4) return false;
  if (parts.any((part) => !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(part))) {
    return false;
  }
  final bytes = parts.map(int.tryParse).toList();
  if (bytes.any((part) => part == null || part < 0 || part > 255)) return false;
  return bytes[0] == 10 ||
      bytes[0] == 192 && bytes[1] == 168 ||
      bytes[0] == 172 && bytes[1]! >= 16 && bytes[1]! <= 31 ||
      bytes[0] == 169 && bytes[1] == 254;
}

/// Bonjour discovery never opens a PTP session or shares connection cancellation.
class CameraHotspotDiscovery extends ChangeNotifier {
  CameraHotspotDiscovery(this.core);
  final HueviaCore core;
  bool searching = false, searched = false, _disposed = false;
  String? error;
  List<Json> cameras = [];
  Json? selected;
  String? _request;
  int _generation = 0;

  Future<void> search() async {
    if (_disposed) return;
    stop(notify: false);
    final generation = ++_generation;
    final request =
        'hotspot-$generation-${DateTime.now().microsecondsSinceEpoch}';
    _request = request;
    searching = true;
    searched = false;
    error = null;
    cameras = [];
    selected = null;
    notifyListeners();
    try {
      final result = await core
          .discoverHotspotCameras(request)
          .timeout(const Duration(seconds: 15));
      if (_disposed || generation != _generation) return;
      final unique = <String, Json>{};
      for (final camera in result) {
        final host = camera['host'];
        final port = camera['port'];
        if (host is! String ||
            !cameraLocalIpv4(host) ||
            port is! int ||
            port < 1 ||
            port > 65535) {
          continue;
        }
        unique['$host:$port'] = camera;
      }
      cameras = unique.values.toList();
      if (cameras.length == 1) selected = cameras.single;
    } catch (failure) {
      if (_disposed || generation != _generation) return;
      error = failure is TimeoutException ? '搜索已结束，可以重新搜索。' : '$failure';
    } finally {
      // A timeout must also retire native browsing. Late resolves cannot change
      // this generation or cancel a newer scan with a different request id.
      unawaited(core.cancelHotspotSearch(request).catchError((Object _) {}));
      if (!_disposed && generation == _generation) {
        _request = null;
        searching = false;
        searched = true;
        notifyListeners();
      }
    }
  }

  void select(Json camera) {
    if (_disposed || !cameras.contains(camera)) return;
    selected = camera;
    notifyListeners();
  }

  void stop({bool notify = true}) {
    _generation++;
    final request = _request;
    _request = null;
    searching = false;
    if (request != null) {
      unawaited(core.cancelHotspotSearch(request).catchError((Object _) {}));
    }
    if (!_disposed && notify) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop(notify: false);
    super.dispose();
  }
}
