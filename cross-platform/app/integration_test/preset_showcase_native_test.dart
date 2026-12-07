import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:huevia/domain.dart';

import 'preset_showcase_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'All 58 imported NP3 previews render through the real native showcase',
    (tester) async {
      final core = HueviaCore();
      await core.initialize();
      if (Platform.isAndroid) {
        await binding.convertFlutterSurfaceToImage();
        await tester.pumpAndSettle();
      }
      await runPresetShowcaseFixture(
        core,
        tester,
        capture: (name) async {
          await binding.takeScreenshot(name);
        },
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
