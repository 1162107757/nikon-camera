import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_retouch_api.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/settings.dart';
import 'package:huevia/theme.dart';

class _Session extends AppState {
  _Session() : super(HueviaCore());

  void signIn(String owner) {
    session = {
      'user': {'id': owner, 'username': owner},
    };
    notifyListeners();
  }
}

Future<void> _openSettings(WidgetTester tester, AppState state) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.light),
      home: SettingsPage(state: state),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Android settings opens the current account’s AI service and billing sheets',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final state = _Session()..signIn('owner');
      await const AiServiceStore(owner: 'owner').save(
        const AiServiceConfig(
          baseUrl: 'https://ai.example/v1',
          apiKey: 'test-only',
          colorModel: 'vision',
          billingMode: AiBillingMode.balance,
          billingPath: '/balance',
          billingField: 'data.balance',
        ),
      );
      await _openSettings(tester, state);
      final entry = find.text('AI 服务设置');
      expect(entry, findsOneWidget);
      expect(find.text('仅保存在本机，不同步到云端'), findsOneWidget);
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.textContaining('不会保存到 Huevia 云端'), findsOneWidget);
      expect(find.textContaining('只有确认修图后'), findsOneWidget);
      expect(find.text('https://ai.example/v1'), findsOneWidget);
      expect(find.text('test-only'), findsNothing);
      await tester.tap(find.text('余额与用量'));
      await tester.pumpAndSettle();
      expect(find.text('刷新余额').hitTestable(), findsOneWidget);
      state.signIn('another');
      await tester.pumpAndSettle();
      expect(find.text('余额与用量'), findsNothing);
      expect(find.text('https://ai.example/v1'), findsNothing);
      expect(entry.hitTestable(), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('AI service settings is available on iOS', (tester) async {
    await _openSettings(tester, _Session());
    expect(find.text('AI 服务设置'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
