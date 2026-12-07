import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/support.dart';
import 'package:huevia/theme.dart';

final hash = 'a' * 64;
final qr = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQ8KgAAAFUANnsm43hAAAAAElFTkSuQmCC',
);

Map<String, dynamic> channel(String id, String payee) => {
  'id': id,
  'payee': payee,
  'imageUrl': '/preset-library/app/support/qr/$id/$hash',
};

class PendingImages extends SupportService {
  final loads = <String, Completer<(Uint8List, String)>>{};
  final notes = <(String, String, Completer<String>)>[];

  @override
  Future<(Uint8List, String)> image(SupportMethod method) =>
      loads.putIfAbsent(method.id, Completer<(Uint8List, String)>.new).future;

  @override
  Future<String> note(SupportMethod method, String requestId) async =>
      method.id == 'wechat' ? 'HV-ABCDEFGHJKLM' : 'HV-23456789ABCD';
}

class PendingNotes extends PendingImages {
  @override
  Future<String> note(SupportMethod method, String requestId) {
    final result = Completer<String>();
    notes.add((method.id, requestId, result));
    return result.future;
  }
}

class PendingSupport extends PendingImages {
  final requests = <Completer<SupportSettings>>[];

  @override
  Future<SupportSettings> settings() {
    final request = Completer<SupportSettings>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  test('support configuration ignores hidden and invalid channels', () {
    final remote = channel('wechat', '错误收款方')
      ..['imageUrl'] =
          'https://other.example/preset-library/app/support/qr/wechat/$hash';
    final channels = [
      remote,
      channel('alipay', '支付宝收款方'),
      channel('wechat', '微信收款方'),
    ];
    expect(
      SupportSettings.fromJson({'enabled': false, 'channels': channels})
          .enabled,
      isFalse,
    );
    final settings = SupportSettings.fromJson({
      'enabled': true,
      'channels': channels,
      'promptProbability': .1,
    });
    expect(settings.methods.map((method) => method.payee), ['微信收款方', '支付宝收款方']);
    expect(settings.methods.first.image.host, 'huevia.cc');
    expect(settings.probability, .1);
    expect(
      SupportSettings.fromJson({
        'enabled': true,
        'channels': [remote],
      }).enabled,
      isFalse,
    );
  });

  testWidgets('selection shows the matching payee and only the selected code', (
    tester,
  ) async {
    final service = PendingImages();
    final settings = SupportSettings.fromJson({
      'enabled': true,
      'channels': [channel('wechat', '微信收款方'), channel('alipay', '支付宝收款方')],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: SupportPage(settings: settings, service: service),
      ),
    );
    expect(find.text('微信赞赏码'), findsOneWidget);
    expect(find.text('收款方 · 微信收款方'), findsOneWidget);
    await tester.pump();
    await tester.tap(find.text('支付宝'));
    await tester.pump();
    service.loads['wechat']?.complete((qr, 'image/png'));
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    expect(find.text('收款方 · 支付宝收款方'), findsOneWidget);
    service.loads['alipay']!.complete((qr, 'image/png'));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('请用支付宝扫一扫'), findsOneWidget);
  });

  testWidgets('support can be opened directly and retry its configuration', (
    tester,
  ) async {
    final service = PendingSupport();
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: SupportPage(service: service),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(service.loads, isEmpty);
    service.requests.single.completeError(StateError('offline'));
    await tester.pump();
    expect(find.text('暂时无法加载打赏方式。'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    service.requests.last.complete(
      SupportSettings.fromJson({
        'enabled': true,
        'channels': [channel('wechat', '微信收款方')],
      }),
    );
    await tester.pump();
    expect(service.requests, hasLength(2));
    expect(find.text('微信赞赏码'), findsOneWidget);
    await tester.pump();
    service.loads['wechat']!.complete((qr, 'image/png'));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('shows the QR during a note error and keeps the note on retry', (
    tester,
  ) async {
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final service = PendingNotes();
    final settings = SupportSettings.fromJson({
      'enabled': true,
      'channels': [channel('wechat', '微信收款方'), channel('alipay', '支付宝收款方')],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: SupportPage(settings: settings, service: service),
      ),
    );
    expect(service.notes.single.$1, 'wechat');
    expect(service.loads.keys, ['wechat']);
    service.notes.single.$3.completeError(StateError('offline'));
    service.loads['wechat']!.complete((qr, 'image/png'));
    await tester.pump();
    expect(find.text('付款备注服务暂不可用，仍可扫码付款。'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('分享二维码'), findsOneWidget);
    expect(find.byKey(const Key('support-copy-note')), findsNothing);
    await tester.tap(find.text('重试生成备注'));
    await tester.pump();
    expect(service.notes.last.$2, service.notes.first.$2);
    const wechat = 'HV-ABCDEFGHJKLM';
    service.notes.last.$3.complete(wechat);
    await tester.pump();
    expect(find.text('分享带备注的二维码'), findsOneWidget);
    await tester.tap(find.byKey(const Key('support-copy-note')));
    await tester.pump();
    expect(copied, wechat);

    await tester.tap(find.text('支付宝'));
    await tester.pump();
    expect(service.notes.last.$1, 'alipay');
    expect(service.notes.last.$2, isNot(service.notes.first.$2));
    service.notes.last.$3.complete('HV-23456789ABCD');
    await tester.pump();
    await tester.tap(find.text('微信'));
    await tester.pump();
    await tester.pump();
    expect(service.notes, hasLength(3));
    expect(
      tester
          .widget<SelectableText>(find.byKey(const Key('support-payment-note')))
          .data,
      wechat,
    );
  });
}
