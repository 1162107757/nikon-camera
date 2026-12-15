import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/ai_retouch_templates.dart';
import 'package:huevia/portrait_ai_controls.dart';

void main() {
  late PortraitAiDraft draft;
  late List<String> requests;

  setUp(() {
    draft = PortraitAiDraft();
    requests = [];
  });
  tearDown(() => draft.dispose());

  Widget panel({
    bool enabled = true,
    double width = 360,
    double height = 174,
    double scale = 1,
  }) => MaterialApp(
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SizedBox(
          width: width,
          height: height,
          child: PortraitAiControls(
            draft: draft,
            enabled: enabled,
            onGenerate: () => requests.add(draft.prompt),
          ),
        ),
      ),
    ),
  );

  final extra = find.byKey(const Key('portrait-ai-extra'));
  final generate = find.byKey(const Key('portrait-ai-generate'));
  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('a single tap requests whole-image retouch with no face data', (
    tester,
  ) async {
    await tester.pumpWidget(panel());
    expect(find.text('补充要求（可选）'), findsOneWidget);
    expect(find.text('开始精修'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    expect(find.text('眼睛'), findsNothing);
    expect(find.text('重新识别人脸'), findsNothing);
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as ResizeImage).imageProvider,
      const AssetImage('assets/ai-recipes/portrait-parts.jpg'),
    );
    expect(requests, isEmpty);
    await tap(tester, generate);
    expect(requests, [draft.prompt]);
    expect(draft.prompt, contains('整张原片'));
    expect(draft.prompt, contains('保留每个人的身份'));
    expect(draft.prompt, contains('不增添'));
    AiTemplateShelf.validatePrompt(draft.prompt);
  });

  testWidgets(
    'optional notes validate before use and can be cancelled or reset',
    (tester) async {
      await tester.pumpWidget(panel());
      final initial = draft.prompt;
      await tap(tester, extra);
      final field = find.byType(TextField);
      await tester.enterText(field, 'sk-test-only-1234567890');
      await tap(tester, find.text('完成'));
      expect(find.textContaining('请不要在修图要求中填写密钥'), findsOneWidget);
      expect(draft.prompt, initial);
      await tester.enterText(field, '  只修左边的人，保留雀斑  ');
      await tap(tester, find.text('完成'));
      expect(requests, isEmpty);
      expect(draft.prompt, startsWith(initial));
      expect(draft.prompt, endsWith('只修左边的人，保留雀斑'));
      await tap(tester, extra);
      await tester.enterText(field, '只修右边的人');
      await tap(tester, find.byTooltip('关闭'));
      await tap(tester, generate);
      expect(requests.single, endsWith('只修左边的人，保留雀斑'));
      draft.reset();
      await tester.pump();
      expect(draft.prompt, initial);
      expect(find.text('补充要求（可选）'), findsOneWidget);
    },
  );

  testWidgets(
    'default and custom text together fit the service prompt budget',
    (tester) async {
      await tester.pumpWidget(panel());
      await tap(tester, extra);
      await tester.enterText(find.byType(TextField), '字' * 500);
      await tap(tester, find.text('完成'));
      expect(draft.prompt.length, 500);
      AiTemplateShelf.validatePrompt(draft.prompt);
      await tap(tester, extra);
      await tester.enterText(find.byType(TextField), '');
      await tap(tester, find.text('完成'));
      expect(find.text('补充要求（可选）'), findsOneWidget);
      expect(draft.prompt, isNot(contains('补充要求')));
    },
  );

  testWidgets(
    'small panels retain their actions and disabled buttons are inert',
    (tester) async {
      for (final height in [48.0, 96.0, 130.0, 180.0]) {
        await tester.pumpWidget(panel(width: 240, scale: 2.5, height: height));
        expect(generate.hitTestable(), findsOneWidget);
        expect(extra.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(panel(enabled: false));
      await tap(tester, extra);
      await tap(tester, generate);
      expect(find.byType(TextField), findsNothing);
      expect(requests, isEmpty);
    },
  );
}
