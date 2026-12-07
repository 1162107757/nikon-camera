import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/print_page_layout.dart';

void main() {
  Map<String, Object> valid() => {
    'paperWidth': 288, 'paperHeight': 432,
    'contentLeft': 9, 'contentTop': 9, 'contentWidth': 270, 'contentHeight': 387,
    'imageLeft': -40, 'imageTop': 9, 'imageWidth': 350, 'imageHeight': 387,
    'marginsKnown': true,
  };
  test('fill may extend outside the printable clip', () {
    final plan = PrintPageLayout.fromMap(valid());
    expect(plan.image.left, lessThan(plan.content.left));
    expect(plan.marginsKnown, isTrue);
    expect(plan.paper.aspectRatio, 2 / 3);
  });
  test('rejects corrupt platform geometry before rendering', () {
    for (final entry in <String, Object>{
      'paperWidth': 0, 'imageHeight': -1, 'contentLeft': -1,
      'contentWidth': 400, 'contentTop': double.nan,
      'imageWidth': double.infinity,
    }.entries) {
      expect(() => PrintPageLayout.fromMap(valid()..[entry.key] = entry.value), throwsFormatException);
    }
  });
}
