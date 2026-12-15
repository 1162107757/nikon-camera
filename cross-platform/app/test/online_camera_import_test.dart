import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_slots.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/legacy_preset_details.dart';
import 'package:huevia/theme.dart';

import 'camera_slots_ui_test.dart' show SlotsTestCore;

const _owner = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const _preset = Preset({
  'id': 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
  'sha256': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  'name': '海风配方',
  'fileFormat': 'NP3',
}, online: true);

Json _originalSource() => {
  'fileFormat': 'NP3',
  'cameraName': 'SEA BREEZE',
  'fileBase64': base64Encode(utf8.encode('original NP3 bytes')),
};

class _Core extends SlotsTestCore {
  _Core(Directory directory) {
    root = directory.path;
  }

  Completer<Json>? originalResult;
  String? preparedContents;

  Iterable<Json> requests(String operation) =>
      calls.where((call) => call.$1 == operation).map((call) => call.$2);

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    switch (operation) {
      case 'media.showcase':
        return {};
      case 'community.get':
        return {'items': []};
      case 'online.cameraSource':
        calls.add((operation, Map.of(payload)));
        return originalResult?.future ?? _originalSource();
      case 'online.convertPlan':
        calls.add((operation, Map.of(payload)));
        final target = payload['targetFormat'] as String;
        return {
          'sourceFormat': 'NP3',
          'targetFormat': target,
          'cameraName': 'SEA BREEZE',
          'rows': [
            {'label': '色彩混合器', 'status': 'omitted'},
          ],
          'bytes': base64Encode(utf8.encode('converted $target bytes')),
        };
      case 'camera.slots.prepare':
        preparedContents = File(payload['path'] as String).readAsStringSync();
    }
    return super.call(operation, payload, jobId);
  }

  void expectNoLibraryWrites() {
    expect(
      calls.where(
        (call) =>
            call.$1.startsWith('library.') || call.$1 == 'online.download',
      ),
      isEmpty,
    );
  }
}

void main() {
  late Directory temp;
  late _Core core;
  late AppState state;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('huevia-online-camera-test');
    core = _Core(temp);
    state = AppState(core);
  });

  tearDown(() {
    state.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> openDetail(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: LegacyPresetDetails(
          state: state,
          preset: _preset,
          onShare: () {},
          onCategory: () {},
          onRemove: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<File> prepareSlot(WidgetTester tester, int target) async {
    final slot = find.byKey(ValueKey('camera-slot-$target'));
    await tester.ensureVisible(slot);
    await tester.tap(slot);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('camera-slot-import')));
    await tester.pumpAndSettle();
    final prepared = core.requests('camera.slots.prepare').single;
    expect(prepared['target'], target);
    expect(find.text('确认写入此槽位'), findsOneWidget);
    expect(core.requests('camera.slots.execute'), isEmpty);
    return File(prepared['path'] as String);
  }

  Future<void> confirmAndClose(
    WidgetTester tester,
    int target,
    File staged,
  ) async {
    await tester.tap(find.text('确认写入此槽位'));
    await tester.pumpAndSettle();
    expect(core.requests('camera.slots.execute'), [
      {'session': 'slots-owned', 'confirmationId': 'nonce', 'confirmed': true},
    ]);
    expect(find.text('已保存到 C${target - 200}'), findsOneWidget);
    expect(staged.existsSync(), isTrue);
    await tester.runAsync(() => tester.tap(find.text('完成')));
    await _pumpUntil(
      tester,
      () =>
          find.byType(CameraSlotsPage).evaluate().isEmpty &&
          !staged.parent.existsSync(),
    );
    core.expectNoLibraryWrites();
  }

  testWidgets(
    'Online original writes its staged NP3 through slot confirmation',
    (tester) async {
      state.session = {
        'user': {'id': _owner},
      };
      await openDetail(tester);
      final direct = find.byKey(const ValueKey('preset-detail-import-camera'));
      await tester.ensureVisible(direct);
      await tester.runAsync(() => tester.tap(direct));
      await _pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey('camera-slot-203')).evaluate().isNotEmpty,
      );
      expect(core.requests('online.cameraSource'), [
        {'owner': _owner, 'preset': _preset.data},
      ]);
      final staged = await prepareSlot(tester, 203);
      expect(staged.path.toLowerCase(), endsWith('.np3'));
      expect(core.preparedContents, 'original NP3 bytes');
      await confirmAndClose(tester, 203, staged);
      expect(find.byType(LegacyPresetDetails), findsOneWidget);
    },
  );

  testWidgets(
    'Online conversion sends only the selected target bytes to a slot',
    (tester) async {
      await openDetail(tester);
      final convert = find.byKey(
        const ValueKey('preset-detail-convert-camera'),
      );
      await tester.scrollUntilVisible(
        convert,
        240,
        scrollable: find
            .descendant(
              of: find.byType(LegacyPresetDetails),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(convert);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'NP2'));
      await tester.pumpAndSettle();
      expect(find.text('色彩混合器'), findsOneWidget);
      expect(find.text('省略'), findsOneWidget);
      expect(core.requests('online.convertPlan').last, {
        'owner': '',
        'preset': _preset.data,
        'targetFormat': 'NP2',
      });
      final transfer = find.byKey(
        const ValueKey('preset-conversion-import-camera'),
      );
      await tester.ensureVisible(transfer);
      await tester.runAsync(() => tester.tap(transfer));
      await _pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey('camera-slot-202')).evaluate().isNotEmpty,
      );
      final staged = await prepareSlot(tester, 202);
      expect(staged.path.toLowerCase(), endsWith('.np2'));
      expect(core.preparedContents, 'converted NP2 bytes');
      expect(core.requests('online.cameraSource'), isEmpty);
      await confirmAndClose(tester, 202, staged);
    },
  );

  testWidgets('An account change retires an in-flight online original', (
    tester,
  ) async {
    state.session = {
      'user': {'id': _owner},
    };
    core.originalResult = Completer<Json>();
    await openDetail(tester);
    final direct = find.byKey(const ValueKey('preset-detail-import-camera'));
    await tester.ensureVisible(direct);
    await tester.tap(direct);
    await tester.pumpAndSettle();
    expect(core.requests('online.cameraSource'), hasLength(1));
    state.acceptAuthenticatedSession({
      'user': {'id': 'cccccccc-cccc-cccc-cccc-cccccccccccc'},
      'verified': true,
    });
    core.originalResult!.complete(_originalSource());
    await tester.pumpAndSettle();
    expect(find.byType(CameraSlotsPage), findsNothing);
    expect(core.requests('camera.slots.prepare'), isEmpty);
    expect(core.requests('camera.slots.execute'), isEmpty);
    expect(temp.listSync(), isEmpty);
    core.expectNoLibraryWrites();
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail('Camera import did not reach the expected state');
}
