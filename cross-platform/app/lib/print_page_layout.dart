import 'dart:ui';

/// Geometry returned by the same Android placement code that writes the PDF.
class PrintPageLayout {
  const PrintPageLayout(
    this.paper,
    this.content,
    this.image,
    this.marginsKnown,
  );
  final Size paper;
  final Rect content, image;
  final bool marginsKnown;

  factory PrintPageLayout.fromMap(Map<Object?, Object?> map) {
    double number(String key) {
      final value = map[key];
      if (value is! num || !value.isFinite || value.abs() > 100000) {
        throw const FormatException('Invalid print geometry');
      }
      return value.toDouble();
    }

    Rect rect(String prefix) => Rect.fromLTWH(
      number('${prefix}Left'),
      number('${prefix}Top'),
      number('${prefix}Width'),
      number('${prefix}Height'),
    );
    final paper = Size(number('paperWidth'), number('paperHeight'));
    final content = rect('content'), image = rect('image');
    if (paper.isEmpty ||
        content.isEmpty ||
        image.isEmpty ||
        content.left < 0 ||
        content.top < 0 ||
        content.right > paper.width + .001 ||
        content.bottom > paper.height + .001) {
      throw const FormatException('Invalid printable area');
    }
    return PrintPageLayout(paper, content, image, map['marginsKnown'] == true);
  }
}
