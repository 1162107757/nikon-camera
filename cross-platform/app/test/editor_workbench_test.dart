import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editor.dart';
import 'package:huevia/retouch_workspace.dart';
import 'package:huevia/split_compare.dart';
import 'package:huevia/theme.dart';

import 'editor_menu_test.dart' show MenuCore;
import 'export_settings_model_test.dart' show ExportFormCore;

class _WorkbenchCore extends MenuCore {
  _WorkbenchCore(super.directory);

  Completer<void>? holdSave;
  Completer<void>? holdLoad;
  Completer<void>? holdPortrait;
  final exportFixture = ExportFormCore();
  bool saving = false;
  bool preparingPortrait = false;
  String? nextSkinData;

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'draft.load' && holdLoad != null) {
      await holdLoad!.future;
    }
    if (operation == 'draft.save' && holdSave != null) {
      saving = true;
      await holdSave!.future;
    }
    if (operation == 'media.retouchDescribe' && holdPortrait != null) {
      preparingPortrait = true;
      await holdPortrait!.future;
    }
    if (operation == 'media.retouchChange' &&
        payload['action'] == 'beforeBody') {
      return super.call('media.retouchDescribe', payload, jobId);
    }
    if (operation == 'media.retouchAnalyze' &&
        ['face', 'skin', 'body'].contains(payload['mode'])) {
      final result = await super.call('media.retouchDescribe', payload, jobId);
      if (payload['mode'] == 'skin' && nextSkinData != null) {
        result['localData'] = nextSkinData;
        result['portrait'] = {
          ...object(result['portrait']),
          'hasSkinMask': true,
          'skinPixels': 400,
        };
      }
      return result;
    }
    if (operation == 'media.info' || operation == 'export.describe') {
      return exportFixture.call(operation, payload, jobId);
    }
    return super.call(operation, payload, jobId);
  }
}

Future<void> _openLightPortraitWorkbench(
  WidgetTester tester,
  Key rollKey,
) async {
  tester.view.physicalSize = const Size(390, 780);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final directory = Directory.systemTemp.createTempSync('workbench-tools-');
  Directory('${directory.path}/previews').createSync();
  final source = File('${directory.path}/portrait.png');
  source.writeAsBytesSync(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP48OHDfwAJdAPQXHvArAAAAABJRU5ErkJggg==',
    ),
  );
  final state = AppState(_WorkbenchCore(directory.path));
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const events = MethodChannel('cc.huevia/events');
  messenger.setMockMethodCallHandler(events, (_) async => null);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    state.dispose();
    tester.binding.imageCache.clear();
    tester.binding.imageCache.clearLiveImages();
    messenger.setMockMethodCallHandler(events, null);
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 8; attempt++) {
        try {
          await directory.delete(recursive: true);
          break;
        } on FileSystemException catch (failure) {
          if (!Platform.isWindows || failure.osError?.errorCode != 32) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
    });
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.light),
      home: EditorPage(
        state: state,
        photo: Photo(source.path, 'portrait.png', {'width': 1, 'height': 1}),
        workbench: EditorWorkbenchChrome(
          controller: EditorWorkbenchController(),
          filmstrip: SizedBox(key: rollKey),
          onEditing: () {},
        ),
      ),
    ),
  );
}

Future<void> _settleWorkbench(WidgetTester tester) async {
  for (var frame = 0; frame < 12; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 45));
  }
}

void main() {
  for (final (index, label) in [
    (7, '色温'),
    (9, '饱和度'),
    (8, '色调'),
    (10, '自然饱和度'),
  ]) {
    testWidgets(
      'Light portrait Workbench accepts physical adjustment gestures for $label',
      (tester) async {
        await _openLightPortraitWorkbench(
          tester,
          const Key('color-test-filmstrip'),
        );
        await _settleWorkbench(tester);
        await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('workbench-adjustment-section-1')),
        );
        await tester.pumpAndSettle();

        final slider = find.byKey(
          ValueKey('workbench-adjustment-slider-$index-true'),
        );
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        if (index == 7) {
          final scroll = Scrollable.of(tester.element(slider)).position;
          final initialOffset = scroll.pixels;
          await tester.dragFrom(tester.getCenter(slider), const Offset(0, -65));
          await tester.pumpAndSettle();
          expect(scroll.pixels, greaterThan(initialOffset));
          expect(tester.widget<Slider>(slider).value, 0);
          await tester.ensureVisible(slider);
          await tester.pumpAndSettle();
        }

        final bounds = tester.getRect(slider);
        final high = Offset(bounds.left + bounds.width * .8, bounds.center.dy);
        await tester.tapAt(high);
        await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 1));
        await tester.pumpAndSettle();
        expect(tester.widget<Slider>(slider).value, greaterThan(0));

        final finger = await tester.startGesture(high);
        const frame = Duration(milliseconds: 16);
        await finger.moveBy(Offset(-bounds.width * .28, 0), timeStamp: frame);
        await tester.pump(frame);
        await finger.moveBy(
          Offset(-bounds.width * .27, 0),
          timeStamp: frame * 2,
        );
        await tester.pump(frame);
        expect(tester.widget<Slider>(slider).value, lessThan(0));
        await finger.up(timeStamp: frame * 3);
        await tester.pumpAndSettle();

        await tester.tapAt(high);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(high);
        await tester.pumpAndSettle();
        expect(tester.widget<Slider>(slider).value, 0);
        if (index == 7) {
          final value = find.byKey(
            const ValueKey('workbench-adjustment-value-7'),
          );
          await tester.ensureVisible(value);
          await tester.pumpAndSettle();
          final button = tester.getRect(value);
          expect(button.width, greaterThanOrEqualTo(48));
          expect(button.height, greaterThanOrEqualTo(36));
          final chip = find.descendant(of: value, matching: find.byType(Ink));
          final side = Offset(button.left + 4, button.center.dy);
          expect(tester.getRect(chip).contains(side), isFalse);
          await tester.tapAt(side);
          await tester.pumpAndSettle();
          final dialog = find.byType(AlertDialog);
          expect(
            find.descendant(of: dialog, matching: find.byType(TextField)),
            findsOneWidget,
          );
          await tester.tap(
            find.descendant(of: dialog, matching: find.text('取消')),
          );
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Workbench more portrait tools expand inline and focused tools survive rotation',
    (tester) async {
      const rollKey = Key('portrait-entry-test-filmstrip');
      await _openLightPortraitWorkbench(tester, rollKey);
      Future<void> settle() => _settleWorkbench(tester);

      await settle();
      await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
      await tester.pumpAndSettle();
      final exposure = find.byKey(
        const ValueKey('workbench-adjustment-slider-1-true'),
      );
      await tester.ensureVisible(exposure);
      await tester.pumpAndSettle();
      final track = tester.getRect(exposure);
      final point = Offset(track.left + track.width * .75, track.center.dy);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final tappedValue = tester.widget<Slider>(exposure).value;
      expect(tappedValue, greaterThan(0));

      await tester.dragFrom(point, Offset(-track.width * .4, 0));
      await tester.pumpAndSettle();
      final draggedValue = tester.widget<Slider>(exposure).value;
      expect(draggedValue, lessThan(0));

      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(exposure).value, 0);

      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(exposure).value, draggedValue);

      await tester.tap(find.byKey(const ValueKey('workbench-mode-8')));
      await settle();
      final nested = find.byKey(const Key('workbench-portrait-advanced'));
      final back = find.byKey(const Key('workbench-portrait-tool-back'));
      final roll = find.byKey(rollKey);
      final viewer = find.byKey(const Key('workbench-viewer'));
      Future<void> openEntry(String label, String title, Finder control) async {
        final button = find.text(label);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await settle();
        expect(nested, findsOneWidget);
        expect(Theme.of(tester.element(nested)).brightness, Brightness.light);
        expect(find.text(title), findsOneWidget);
        expect(control, findsOneWidget);
        expect(roll, findsOneWidget);
        expect(viewer, findsOneWidget);
      }

      Future<void> backToPortrait() async {
        await tester.tap(back);
        await settle();
        expect(nested, findsNothing);
        expect(
          find.byKey(const Key('workbench-portrait-scroll')),
          findsOneWidget,
        );
      }

      final more = find.byKey(
        const PageStorageKey('workbench-portrait-details-更多人像工具'),
      );
      final moreTitle = find.text('更多人像工具');
      Finder moreControl(String label) =>
          find.descendant(of: more, matching: find.text(label));
      Future<void> toggleMore() async {
        await tester.ensureVisible(moreTitle);
        await tester.tap(moreTitle);
        await settle();
        expect(nested, findsNothing);
        expect(
          find.byKey(const Key('workbench-portrait-scroll')),
          findsOneWidget,
        );
        expect(roll, findsOneWidget);
        expect(viewer, findsOneWidget);
      }

      expect(tester.widget<ExpansionTile>(more).title, isA<Text>());
      expect(moreControl('眼部与牙齿'), findsNothing);
      await toggleMore();
      for (final label in [
        '肤色与细节',
        '眼部与牙齿',
        '补光方向',
        '人脸管理',
        '人脸选区',
        '手动祛痘',
        '自然精修',
        '涂抹局部范围',
        '修补',
        '重置人像精修',
      ]) {
        expect(moreControl(label), findsOneWidget);
      }
      final pointMode = moreControl('开启点按模式');
      await tester.ensureVisible(pointMode);
      await tester.tap(pointMode);
      await settle();
      expect(nested, findsNothing);
      expect(moreControl('退出点按模式'), findsOneWidget);
      expect(
        find.descendant(
          of: more,
          matching: find.byKey(
            const ValueKey('workbench-portrait-heal-history'),
          ),
        ),
        findsOneWidget,
      );
      await toggleMore();
      expect(moreControl('眼部与牙齿'), findsNothing);
      await toggleMore();
      expect(moreControl('开启点按模式'), findsOneWidget);
      expect(moreControl('退出点按模式'), findsNothing);
      await toggleMore();

      await openEntry('手动添加人脸', '手动添加人脸', find.text('取消手动添加'));
      await backToPortrait();
      await openEntry(
        '点按祛痘',
        '点按祛痘',
        find.byKey(const ValueKey('workbench-portrait-heal-history')),
      );
      await backToPortrait();
      await tester.tap(find.byKey(const ValueKey('workbench-portrait-tab-2')));
      await settle();
      await openEntry(
        '手动调整范围',
        '塑形范围',
        find.byKey(const ValueKey('body-box-0')),
      );
      tester.view.physicalSize = const Size(844, 390);
      await settle();
      expect(nested, findsOneWidget);
      expect(
        tester.getRect(nested).left,
        closeTo(tester.getRect(viewer).right, 1),
      );
      expect(
        tester.getRect(roll).right,
        closeTo(tester.getRect(viewer).left, 1),
      );
      await backToPortrait();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Selected filmstrip photo stays visible until its edit decodes', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('workbench-frames-');
    Directory('${directory.path}/previews').createSync();
    final core = _WorkbenchCore(directory.path)..holdLoad = Completer<void>();
    final state = AppState(core);
    final controller = EditorWorkbenchController();
    final cache = tester.binding.imageCache;
    final channel = const MethodChannel('cc.huevia/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      state.dispose();
      cache.clear();
      cache.clearLiveImages();
      messenger.setMockMethodCallHandler(channel, null);
      await tester.runAsync(() => directory.delete(recursive: true));
    });
    ImageInfo pixels() {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xffeeeeee), BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(1, 1);
      picture.dispose();
      return ImageInfo(image: image);
    }

    Future<void> select(String name, Future<ImageProvider?> firstFrame) =>
        tester.pumpWidget(
          MaterialApp(
            home: EditorPage(
              key: ValueKey(name),
              state: state,
              photo: Photo('${directory.path}/$name', name, {'raw': true}),
              workbench: EditorWorkbenchChrome(
                controller: controller,
                filmstrip: const SizedBox(height: 50),
                onEditing: () {},
                initialPreview: firstFrame,
              ),
            ),
          ),
        );
    final previous = Completer<ImageProvider?>();
    final selected = Completer<ImageProvider?>();
    final previousImage = FileImage(File('${directory.path}/first-thumb.jpg'));
    final selectedImage = FileImage(File('${directory.path}/second-thumb.jpg'));
    cache.putIfAbsent(
      selectedImage,
      () => OneFrameImageStreamCompleter(Future.value(pixels())),
    );
    final nativeFrame = Completer<ImageInfo>();
    final fullFile = File('${directory.path}/previews/menu-1.png');
    cache.putIfAbsent(
      FileImage(fullFile),
      () => OneFrameImageStreamCompleter(nativeFrame.future),
    );
    final firstFrame = find.byKey(const Key('workbench-photo-first-frame'));
    await select('first.nef', previous.future);
    await select('second.nef', selected.future);
    selected.complete(selectedImage);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Image>(firstFrame).image, selectedImage);
    previous.complete(previousImage);
    await tester.pump();
    expect(tester.widget<Image>(firstFrame).image, selectedImage);
    expect(core.calls.where((entry) => entry.$1 == 'media.preview'), isEmpty);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('workbench-overlay-export')),
          )
          .onPressed,
      isNull,
    );

    core.holdLoad!.complete();
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(find.byType(SplitCompare), findsOneWidget);
    expect(tester.widget<Image>(firstFrame).image, selectedImage);
    nativeFrame.complete(pixels());
    await tester.pump();
    await tester.pump();
    expect(firstFrame, findsNothing);
    expect(
      tester.widget<SplitCompare>(find.byType(SplitCompare)).effect,
      fullFile.path,
    );
    expect(tester.takeException(), isNull);
  });

  for (final (size, scale) in [
    (const Size(1000, 650), 1.0),
    (const Size(935, 425), 1.0),
    (const Size(375, 760), 1.6),
  ]) {
    testWidgets('Workbench keeps the real editor and filmstrip at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const channel = MethodChannel('cc.huevia/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final directory = Directory.systemTemp.createTempSync(
        'huevia-workbench-editor-',
      );
      final source = File('${directory.path}/photo.png');
      Directory('${directory.path}/previews').createSync();
      source.writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP48OHDfwAJdAPQXHvArAAAAABJRU5ErkJggg==',
        ),
      );
      final core = _WorkbenchCore(directory.path);
      final state = AppState(core);
      final controller = EditorWorkbenchController();
      var editing = false;
      const strip = Key('test-workbench-filmstrip');
      const projectName = '南方街景摄影工作坊 · 夜间人像与环境光第二次联合拍摄';
      addTearDown(() async {
        if (core.holdSave case final gate? when !gate.isCompleted) {
          gate.complete();
        }
        if (core.holdPortrait case final gate? when !gate.isCompleted) {
          gate.complete();
        }
        await tester.pumpWidget(const SizedBox());
        state.dispose();
        tester.binding.imageCache.clear();
        tester.binding.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          try {
            await directory.delete(recursive: true);
          } on FileSystemException catch (failure) {
            if (!Platform.isWindows || failure.osError?.errorCode != 32) {
              rethrow;
            }
          }
        });
      });
      Future<void> showEditor(File file) => tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: EditorPage(
            key: ValueKey(file.path),
            state: state,
            photo: Photo(file.path, 'photo.png', const {}),
            workbench: EditorWorkbenchChrome(
              controller: controller,
              projectName: projectName,
              filmstrip: const SizedBox(
                key: strip,
                height: 80,
                child: Text('正在接收'),
              ),
              onEditing: () => editing = true,
            ),
          ),
        ),
      );
      await showEditor(source);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SplitCompare), findsOneWidget);
      expect(find.byKey(strip), findsOneWidget);
      expect(find.text('正在接收'), findsOneWidget);
      final back = find.byKey(const Key('workbench-overlay-back'));
      final export = find.byKey(const Key('workbench-overlay-export'));
      final title = find.text(projectName);
      expect(back, findsOneWidget);
      expect(export, findsOneWidget);
      expect(find.byTooltip('返回项目列表'), findsOneWidget);
      expect(tester.widget<Text>(title).maxLines, 1);
      expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
      final exportRect = tester.getRect(export);
      expect(export.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(title).left,
        greaterThanOrEqualTo(tester.getRect(back).right),
      );
      expect(find.text('联机工作台'), findsNothing);
      final viewer = find.byKey(const Key('workbench-viewer'));
      final imageArea = tester.getRect(viewer);
      final filmstripArea = tester.getRect(find.byKey(strip));
      expect(tester.getRect(back).bottom, lessThanOrEqualTo(imageArea.top));
      expect(exportRect.top, greaterThanOrEqualTo(imageArea.bottom));
      if (size.width > size.height) {
        expect(filmstripArea.right, lessThanOrEqualTo(imageArea.left));
      } else {
        expect(filmstripArea.top, greaterThanOrEqualTo(imageArea.bottom));
      }
      expect(find.text('快门'), findsNothing);
      expect(find.byKey(const ValueKey('legacy-filter-dock')), findsNothing);
      expect(
        find.byKey(const Key('workbench-adjustment-scroll')),
        findsNothing,
      );

      if (size.width > size.height) {
        final transform = tester
            .widget<InteractiveViewer>(
              find.descendant(
                of: find.byType(SplitCompare),
                matching: find.byType(InteractiveViewer),
              ),
            )
            .transformationController!;
        expect(transform.value, Matrix4.identity());

        tester.view.physicalSize = Size(size.width, 420);
        await tester.pumpAndSettle();
        expect(transform.value, Matrix4.identity());

        transform.value = Matrix4.diagonal3Values(2, 2, 1);
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));

        transform.value = Matrix4.identity();
        tester.view.physicalSize = Size(size.width, 420);
        await tester.pumpAndSettle();
        expect(transform.value, Matrix4.identity());
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
      await tester.pumpAndSettle();
      final controls = find.byKey(const Key('workbench-adjustment-scroll'));
      expect(controls, findsOneWidget);
      expect(find.byType(Slider).evaluate().length, greaterThan(1));
      final exposure = tester.widget<Slider>(
        find.byKey(const ValueKey('workbench-adjustment-slider-1-true')),
      );
      exposure.onChangeStart!(exposure.value);
      exposure.onChanged!(21);
      expect(editing, isTrue);
      expect(
        await controller.beforeSwitch(),
        false,
        reason: 'Slider is active',
      );
      exposure.onChangeEnd!(21);
      await tester.pumpAndSettle();

      core.holdSave = Completer<void>();
      var switched = false;
      final pending = controller.beforeSwitch().then((allowed) {
        switched = allowed;
        return allowed;
      });
      await tester.pump();
      expect(core.saving, isTrue);
      expect(switched, isFalse);
      core.holdSave!.complete();
      expect(await pending, isTrue);
      expect(core.draft['values'][1], 21);
      expect(
        core.calls.lastWhere((call) => call.$1 == 'draft.save').$2['path'],
        source.path,
      );

      final stripBefore = tester.getRect(find.byKey(strip));
      final photoBefore = tester.getRect(
        find.byKey(const Key('editor-photo-viewport')),
      );
      final scroll = find.descendant(
        of: controls,
        matching: find.byType(Scrollable),
      );
      await tester.tap(
        find.byKey(const ValueKey('workbench-adjustment-section-2')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workbench-adjustment-slider-1-true')),
        findsNothing,
      );
      await tester.drag(scroll, const Offset(0, -90));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(strip)), stripBefore);
      expect(
        tester.getRect(find.byKey(const Key('editor-photo-viewport'))),
        photoBefore,
      );
      expect(
        find.byKey(const ValueKey('workbench-mode-8')).hitTestable(),
        findsOneWidget,
      );

      await tester.pumpAndSettle();
      final portrait = find.byKey(const ValueKey('workbench-mode-8'));
      final retouch = find.byType(RetouchWorkspace);
      final portraitScroll = find.byKey(const Key('workbench-portrait-scroll'));
      Future<void> waitForPortrait() async {
        for (var attempt = 0; attempt < 80; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 40));
          if (portraitScroll.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(export).onPressed != null) {
            return;
          }
        }
        fail('The portrait preview did not finish loading.');
      }

      core.holdPortrait = Completer<void>();
      await tester.tap(portrait);
      for (
        var attempt = 0;
        attempt < 10 && !core.preparingPortrait;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(core.preparingPortrait, isTrue);
      expect(
        await controller.beforeSwitch(),
        isFalse,
        reason: 'Portrait analysis has not completed',
      );
      core.holdPortrait!.complete();
      core.holdPortrait = null;
      await waitForPortrait();

      for (final (group, title) in [(1, '皮肤调整'), (2, '身体塑形'), (0, '面部调整')]) {
        await tester.tap(find.byKey(ValueKey('workbench-portrait-tab-$group')));
        await waitForPortrait();
        expect(retouch, findsOneWidget);
        expect(portraitScroll, findsOneWidget);
        expect(find.text(title), findsOneWidget);
        expect(find.byKey(strip), findsOneWidget);
        expect(tester.widget<FilledButton>(export).onPressed, isNotNull);
        expect(
          tester.getRect(export).top,
          greaterThanOrEqualTo(tester.getRect(viewer).bottom),
        );
        if (size.width > size.height) {
          expect(tester.getRect(find.byKey(strip)), stripBefore);
        }
      }

      await tester.tap(find.byKey(const ValueKey('workbench-mode-0')));
      await tester.pumpAndSettle();
      expect(retouch, findsNothing);
      expect(
        find.byKey(const ValueKey('filter-open-comparison')),
        findsOneWidget,
      );

      await tester.tap(portrait);
      await waitForPortrait();
      await tester.tap(find.byKey(const ValueKey('workbench-mode-1')));
      await tester.pumpAndSettle();
      expect(retouch, findsNothing);
      expect(controls, findsOneWidget);

      await tester.tap(portrait);
      await waitForPortrait();
      await tester.tap(find.byKey(const ValueKey('workbench-portrait-tab-1')));
      await waitForPortrait();
      const newSkinData = 'latest-skin-adjustments';
      core.nextSkinData = newSkinData;
      await tester.tap(find.text('分析皮肤'));
      await waitForPortrait();
      expect(core.draft['localData'], isNot(newSkinData));
      await tester.tap(export);
      await tester.pumpAndSettle();
      expect(find.text('导出照片'), findsOneWidget);
      final exportedRecipe = core.exportFixture.calls
          .firstWhere((call) => call.$1 == 'export.describe')
          .$2['recipe'];
      expect(object(exportedRecipe)['localData'], newSkinData);
      await tester.tap(find.byTooltip('取消导出，返回照片'));
      await tester.pumpAndSettle();

      await tester.tap(portrait);
      await waitForPortrait();
      expect(retouch, findsOneWidget);
      expect(await controller.beforeSwitch(), isTrue);
      await tester.pumpAndSettle();
      expect(retouch, findsNothing);
      if (size.width > size.height) {
        final nextPhoto = source.copySync('${directory.path}/next.png');
        await showEditor(nextPhoto);
        await waitForPortrait();
        expect(
          tester.widget<EditorPage>(find.byType(EditorPage)).photo.path,
          nextPhoto.path,
        );
        expect(find.text('皮肤调整'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
