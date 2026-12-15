import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/client_pick_stage.dart';
import 'package:huevia/client_pick_store.dart';
import 'package:huevia/domain.dart';

final _photos = List.generate(4, (i) {
  final name = 'DSC_000$i.JPG';
  return Photo('/local/$name', name, {'width': 1500, 'height': 1000});
});

Finder _key(String name) => find.byKey(ValueKey(name));
Finder _surface(int i) => _key('client-pick-photo-$i');
Finder _image(int i) => _key('image-${_photos[i].name}');

class _Session {
  _Session(this.count);

  final int count;
  int current = 0, interactions = 0;
  bool zoomed = false;
  late StateSetter update;
  final marks = <String, ClientMark>{};
  final zoomEvents = <bool>[];

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return ClientPickStage(
                photos: count == 1
                    ? [_photos[current]]
                    : _photos.take(count).toList(),
                current: _photos[current],
                imageBuilder: (photo) => Center(
                  child: AspectRatio(
                    aspectRatio: 1.5,
                    child: ColoredBox(
                      key: ValueKey('image-${photo.name}'),
                      color: Colors.orange,
                    ),
                  ),
                ),
                marks: marks,
                onFocus: (photo) =>
                    update(() => current = _photos.indexOf(photo)),
                onMark: (photo, mark) => update(() {
                  if (marks[photo.starKey] == mark) {
                    marks.remove(photo.starKey);
                  } else {
                    marks[photo.starKey] = mark;
                  }
                }),
                onPrevious: current == 0 ? null : () => update(() => current--),
                onNext: current == 3 ? null : () => update(() => current++),
                zoomed: zoomed,
                onZoomChanged: (value) => update(() {
                  zoomEvents.add(value);
                  zoomed = value;
                }),
                onInteract: () => update(() => interactions++),
              );
            },
          ),
        ),
      ),
    );
  }
}

Future<void> _doubleTap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'single shot holds immediately, swipes once and arrows stop at edges',
    (tester) async {
      final state = _Session(1);
      await state.mount(tester);
      final frame = tester.getRect(_surface(0));
      final image = tester.getRect(_image(0));
      expect(image.width / image.height, closeTo(1.5, .001));
      expect(frame.contains(image.center), isTrue);
      expect(image.width, lessThanOrEqualTo(frame.width));
      expect(image.height, lessThanOrEqualTo(frame.height));
      final drag = await tester.startGesture(frame.center);
      expect(state.interactions, 1);
      await drag.moveBy(const Offset(-160, 4));
      await drag.up();
      await tester.pumpAndSettle();
      expect(state.current, 1);
      await tester.tap(_key('client-pick-next'));
      await tester.pumpAndSettle();
      expect(state.current, 2);
      await tester.tap(_key('client-pick-previous'));
      await tester.pumpAndSettle();
      expect(state.current, 1);
      await tester.drag(_surface(0), const Offset(140, 1));
      await tester.pumpAndSettle();
      await tester.drag(_surface(0), const Offset(140, 1));
      await tester.pumpAndSettle();
      expect(state.current, 0);
    },
  );

  testWidgets('pinching then dragging never changes the photograph', (
    tester,
  ) async {
    final state = _Session(1);
    await state.mount(tester);
    final center = tester.getCenter(_surface(0));
    final a = await tester.startGesture(center - const Offset(60, 0));
    final b = await tester.startGesture(center + const Offset(60, 0));
    for (var i = 0; i < 4; i++) {
      await a.moveBy(const Offset(-26, 0));
      await b.moveBy(const Offset(26, 0));
      await tester.pump(const Duration(milliseconds: 25));
    }
    await b.up();
    await a.moveBy(const Offset(-100, 0));
    await a.up();
    await tester.pumpAndSettle();
    expect(state.zoomEvents, [true]);
    expect(_key('client-pick-next'), findsNothing);
    final before = tester.getTopLeft(_image(0));
    await tester.drag(_surface(0), const Offset(-112, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_image(0)).dx, lessThan(before.dx));
    expect(state.current, 0);
    await _doubleTap(tester, _surface(0));
    expect(state.zoomEvents, [true, false]);
    expect(_key('client-pick-next'), findsOneWidget);
  });

  for (final count in [2, 4]) {
    testWidgets(
      '$count views share magnification, independent marks and rotation',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(1024, 590));
        final state = _Session(count);
        await state.mount(tester);
        expect(_key('client-pick-next'), findsNothing);
        await tester.tap(_surface(1));
        await tester.pumpAndSettle();
        expect(state.current, 1);
        await tester.tap(_key('client-pick-mark-pending-1'));
        await tester.pumpAndSettle();
        await tester.tap(_key('client-pick-mark-picked-0'));
        await tester.pumpAndSettle();
        expect(state.current, 0);
        expect(state.marks, {
          _photos[0].starKey: ClientMark.picked,
          _photos[1].starKey: ClientMark.pending,
        });
        await tester.tap(_key('client-pick-mark-picked-0'));
        await tester.pumpAndSettle();
        expect(state.marks, {_photos[1].starKey: ClientMark.pending});
        final original = tester.getTopLeft(_image(0));
        await _doubleTap(tester, _surface(0));
        expect(state.zoomed, isTrue);
        double distance(int i) =>
            (tester.getTopLeft(_image(i)) - tester.getCenter(_surface(i)))
                .distance;
        expect(tester.getTopLeft(_image(0)).dx, lessThan(original.dx));
        for (var i = 1; i < count; ++i) {
          expect(distance(i), closeTo(distance(0), .1));
        }
        await tester.binding.setSurfaceSize(const Size(420, 680));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (count == 2) {
          expect(
            tester.getCenter(_surface(1)).dy,
            greaterThan(tester.getCenter(_surface(0)).dy),
          );
        }
        state.update(() => state.zoomed = false);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(_image(0)).dx,
          greaterThanOrEqualTo(tester.getTopLeft(_surface(0)).dx - .01),
        );
        await tester.binding.setSurfaceSize(const Size(310, 185));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(state.marks, {_photos[1].starKey: ClientMark.pending});
      },
    );
  }
}
