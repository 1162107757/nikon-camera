import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/album_operations.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';
import 'package:path/path.dart' as p;

class _IosAlbumCore extends HueviaCore {
  _IosAlbumCore(String directory) {
    root = directory;
    platform = 'ios';
  }

  final operations = <String>[];
  final deleteIds = <String>[];

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    operations.add(operation);
    if (operation == 'draft.load') {
      return {'sourceSha': 'a' * 64};
    }
    if (operation == 'album.deleteOriginal') {
      expect(payload['expectedSourceSha'], 'a' * 64);
      deleteIds.add(payload['operationId'] as String);
      final photo = File(payload['path'] as String);
      if (await photo.exists()) await photo.delete();
      return {'deleted': true};
    }
    throw AppFailure('Unexpected operation $operation');
  }
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var retry = 0; retry < 40 && finder.evaluate().isEmpty; retry++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

void main() {
  testWidgets(
    'iOS application album deletes the photo and repairs its index on retry',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'huevia-album-test-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final original = File(p.join(directory.path, 'originals', 'photo.jpg'));
      original.parent.createSync();
      original.writeAsBytesSync([1, 2, 3]);
      final index = Directory(p.join(directory.path, 'photos-index.json'));
      index.createSync();
      final core = _IosAlbumCore(directory.path);
      final state = AppState(core)
        ..photos = [Photo(original.path, 'photo.jpg', {})];
      addTearDown(state.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.light),
          home: AlbumDeletePage(
            state: state,
            rows: [
              {'id': original.path, 'name': 'photo.jpg'},
            ],
            phone: false,
          ),
        ),
      );

      final checkboxes = tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect(checkboxes.map((item) => item.value), [true, false, false]);
      await tester.tap(find.text('删除所选范围'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('应用内原图'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('按所选范围删除'));
      await tester.pump();
      await _waitFor(tester, find.text('重试未完成项'));
      expect(original.existsSync(), isFalse);
      expect(state.photos, hasLength(1));

      index.deleteSync();
      await tester.tap(find.text('重试未完成项'));
      await tester.pump();
      await _waitFor(tester, find.text('已完成 1/1'));
      expect(state.photos, isEmpty);
      expect(File(index.path).readAsStringSync(), '[]');
      expect(core.operations, [
        'draft.load',
        'album.deleteOriginal',
        'album.deleteOriginal',
      ]);
      expect(core.deleteIds.toSet(), hasLength(1));
    },
  );
}
