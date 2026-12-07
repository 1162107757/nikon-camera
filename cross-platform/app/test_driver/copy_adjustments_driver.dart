import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
  onScreenshot: (name, bytes, [arguments]) async {
    if (!RegExp(
      r'^(copy-(adjustments-(light|dark-large)|phone-targets-light)|adjusted-album-previews)$',
    ).hasMatch(name)) {
      return false;
    }
    final directory = Directory(
      Platform.environment['HUEVIA_COPY_EVIDENCE'] ??
          '../../docs/validation/copy-adjustments-20261206/android',
    );
    await directory.create(recursive: true);
    await File('${directory.path}/$name.png').writeAsBytes(bytes);
    return true;
  },
);
