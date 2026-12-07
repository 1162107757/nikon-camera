import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/photo_print.dart';
import 'package:huevia/theme.dart';

const channel = MethodChannel('cc.huevia/photo-print');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;
  late List<String> paths;
  late TestDefaultBinaryMessenger messenger;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('huevia-photo-print-test');
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQ8KgAAAFUANnsm43hAAAAAElFTkSuQmCC',
    );
    paths = [
      for (final name in ['second.png', 'first.png'])
        (await File('${folder.path}/$name').writeAsBytes(png)).path,
    ];
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    for (final path in paths) {
      await File(path).delete();
    }
    await folder.delete();
  });

  Future<void> open(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: const PhotoPrintPage(),
    ),
  );

  Map<String, Object> plan(Map args, {bool known = false}) {
    final sizes = {
      'a4': const Size(595.296, 841.896),
      'photo5': const Size(252.288, 360),
      'photo6': const Size(288, 432),
      'photo7': const Size(360, 504),
    };
    var size = sizes[args['paper']] ?? const Size(300, 500);
    if (args['landscape'] == true) size = Size(size.height, size.width);
    // A square fixture with an asymmetric bottom margin from the driver.
    final area = Rect.fromLTWH(
      known ? 9 : 0,
      known ? 9 : 0,
      size.width - (known ? 18 : 0),
      size.height - (known ? 45 : 0),
    );
    final target = args['centerOnPaper'] == true
        ? Size(
            size.width - (known ? 18 : 0),
            size.height - (known ? (args['fill'] == true ? 18 : 72) : 0),
          )
        : area.size;
    final center = args['centerOnPaper'] == true
        ? Offset(size.width / 2, size.height / 2)
        : area.center;
    final side = args['fill'] == true
        ? (target.width > target.height ? target.width : target.height)
        : (target.width < target.height ? target.width : target.height);
    return {
      'paperWidth': size.width,
      'paperHeight': size.height,
      'contentLeft': area.left,
      'contentTop': area.top,
      'contentWidth': area.width,
      'contentHeight': area.height,
      'imageLeft': center.dx - side / 2,
      'imageTop': center.dy - side / 2,
      'imageWidth': side,
      'imageHeight': side,
      'marginsKnown': known,
    };
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  testWidgets(
    'previews and prints selections in the order returned by Photos',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final requests = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'lastPrintLayout') return null;
        if (call.method == 'previewLayout') return plan(call.arguments as Map);
        if (call.method == 'pickPhotos') return paths;
        expect(call.method, 'printPhotos');
        requests.add(Map.of(call.arguments as Map)..remove('requestId'));
        return 'opened';
      });
      await open(tester);
      expect(find.text('选择打印机'), findsNothing);
      await tester.tap(find.text('从手机相册选片'));
      await tester.pumpAndSettle();

      expect(find.text('已选 2 张照片'), findsOneWidget);
      expect(tester.widget<Image>(find.byType(Image).first).fit, BoxFit.fill);
      await tester.tap(find.text('选择打印机'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      const paper = ValueKey('photo-print-paper-size-a4');
      await tester.ensureVisible(find.byKey(paper));
      await tester.tap(find.byKey(paper));
      await tester.pumpAndSettle();
      expect(find.text('5 寸相纸'), findsWidgets);
      expect(find.text('7 寸相纸'), findsWidgets);
      await tester.tap(find.text('6 寸相纸').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-print-orientation')));
      await tester.pumpAndSettle();
      expect(find.text('横向'), findsOneWidget);
      expect(
        tester
            .widget<AspectRatio>(
              find.byKey(const ValueKey('photo-print-preview-1')),
            )
            .aspectRatio,
        1.5,
      );
      await tester.ensureVisible(find.text('铺满纸张'));
      await tester.tap(find.text('铺满纸张'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('photo-print-content-1')),
        findsOneWidget,
      );

      await tester.tap(find.text('选择打印机'));
      await tester.pumpAndSettle();
      expect(requests, [
        {
          'paths': paths,
          'fill': false,
          'paper': 'a4',
          'landscape': false,
          'centerOnPaper': true,
        },
        {
          'paths': paths,
          'fill': true,
          'paper': 'photo6',
          'landscape': true,
          'centerOnPaper': true,
        },
      ]);
      expect(find.textContaining('打印任务已提交'), findsNothing);
      await finish(tester);
    },
  );

  testWidgets('cancellation and a print error preserve the selected photos', (
    tester,
  ) async {
    var picks = 0;
    var prints = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'lastPrintLayout') return null;
      if (call.method == 'previewLayout') return plan(call.arguments as Map);
      if (call.method == 'pickPhotos') {
        return picks++ == 0 ? paths.take(1).toList() : <String>[];
      }
      if (prints++ == 0) return 'cancelled';
      throw PlatformException(code: 'PRINT_UNAVAILABLE', message: '系统打印暂不可用。');
    });
    await open(tester);
    await tester.tap(find.text('从手机相册选片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新选片'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 张照片'), findsOneWidget);

    await tester.tap(find.text('选择打印机'));
    await tester.pumpAndSettle();
    expect(find.textContaining('打印任务已提交'), findsNothing);
    await tester.tap(find.text('选择打印机'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 张照片'), findsOneWidget);
    expect(find.text('系统打印暂不可用。'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('system paper and asymmetric margins update the app preview', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? token;
    var known = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'lastPrintLayout':
          return null;
        case 'pickPhotos':
          return paths.take(1).toList();
        case 'previewLayout':
          return plan(call.arguments as Map, known: known);
        case 'printPhotos':
          token = (call.arguments as Map)['requestId'] as String;
          return 'opened';
      }
      throw StateError(call.method);
    });
    await open(tester);
    await tester.tap(find.text('从手机相册选片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择打印机'));
    await tester.pumpAndSettle();
    Future<void> event(String id) async {
      final done = Completer<void>();
      messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('printLayoutChanged', {
            'requestId': id,
            'layout': {
              'paper': 'photo6',
              'widthMils': 4000,
              'heightMils': 6000,
              'label': '4 × 6 英寸',
            },
          }),
        ),
        (_) => done.complete(),
      );
      await done.future;
      await tester.pumpAndSettle();
    }

    await event('another-page');
    expect(
      find.byKey(const ValueKey('photo-print-paper-size-a4')),
      findsOneWidget,
    );
    known = true;
    await event(token!);
    expect(
      find.byKey(const ValueKey('photo-print-paper-size-photo6')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AspectRatio>(
            find.byKey(const ValueKey('photo-print-preview-0')),
          )
          .aspectRatio,
      2 / 3,
    );
    final clip = find.byKey(const ValueKey('photo-print-content-0'));
    final paper = tester.getRect(
      find.byKey(const ValueKey('photo-print-preview-0')),
    );
    final content = tester.getRect(clip);
    expect((content.left - paper.left) / paper.width, closeTo(9 / 288, .001));
    expect(
      (paper.bottom - content.bottom) / paper.height,
      closeTo(36 / 432, .001),
    );
    expect(find.textContaining('系统返回的纸张与边距'), findsOneWidget);
    final photo = tester.getRect(find.byType(Image).first);
    expect(photo.center.dy, closeTo(paper.center.dy, .01));
    expect(photo.center.dx, closeTo(paper.center.dx, .01));
    await finish(tester);
  });

  testWidgets(
    'centering selection updates preview and the print request on a small screen',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Map? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'lastPrintLayout') {
          return {
            'paper': 'photo6',
            'widthMils': 4000,
            'heightMils': 6000,
            'label': '4 × 6',
          };
        }
        if (call.method == 'pickPhotos') return paths.take(1).toList();
        if (call.method == 'previewLayout') {
          return plan(call.arguments as Map, known: true);
        }
        if (call.method == 'printPhotos') {
          sent = call.arguments as Map;
          return 'opened';
        }
        return null;
      });
      await open(tester);
      await tester.tap(find.text('从手机相册选片'));
      await tester.pumpAndSettle();
      expect(find.text('整张纸居中'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('photo-print-centering-paper')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('可打印区域居中').last);
      await tester.pumpAndSettle();
      final preview = find.byKey(const ValueKey('photo-print-preview-0'));
      await tester.ensureVisible(preview);
      await tester.pumpAndSettle();
      final photo = tester.getRect(find.byType(Image).first);
      final content = tester.getRect(
        find.byKey(const ValueKey('photo-print-content-0')),
      );
      expect(photo.center.dy, closeTo(content.center.dy, .01));
      expect(
        (photo.center.dy - tester.getRect(preview).center.dy).abs(),
        greaterThan(1),
      );
      await tester.tap(find.text('选择打印机'));
      await tester.pumpAndSettle();
      expect(sent?['centerOnPaper'], false);
      expect(tester.takeException(), isNull);
      await finish(tester);
    },
  );

  testWidgets('a stale preview response cannot replace a newer orientation', (
    tester,
  ) async {
    final first = Completer<Map<String, Object>>();
    Map? firstArgs;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'lastPrintLayout') return null;
      if (call.method == 'pickPhotos') return paths.take(1).toList();
      if (call.method == 'previewLayout') {
        if (firstArgs == null) {
          firstArgs = call.arguments as Map;
          return first.future;
        }
        return plan(call.arguments as Map);
      }
      return 'opened';
    });
    await open(tester);
    await tester.tap(find.text('从手机相册选片'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('photo-print-orientation')));
    await tester.pumpAndSettle();
    first.complete(plan(firstArgs!));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AspectRatio>(
            find.byKey(const ValueKey('photo-print-preview-0')),
          )
          .aspectRatio,
      greaterThan(1),
    );
    await finish(tester);
  });

  testWidgets('centering supports large text and dark landscape', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'lastPrintLayout') return null;
      if (call.method == 'pickPhotos') return paths.take(1).toList();
      if (call.method == 'previewLayout') return plan(call.arguments as Map);
      return 'opened';
    });
    for (final size in [
      const Size(375, 812),
      const Size(812, 375),
      const Size(1024, 768),
    ]) {
      tester.view.physicalSize = size;
      await open(
        tester,
        brightness: size.width > size.height
            ? Brightness.dark
            : Brightness.light,
        textScale: 2,
      );
      await tester.tap(find.text('从手机相册选片'));
      await tester.pumpAndSettle();
      final selector = find.byKey(
        const ValueKey('photo-print-centering-paper'),
      );
      await tester.scrollUntilVisible(
        selector,
        80,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(selector).height, greaterThanOrEqualTo(48));
      await tester.tap(selector);
      await tester.pumpAndSettle();
      await tester.tap(find.text('可打印区域居中').last);
      await tester.pumpAndSettle();
      expect(find.text('可打印区域居中'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    }
  });
}
