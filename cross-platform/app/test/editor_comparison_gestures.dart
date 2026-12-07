part of 'editor_filter_dock_test.dart';

Future<void> _openComparisonGestures(WidgetTester tester) async {
  await _open(tester);
  await tester.tap(find.byKey(const ValueKey('filter-open-comparison')));
  await _frames(tester, 12);
}

Finder _zoomTransform(int index) => find.descendant(
  of: find.byKey(ValueKey('preset-comparison-tile-$index')),
  matching: find.byType(Transform),
);

Matrix4 _photoMatrix(WidgetTester tester, int index) =>
    tester.widget<Transform>(_zoomTransform(index)).transform;

void registerComparisonGestureTests() {
  testWidgets('Pinch spanning two grid photos zooms both around one location', (
    tester,
  ) async {
    await _openComparisonGestures(tester);
    final left = tester.getRect(_zoomTransform(0));
    final right = tester.getRect(_zoomTransform(1));
    final a = await tester.startGesture(
      Offset(left.right - 25, left.center.dy),
    );
    final b = await tester.startGesture(
      Offset(right.left + 25, right.center.dy),
    );
    await a.moveBy(const Offset(-20, 0));
    await b.moveBy(const Offset(20, 0));
    await a.up();
    await b.up();
    await tester.pump();
    final first = _photoMatrix(tester, 0);
    final second = _photoMatrix(tester, 1);
    expect(first.entry(0, 0), greaterThan(1.4));
    expect(second.entry(0, 0), closeTo(first.entry(0, 0), 0.001));
    expect(second.entry(0, 3), closeTo(first.entry(0, 3), 0.001));
    final grid = tester.widget<GridView>(
      find.byKey(const ValueKey('preset-comparison-grid')),
    );
    expect(grid.controller!.offset, 0);
  });

  testWidgets('Zoomed pan synchronizes and survives grid and deck changes', (
    tester,
  ) async {
    await _openComparisonGestures(tester);
    await tester.tap(find.byKey(const ValueKey('preset-comparison-zoom')));
    await tester.pump();
    final before = _photoMatrix(tester, 0);
    expect(before.entry(0, 0), 2);
    await tester.dragFrom(
      tester.getCenter(_zoomTransform(0)),
      const Offset(-38, 0),
    );
    await tester.pump();
    final panned = _photoMatrix(tester, 0);
    expect(panned.entry(0, 3), lessThan(before.entry(0, 3) - 15));
    expect(
      _photoMatrix(tester, 1).entry(0, 3),
      closeTo(panned.entry(0, 3), .001),
    );
    await tester.tap(
      find.byKey(const ValueKey('preset-comparison-layout-deck')),
    );
    await _frames(tester);
    expect(_photoMatrix(tester, 0).entry(0, 0), 2);
    await tester.tap(
      find.byKey(const ValueKey('preset-comparison-layout-grid')),
    );
    await _frames(tester);
    expect(
      _photoMatrix(tester, 0).entry(0, 3),
      closeTo(panned.entry(0, 3), .001),
    );
  });

  testWidgets(
    'At 1x photos allow vertical grid scrolling and horizontal paging',
    (tester) async {
      await _openComparisonGestures(tester);
      final grid = tester.widget<GridView>(
        find.byKey(const ValueKey('preset-comparison-grid')),
      );
      await tester.dragFrom(
        tester.getCenter(_zoomTransform(0)),
        const Offset(0, -120),
      );
      await _frames(tester);
      expect(grid.controller!.offset, greaterThan(0));
      await tester.tap(
        find.byKey(const ValueKey('preset-comparison-layout-deck')),
      );
      await _frames(tester);
      final deck = tester.widget<PageView>(
        find.byKey(const ValueKey('preset-comparison-deck')),
      );
      expect(deck.controller!.page, closeTo(0, .01));
      await tester.dragFrom(
        tester.getCenter(_zoomTransform(0)),
        const Offset(-240, 0),
      );
      await _frames(tester, 15);
      expect(deck.controller!.page, closeTo(1, .01));
      expect(_photoMatrix(tester, 1).entry(0, 0), 1);
    },
  );
}
