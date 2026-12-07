import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Owns immersive mode for the whole workbench route across photo changes.
class WorkbenchImmersive extends StatefulWidget {
  const WorkbenchImmersive({super.key, required this.child});

  final Widget child;

  @override
  State<WorkbenchImmersive> createState() => _WorkbenchImmersiveState();
}

class _WorkbenchImmersiveState extends State<WorkbenchImmersive>
    with WidgetsBindingObserver {
  static const _window = MethodChannel('cc.huevia/workbench-window');
  bool _active = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = ModalRoute.isCurrentOf(context) ?? true;
    if (active == _active) return;
    _active = active;
    unawaited(_setImmersive(active));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_active && state == AppLifecycleState.resumed) {
      unawaited(_setImmersive(true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_active) unawaited(_setImmersive(false));
    super.dispose();
  }

  Future<void> _setImmersive(bool enabled) async {
    try {
      if (Platform.isAndroid) {
        await _window.invokeMethod<void>('immersive', enabled);
      } else if (Platform.isIOS) {
        await SystemChrome.setEnabledSystemUIMode(
          enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
        );
      }
    } on MissingPluginException {
      // The edge-to-edge layout is still usable in a development harness.
    } on PlatformException {
      // System bars remain available when immersive mode is unavailable.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
