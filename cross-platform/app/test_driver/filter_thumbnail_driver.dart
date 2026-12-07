import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
  onScreenshot: (name, bytes, [arguments]) async {
    if (name != 'filter-thumbnail-fast-strip') return false;
    final directory = Directory(
      Platform.environment['HUEVIA_FILTER_EVIDENCE']!,
    );
    await directory.create(recursive: true);
    await File('${directory.path}/$name.png').writeAsBytes(bytes);
    return true;
  },
  responseDataCallback: (data) async {
    if (data == null) return;
    final directory = Directory(
      Platform.environment['HUEVIA_FILTER_EVIDENCE']!,
    );
    await directory.create(recursive: true);
    await File('${directory.path}/performance.json').writeAsString(
      jsonEncode(Map<String, dynamic>.from(data)..remove('screenshots')),
    );
  },
);
