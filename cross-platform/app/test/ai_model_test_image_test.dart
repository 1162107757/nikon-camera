import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_model_test_image.dart';
import 'package:huevia/ai_retouch_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR4nGMQWm3yHx9mGBkKAKq5fAFPbl0bAAAAAElFTkSuQmCC',
  );

  test(
    'model image test decodes a real frame and returns its dimensions',
    () async {
      expect(await validateAiTestImage(png), (width: 8, height: 8));
    },
  );

  test('model image test rejects a fake signature, truncation, and missing pixel data', () async {
    for (final broken in [
      Uint8List.fromList([
        0xff,
        0xd8,
        0xff,
        ...utf8.encode('private-data'),
        0xff,
        0xd9,
      ]),
      Uint8List.sublistView(png, 0, png.length - 1),
      Uint8List.fromList([...png.take(33), ...png.skip(png.length - 12)]),
    ]) {
      await expectLater(
        validateAiTestImage(broken),
        throwsA(
          isA<AiServiceException>().having(
            (e) => e.message,
            'safe message',
            isNot(contains('private-data')),
          ),
        ),
      );
    }
  });

  test(
    'model image test rejects oversized responses before decoding',
    () async {
      await expectLater(
        validateAiTestImage(Uint8List(16 * 1024 * 1024 + 1)),
        throwsA(
          isA<AiServiceException>().having(
            (e) => e.message,
            'byte limit',
            contains('16 MB'),
          ),
        ),
      );
    },
  );
}
