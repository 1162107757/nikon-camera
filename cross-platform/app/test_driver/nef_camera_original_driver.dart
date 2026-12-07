import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
  writeResponseOnFailure: true,
  responseDataCallback: (data) async {
    if (data == null) return;
    final directory = Directory(
      Platform.environment['HUEVIA_CAMERA_ORIGINAL_EVIDENCE']!,
    );
    await directory.create(recursive: true);
    final measurements = Map<String, dynamic>.from(data);
    for (final key in ['defaultPreview', 'editedPreview']) {
      final bytes = measurements.remove(key) as String?;
      if (bytes != null) {
        await File('${directory.path}/$key.jpg')
            .writeAsBytes(base64Decode(bytes));
      }
    }
    await File(
      '${directory.path}/measurements.json',
    ).writeAsString(const JsonEncoder.withIndent('  ').convert(measurements));
  },
);
