import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:huevia/domain.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;
  testWidgets(
    'Native Bonjour browsing cancels only the matching discovery request',
    (tester) async {
      final core = HueviaCore();
      final id = 'native-hotspot-${DateTime.now().microsecondsSinceEpoch}';
      var completed = false;
      final search = core.discoverHotspotCameras(id);
      search.then<void>(
        (_) {
          completed = true;
        },
        onError: (Object _, StackTrace _) {
          completed = true;
        },
      );
      await tester.pump(const Duration(milliseconds: 200));
      await core.cancelHotspotSearch('$id-unrelated');
      await tester.pump(const Duration(milliseconds: 100));
      expect(completed, isFalse);
      await core.cancelHotspotSearch(id);
      final found = await search.timeout(const Duration(seconds: 3));
      expect(found, isA<List<Json>>());
      expect(completed, isTrue);
      // No core.initialize, camera.connect or PTP session is needed for discovery.
    },
  );
}
