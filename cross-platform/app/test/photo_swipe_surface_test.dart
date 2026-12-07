import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/photo_swipe_surface.dart';

void main() {
  testWidgets(
    'a project photo can be located in a refreshed list by its stable path',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PhotoSequence<Map<String, String>>(
            items: [
              {'path': 'one'},
              {'path': 'two'},
            ],
            initial: {'path': 'one'},
            idOf: (row) => row['path'],
            builder: (row, previous, next) => PhotoSwipeSurface(
              onPrevious: previous,
              onNext: next,
              child: Center(child: Text(row['path']!)),
            ),
          ),
        ),
      );
      await tester.drag(find.byType(PhotoSwipeSurface), const Offset(-100, 0));
      await tester.pump();
      expect(find.text('two'), findsOneWidget);
    },
  );
  testWidgets('photo swipes respect the list, zoom, and a second finger', (
    tester,
  ) async {
    var zoomed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoSequence<String>(
          items: const ['B', 'A', 'C'],
          initial: 'A',
          builder: (name, previous, next) => PhotoSwipeSurface(
            onPrevious: previous,
            onNext: next,
            canSwipe: () => !zoomed,
            child: Center(child: Text(name)),
          ),
        ),
      ),
    );
    final surface = find.byType(PhotoSwipeSurface);
    Future<void> slide(double dx) async {
      await tester.drag(surface, Offset(dx, 0));
      await tester.pump();
    }

    await slide(-110);
    await slide(-110);
    expect(find.text('C'), findsOneWidget);
    zoomed = true;
    await slide(110);
    expect(find.text('C'), findsOneWidget);
    zoomed = false;
    final first = await tester.startGesture(const Offset(100, 100));
    final second = await tester.startGesture(const Offset(120, 100));
    await second.up();
    await first.moveBy(const Offset(110, 0));
    await first.up();
    await tester.pump();
    expect(find.text('C'), findsOneWidget);
    await slide(110);
    await slide(110);
    expect(find.text('B'), findsOneWidget);
  });
}
