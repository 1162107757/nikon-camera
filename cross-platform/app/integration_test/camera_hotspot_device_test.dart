import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/camera_hotspot_test.dart' as hotspot;
import '../test/camera_connection_test.dart' as connection;
import '../test/camera_transport_selection_test.dart' as transport;
import '../test/camera_intent_test.dart' as intent;
import '../test/camera_reconnect_226_test.dart' as reconnect;
import '../test/camera_navigation_test.dart' as navigation;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;
  hotspot.main();
  connection.main();
  transport.main();
  intent.main();
  reconnect.main();
  navigation.main();
}
