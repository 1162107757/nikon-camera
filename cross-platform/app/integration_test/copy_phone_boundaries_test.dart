import 'package:integration_test/integration_test.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/copy_phone_targets_test.dart' as phone;
import '../test/adjusted_photo_thumbnail_test.dart' as adjusted;
import 'copy_adjustments_native_test.dart' as native;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('Native gallery', native.main);
  group('Phone selection boundaries', phone.main);
  group('Adjusted preview boundaries', adjusted.main);
}
