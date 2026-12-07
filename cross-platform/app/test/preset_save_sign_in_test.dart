import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/legacy_preset_details.dart';
import 'package:huevia/preset_format_conversion.dart';
import 'package:huevia/profile.dart';
import 'package:huevia/theme.dart';

const _owner = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const _account = {
  'user': {'id': _owner, 'username': 'preset_tester'},
  'verified': true,
};

const _online = Preset({
  'id': 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
  'sha256': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  'name': '海风配方',
  'fileFormat': 'NP3',
}, online: true);

class _PresetCore extends HueviaCore {
  final downloads = <Json>[];
  final logins = <Json>[];
  final registrations = <Json>[];
  final imports = <(String owner, String source)>[];
  Completer<Json>? downloadResult;

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    switch (operation) {
      case 'account.login':
        logins.add(payload);
        return _account;
      case 'account.challenge':
        return {
          'id': 'cccccccc-cccc-cccc-cccc-cccccccccccc',
          'image':
              'data:image/png;base64,'
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP48OHDfwAJdAPQXHvArAAAAABJRU5ErkJggg==',
        };
      case 'account.register':
        registrations.add(payload);
        return _account;
      case 'online.download':
        downloads.add(payload);
        return downloadResult?.future ?? {'added': true};
      case 'library.list':
        return {'items': []};
      case 'community.get':
        return {'items': []};
      case 'media.showcase':
        return {};
      case 'online.convertPlan':
        final target = payload['targetFormat'] as String;
        return {
          'sourceFormat': 'NP3',
          'targetFormat': target,
          'cameraName': 'SEA BREEZE',
          'rows': [],
          'bytes': base64Encode(utf8.encode(target)),
        };
      case 'library.import':
        final file = File(payload['path'] as String);
        imports.add((payload['owner'] as String, file.readAsStringSync()));
        return {'added': true};
      default:
        throw StateError(operation);
    }
  }
}

Future<void> _openDetail(WidgetTester tester, AppState state) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.light),
      home: LegacyPresetDetails(
        state: state,
        preset: _online,
        onShare: () {},
        onCategory: () {},
        onRemove: () {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _login(WidgetTester tester) async {
  await tester.ensureVisible(find.text('使用账号密码登录'));
  await tester.tap(find.text('使用账号密码登录'));
  await tester.pumpAndSettle();
  final inputs = find.byType(TextField);
  await tester.enterText(inputs.at(0), 'preset_tester');
  await tester.enterText(inputs.at(1), 'fixture-password');
  await tester.ensureVisible(find.widgetWithText(TextButton, '登录'));
  await tester.tap(find.widgetWithText(TextButton, '登录'));
  await tester.pumpAndSettle();
}

void main() {
  final save = find.widgetWithText(TextButton, '保存到我的预设');

  test(
    'Guest and stale owners cannot invoke the preset download bridge',
    () async {
      final core = _PresetCore();
      final state = AppState(core);
      addTearDown(state.dispose);

      await expectLater(
        state.downloadOnlinePreset(_online, ''),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(
        state.downloadOnlinePreset(_online, _owner),
        throwsA(isA<AppFailure>()),
      );
      state.session = _account;
      await expectLater(
        state.downloadOnlinePreset(_online, 'stale-owner'),
        throwsA(isA<AppFailure>()),
      );
      expect(core.downloads, isEmpty);
    },
  );

  testWidgets('Guest cancellation never downloads the selected preset', (
    tester,
  ) async {
    final core = _PresetCore();
    final state = AppState(core);
    addTearDown(state.dispose);
    await _openDetail(tester, state);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsOneWidget);
    expect(core.downloads, isEmpty);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsNothing);
    expect(save, findsOneWidget);
    expect(core.logins, isEmpty);
    expect(core.downloads, isEmpty);
  });

  testWidgets('Password login resumes exactly one save as the new account', (
    tester,
  ) async {
    final core = _PresetCore()..downloadResult = Completer<Json>();
    final state = AppState(core);
    addTearDown(state.dispose);
    await _openDetail(tester, state);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(core.downloads, isEmpty);

    await _login(tester);
    expect(find.byType(AccountPage), findsNothing);
    expect(find.byType(LegacyPresetDetails), findsOneWidget);
    expect(core.logins, hasLength(1));
    expect(core.downloads, [
      {'preset': _online.data, 'owner': _owner},
    ]);

    final pendingSave = find.widgetWithText(TextButton, '正在保存');
    expect(tester.widget<TextButton>(pendingSave).onPressed, isNull);
    await tester.tap(pendingSave);
    await tester.pump();
    expect(core.downloads, hasLength(1));
    core.downloadResult!.complete({'added': true});
    await tester.pumpAndSettle();
    expect(find.text('已保存到我的预设'), findsOneWidget);
  });

  testWidgets('An existing account saves directly without a login page', (
    tester,
  ) async {
    final core = _PresetCore();
    final state = AppState(core)..session = _account;
    addTearDown(state.dispose);
    await _openDetail(tester, state);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsNothing);
    expect(core.logins, isEmpty);
    expect(core.downloads.single['owner'], _owner);
    expect(core.downloads.single['preset'], _online.data);
  });

  testWidgets('Registration returns from both account routes to save once', (
    tester,
  ) async {
    final core = _PresetCore();
    final state = AppState(core);
    addTearDown(state.dispose);
    await _openDetail(tester, state);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final register = find.widgetWithText(TextButton, '注册账号');
    await tester.ensureVisible(register);
    await tester.tap(register);
    await tester.pumpAndSettle();
    expect(core.downloads, isEmpty);

    final fields = find.byType(TextFormField);
    for (final (index, input) in [
      (0, 'preset_tester'),
      (1, 'fixture-password'),
      (2, 'fixture-password'),
      (3, 'ABCD'),
    ]) {
      await tester.enterText(fields.at(index), input);
    }
    final submit = find.text('注册并登录');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(core.registrations, hasLength(1));
    expect(find.byType(AccountPage), findsNothing);
    expect(find.byType(LegacyPresetDetails), findsOneWidget);
    expect(core.downloads, [
      {'preset': _online.data, 'owner': _owner},
    ]);
  });

  testWidgets('Online conversion saves the same confirmed copy after login', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'huevia-preset-login',
    );
    final core = _PresetCore()..root = directory.path;
    final state = AppState(core);
    addTearDown(() {
      state.dispose();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: PresetFormatConversionPage(state: state, preset: _online),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'NP2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('转换为 NP2'));
    await tester.pumpAndSettle();
    expect(find.text('转换完成'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '加入我的预设'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsOneWidget);
    expect(core.imports, isEmpty);
    await _login(tester);
    expect(find.byType(AccountPage), findsNothing);

    final confirmed = find.text('已加入我的预设');
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      final staging = Directory('${directory.path}/preset-conversions');
      if (core.imports.isNotEmpty &&
          staging.existsSync() &&
          staging.listSync().isEmpty &&
          confirmed.evaluate().isNotEmpty) {
        break;
      }
    }
    expect(core.imports, [(_owner, 'NP2')]);
    expect(confirmed, findsOneWidget);
    expect(core.downloads, isEmpty);
  });
}
