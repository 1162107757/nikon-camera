import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
  onScreenshot: (name, bytes, [arguments]) async {
    if (!RegExp(r'^np3-preview-[12]$').hasMatch(name)) return false;
    final directory = Directory(
      Platform.environment['HUEVIA_PREVIEW_EVIDENCE'] ??
          '../../docs/validation/preset-preview-fix-20261206/android',
    );
    await directory.create(recursive: true);
    await File('${directory.path}/$name.png').writeAsBytes(bytes);
    return true;
  },
);
