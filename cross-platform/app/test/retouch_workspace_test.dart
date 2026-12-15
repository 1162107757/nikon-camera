import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/retouch_workspace.dart';
import 'package:huevia/retouch_original_controls.dart';
import 'package:huevia/retouch_detail_preview.dart';
import 'package:huevia/retouch_brush_preview.dart';
import 'package:huevia/theme.dart';

class PortraitMenuCore extends HueviaCore {
  PortraitMenuCore(String directory) {
    root = directory;
    snapshots['start'] = {
      'localData': 'start',
      'sha256': 'start',
      'patchCount': 1,
      'tones': [
        {'id': 0, 'name': '原肤', 'color': 0},
        {'id': 1, 'name': '自然米色', 'color': 0xe1bfa5},
      ],
      'portrait': {
        'tonePerFace': false,
        'hasSkinMask': true,
        'skinPixels': 100,
        'faces': [
          {
            'cx': .5,
            'cy': .5,
            'rx': .25,
            'ry': .3,
            'enabled': true,
            'toneId': 0,
            'toneRgb': 0,
            'toneAmount': 0,
            'brightness': 0,
            'smoothing': 0,
            'warmth': 0,
            'texture': 0,
            'redness': 0,
            'light': 0,
            'shadows': 0,
          },
        ],
        'skin': {'toneId': 0, 'toneRgb': 0, 'toneAmount': 0, 'smoothing': 0},
        'body': [
          {'left': .25, 'top': .25, 'right': .75, 'bottom': .90, 'amount': 0},
          {'left': .30, 'top': .50, 'right': .70, 'bottom': .94, 'amount': 0},
          {'left': .23, 'top': .48, 'right': .77, 'bottom': .90, 'amount': 0},
        ],
        'hasBodyMask': false,
        'protection': 0,
        'singleLeg': false,
        'heals': [
          {'tx': .2, 'ty': .3},
          {'tx': .6, 'ty': .7},
        ],
      },
    };
  }
  final Map<String, Json> snapshots = {};
  final List<(String, Json)> calls = [];
  final List<Json> cards = [];
  final gates = <String, Completer<void>>{};
  final cancelledJobs = <String>[];
  final blockedJobs = <String>[];
  final previewPaths = <String>{};
  final previewLocalData = <String, String>{};
  int serial = 0, previewSerial = 0;
  String? failAnalyze;
  String regionId = '';
  bool beforeBodyCopies = false;
  @override
  Future<void> cancel(String jobId) async {
    cancelledJobs.add(jobId);
  }

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    calls.add((operation, object(jsonDecode(jsonEncode(payload)))));
    final gate = gates.remove('$operation/${payload['mode'] ?? ''}');
    if (gate != null) {
      if (jobId != null) blockedJobs.add(jobId);
      await gate.future;
    }
    if (operation == 'toneCards.list') return {'cards': cards};
    if (operation == 'toneCards.save') {
      cards.add({
        'id': 'card-${cards.length}',
        'name': payload['name'],
        'rgb': payload['rgb'],
      });
      return {'cards': cards};
    }
    if (operation == 'toneCards.remove') {
      cards.removeWhere((row) => row['id'] == payload['id']);
      return {'cards': cards};
    }
    if (operation == 'media.reviewPreview' ||
        operation == 'media.localPreview') {
      final target = '$root/previews/frame-${previewSerial++}.png';
      await File('$root/previews/portrait.png').copy(target);
      previewPaths.add(target);
      previewLocalData[target] =
          object(payload['recipe'])['localData'] as String;
      return {'path': target, 'width': 8, 'height': 8};
    }
    if (operation == 'media.retouchDescribe') {
      return {
        ...(snapshots[payload['localData']] ?? snapshots['start']!),
        'regionId': regionId,
      };
    }
    if (operation == 'media.retouchAnalyze') {
      final mode = payload['mode'];
      if (mode == failAnalyze) throw const AppFailure('分析未完成测试');
      if (mode == 'overlay') {
        return {'regionId': regionId, 'selectionOverlay': null};
      }
      if (mode == 'hitFace') return {'regionId': regionId, 'hitFace': 1};
      final next = object(
        jsonDecode(jsonEncode(snapshots[payload['localData']]!)),
      );
      final portrait = next['portrait'] as Json;
      if (mode == 'skin') portrait['hasSkinMask'] = true;
      if (mode == 'face' && (portrait['faces'] as List).isEmpty) {
        portrait['faces'] = [
          {'cx': .8, 'cy': .5, 'rx': .1, 'ry': .15, 'enabled': true},
        ];
      }
      if (mode == 'body') {
        portrait['hasBodyMask'] = true;
        portrait['protection'] = payload['protection'];
        next['people'] = [
          {'left': .1, 'right': .4},
          {'left': .6, 'right': .9},
        ];
        if (payload['locate'] == true) {
          (portrait['body'] as List)[0] = {
            'left': .1,
            'top': .2,
            'right': .6,
            'bottom': .9,
            'amount': 0,
          };
        }
      }
      next['regionId'] = regionId;
      next['localData'] = next['sha256'] = 'edit-${serial++}';
      snapshots[next['localData'] as String] = next;
      return next;
    }
    if (operation == 'media.retouchPatch' || operation == 'media.retouchHeal') {
      final next = object(
        jsonDecode(jsonEncode(snapshots[payload['localData']]!)),
      );
      if (operation == 'media.retouchPatch') {
        next['patchCount'] = (next['patchCount'] as int? ?? 0) + 1;
      } else {
        (object(next['portrait'])['heals'] as List).add({
          'sx': .1,
          'sy': .1,
          'tx': payload['x'],
          'ty': payload['y'],
          'radius': payload['radius'],
          'feather': .65,
          'enabled': true,
        });
      }
      next['regionId'] = regionId;
      next['localData'] = next['sha256'] = 'edit-${serial++}';
      snapshots[next['localData'] as String] = next;
      return next;
    }
    if (operation == 'media.retouchChange') {
      if (payload['action'] == 'beforeBody') {
        if (!beforeBodyCopies) {
          return {...snapshots[payload['localData']]!, 'regionId': regionId};
        }
        final view = object(
          jsonDecode(jsonEncode(snapshots[payload['localData']]!)),
        );
        for (final area in (object(view['portrait'])['body'] as List)) {
          (area as Json)['amount'] = 0;
        }
        view['localData'] = 'view-${serial++}';
        view['regionId'] = regionId;
        snapshots[view['localData'] as String] = view;
        return view;
      }
      final next = object(
        jsonDecode(jsonEncode(snapshots[payload['localData']]!)),
      );
      final portrait = next['portrait'] as Json;
      final faces = portrait['faces'] as List;
      final value = object(payload['value'] ?? {});
      switch (payload['action']) {
        case 'removePatch':
          next['patchCount'] = (next['patchCount'] as int) - 1;
        case 'removeHeal':
          (portrait['heals'] as List).removeAt(payload['index'] as int);
        case 'face':
          (faces[payload['index'] as int] as Json).addAll(value);
        case 'body':
          final tool = value['tool'] as int? ?? 0;
          final body = (portrait['body'] as List)[tool] as Json;
          for (final key in ['left', 'top', 'right', 'bottom', 'amount']) {
            if (value.containsKey(key)) body[key] = value[key];
          }
          for (final key in ['protection', 'singleLeg']) {
            if (value.containsKey(key)) portrait[key] = value[key];
          }
        case 'faceStroke':
          final face = faces[payload['index'] as int] as Json;
          face['strokeCount'] = (face['strokeCount'] as int? ?? 0) + 1;
        case 'removeFace':
          faces.removeAt(payload['index'] as int);
        case 'toneScope':
          portrait['tonePerFace'] = value['perFace'];
        case 'skin':
          final skin = portrait['skin'] as Json;
          skin.addAll(value);
          if (value.containsKey('toneRgb')) skin['toneId'] = 10;
        case 'skinSelection':
          portrait['skinSelection'] = {
            ...object(portrait['skinSelection'] ?? {}),
            ...value,
          };
        case 'toneBalance':
          portrait['toneBalance'] = {
            ...value,
            'faceIndex': payload['index'],
            'faceAnchor': [.5, .5],
            'neckAnchor': [.5, .72],
            'handAnchor': value['hand'],
          };
        case 'clearPortrait':
          portrait['faces'] = [];
          portrait['heals'] = [];
          portrait['skin'] = {'toneId': 0, 'toneRgb': 0, 'toneAmount': 0};
      }
      next['regionId'] = regionId;
      next['localData'] = next['sha256'] = 'edit-${serial++}';
      snapshots[next['localData'] as String] = next;
      return next;
    }
    throw AppFailure(operation);
  }
}

class PortraitRouteReceipt {
  int completed = 0;
  Json? result;
}

/// Native preview files and FileImage decoding finish outside the fake clock.
/// Wait for those actual boundaries, while allowing deliberately held native
/// jobs and user-facing modal transactions to stay pending for cancellation tests.
Future<void> settleRetouchFixture(
  WidgetTester tester,
  PortraitMenuCore core,
) async {
  bool waitingForPreview() {
    final cache = tester.binding.imageCache;
    if (core.previewPaths.any(
      (path) => cache.statusForKey(FileImage(File(path))).pending,
    )) {
      return true;
    }
    for (final element in find.byType(RetouchWorkspace).evaluate()) {
      final dynamic editor = tester.state(find.byWidget(element.widget));
      if ((ModalRoute.of(element)?.isCurrent == false &&
              editor.scalarStart == null) ||
          editor.current != true ||
          editor.stopped == true ||
          editor.error != null) {
        continue;
      }
      if (editor.busy == true && !core.blockedJobs.contains(editor.job)) {
        return true;
      }
    }
    return false;
  }

  var idleTurns = 0;
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (waitingForPreview()) {
      idleTurns = 0;
      continue;
    }
    if (++idleTurns < 2) continue;
    await tester.pumpAndSettle();
    if (!waitingForPreview()) return;
    idleTurns = 0;
  }
  fail(
    'The native preview or real image decoding did not become ready within the bounded IO turns.',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PortraitMenuCore core;
  late AppState state;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('huevia-portrait-menu-');
    Directory('${directory.path}/previews').createSync();
    File('${directory.path}/previews/portrait.png').writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR4nGMQWm3yHx9mGBkKAKq5fAFPbl0bAAAAAElFTkSuQmCC',
      ),
    );
    core = PortraitMenuCore(directory.path);
    state = AppState(core)
      ..session = {
        'user': {'id': 'alice'},
      };
  });
  tearDown(() async {
    state.dispose();
    for (var attempt = 0; ; attempt++) {
      try {
        await directory.delete(recursive: true);
        break;
      } on FileSystemException catch (error) {
        if (error.osError?.errorCode != 32 || attempt >= 30) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
  });
  Future<void> settle(WidgetTester tester) =>
      settleRetouchFixture(tester, core);

  Future<void> open(
    WidgetTester tester, {
    bool Function()? current,
    bool enterFace = true,
    String? regionId,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.dark),
        home: RetouchWorkspace(
          state: state,
          photo: Photo('${directory.path}/original.jpg', '人像样片', const {}),
          owner: 'alice',
          regionId: regionId,
          regionName: regionId == null ? null : '人物局部',
          recipe: Recipe().data,
          isCurrent: current ?? () => true,
        ),
      ),
    );
    await settle(tester);
    if (enterFace) {
      await tester.tap(find.text('面部'));
      await settle(tester);
    }
  }

  Future<void> skinPage(WidgetTester tester) async {
    await tester.tap(find.byTooltip('返回人像工具'));
    await settle(tester);
    await tester.tap(find.text('皮肤'));
    await settle(tester);
  }

  Future<void> more(WidgetTester tester, String label) async {
    await tester.tap(
      find.bySemanticsLabel('更多人像操作').evaluate().isNotEmpty
          ? find.bySemanticsLabel('更多人像操作')
          : find.bySemanticsLabel('更多肤色选项'),
    );
    await settle(tester);
    await tester.tap(find.text(label));
    await settle(tester);
  }

  List<Json> changes(String action) => core.calls
      .where((c) => c.$1 == 'media.retouchChange' && c.$2['action'] == action)
      .map((c) => c.$2)
      .toList();

  String portraitWorkspaceLocal(WidgetTester tester) {
    final dynamic editor = tester.state(find.byType(RetouchWorkspace));
    return editor.data['localData'] as String;
  }

  testWidgets(
    'Skin mask brush sends source coordinates and Back restores the entry',
    (tester) async {
      await open(tester, enterFace: false);
      await tester.tap(find.text('皮肤'));
      await settle(tester);
      final before = portraitWorkspaceLocal(tester);
      await tester.ensureVisible(find.text('皮肤选区'));
      await tester.tap(find.text('皮肤选区'));
      await settle(tester);
      await tester.tap(find.text('边缘'));
      await settle(tester);
      expect(
        core.calls.any(
          (call) =>
              call.$1 == 'media.retouchAnalyze' &&
              call.$2['mode'] == 'overlay' &&
              call.$2['appearance'] == 'edge' &&
              call.$2['global'] == true,
        ),
        isTrue,
      );
      await tester.tap(find.text('补选'));
      await settle(tester);
      final photo = find.bySemanticsLabel('待编辑照片：人像样片');
      final center = tester.getCenter(photo);
      await tester.dragFrom(center, const Offset(18, 12));
      await settle(tester);
      final value = object(changes('skinSelection').last['value']);
      expect(value['erase'], false);
      expect(value['width'], 8);
      expect(value['height'], 8);
      final points = value['points'] as List;
      expect(points.length, greaterThanOrEqualTo(4));
      expect(points.every((p) => p is num && p >= 0 && p <= 1), isTrue);
      expect(portraitWorkspaceLocal(tester), isNot(before));
      await tester.tap(find.byKey(const Key('portrait-skin-tool-back')));
      await settle(tester);
      expect(portraitWorkspaceLocal(tester), before);
      expect(find.byKey(const Key('portrait-skin-tool-apply')), findsNothing);
      expect(core.calls.where((call) => call.$1 == 'draft.save'), isEmpty);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'Portrait balance samples the selected hand and applies as one edit',
    (tester) async {
      await open(tester, enterFace: false);
      await tester.tap(find.text('皮肤'));
      await settle(tester);
      final before = portraitWorkspaceLocal(tester);
      await tester.ensureVisible(find.text('肤色统一'));
      await tester.tap(find.text('肤色统一'));
      await settle(tester);
      final automatic = changes('toneBalance').last;
      expect(automatic['index'], 0);
      expect(object(automatic['value'])['targets'], ['neck']);
      expect(object(automatic['value'])['useFaceReference'], true);
      await tester.ensureVisible(find.text('手部').first);
      await tester.tap(find.widgetWithText(TextButton, '手部'));
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('待编辑照片：人像样片'));
      await settle(tester);
      final touched = object(changes('toneBalance').last['value']);
      expect(touched['targets'], ['neck', 'hand']);
      final hand = touched['hand'] as List;
      expect(hand[0] as double, closeTo(.5, .08));
      expect(hand[1] as double, closeTo(.5, .08));
      await tester.tap(find.byKey(const Key('portrait-skin-tool-apply')));
      await settle(tester);
      expect(portraitWorkspaceLocal(tester), isNot(before));
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      expect(portraitWorkspaceLocal(tester), before);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'Original portrait menu changes face enabled state and deletes only the selected face',
    (tester) async {
      await open(tester);
      await more(tester, '停用此人脸');
      expect(changes('face').single['value'], {'enabled': false});
      await more(tester, '启用此人脸');
      expect(changes('face').last['value'], {'enabled': true});
      await more(tester, '删除此人脸');
      expect(changes('removeFace').single['index'], 0);
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Healing history and last-heal undo target heals and preserve independent patches',
    (tester) async {
      await open(tester);
      await more(tester, '逐处撤销祛痘');
      await tester.tap(find.textContaining('撤销第 1 处'));
      await settle(tester);
      expect(changes('removeHeal').single['index'], 0);
      await more(tester, '撤回上一处祛痘');
      expect(changes('removeHeal').last['index'], 0);
      expect(changes('removePatch'), isEmpty);
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      await more(tester, '逐处撤销祛痘');
      expect(find.textContaining('撤销第 1 处'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Tone scope is explicit, propagated on subsequent commands and restored by undo',
    (tester) async {
      await open(tester);
      await skinPage(tester);
      await more(tester, '逐人肤色调节（高级）');
      expect(changes('toneScope').single['value'], {'perFace': true});
      expect(changes('toneScope').single['tonePerFace'], false);
      await more(tester, '全图肤色调节');
      expect(changes('toneScope').last['tonePerFace'], true);
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      await tester.tap(
        find.bySemanticsLabel('更多人像操作').evaluate().isNotEmpty
            ? find.bySemanticsLabel('更多人像操作')
            : find.bySemanticsLabel('更多肤色选项'),
      );
      await settle(tester);
      expect(find.text('全图肤色调节'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Reset requires confirmation and stays tentative with undo available',
    (tester) async {
      await open(tester);
      await more(tester, '重置人像精修');
      await tester.tap(
        find.descendant(of: find.byType(Dialog), matching: find.text('取消')),
      );
      await settle(tester);
      expect(changes('clearPortrait'), isEmpty);
      await more(tester, '重置人像精修');
      await tester.tap(find.text('重置'));
      await settle(tester);
      expect(changes('clearPortrait'), hasLength(1));
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      await more(tester, '停用此人脸');
      expect(changes('face').single['index'], 0);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Photo color picking installs actual neutral bitmap RGB and keeps the skin palette open',
    (tester) async {
      await open(tester);
      await skinPage(tester);
      await tester.ensureVisible(find.text('自定义'));
      await settle(tester);
      await tester.tap(find.text('自定义'));
      await settle(tester);
      await tester.ensureVisible(find.text('照片取色'));
      await settle(tester);
      await tester.tap(find.text('照片取色'));
      await settle(tester);
      expect(find.text('点按照片取色'), findsOneWidget);
      expect(find.text('自定义肤色'), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(find.bySemanticsLabel('待编辑照片：人像样片'));
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await settle(tester);
      expect(changes('clearPortrait'), hasLength(1));
      expect(find.text('自定义肤色'), findsNothing);
      expect(object(changes('skin').last['value'])['toneRgb'], 0x12ab34);
      expect(find.text('使用此色'), findsNothing);
      expect(find.text('继续选色'), findsNothing);
      expect(find.text('自定义'), findsOneWidget);
      expect(find.text('自然米色'), findsOneWidget);
      final apply = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '应用'),
      );
      expect(apply.onPressed, isNotNull);
      await tester.tap(find.text('自然米色'));
      await settle(tester);
      expect(object(changes('skin').last['value'])['toneId'], 1);
      expect(find.text('自然米色'), findsOneWidget);
      expect(find.text('使用此色'), findsNothing);
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      final dynamic workspace =
          (find.byType(RetouchWorkspace).evaluate().single as StatefulElement)
              .state;
      expect(workspace.data['localData'], 'start');
      expect(core.previewLocalData[workspace.frame['path']], 'start');
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Account change closes private editing scope and prevents an old menu from mutating',
    (tester) async {
      await open(tester);
      await tester.tap(
        find.bySemanticsLabel('更多人像操作').evaluate().isNotEmpty
            ? find.bySemanticsLabel('更多人像操作')
            : find.bySemanticsLabel('更多肤色选项'),
      );
      await settle(tester);
      state.session = {
        'user': {'id': 'bob'},
      };
      state.notifyListeners();
      await tester.tap(find.text('停用此人脸'));
      await settle(tester);
      expect(changes('face'), isEmpty);
      expect(find.bySemanticsLabel('待编辑照片：人像样片'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  String lastPreviewLocal() {
    final element =
        find.byType(RetouchWorkspace).evaluate().single as StatefulElement;
    final dynamic editor = element.state;
    // Cancellation can restore the already decoded gesture-start frame without
    // issuing another render. Assert the installed pixels' snapshot, not merely
    // the most recent native request (which may have been discarded).
    return core.previewLocalData[object(editor.frame)['path']]!;
  }

  Future<void> brightness(WidgetTester tester) async {
    await tester.tap(find.text('提亮'));
    await settle(tester);
  }

  Future<void> moveSlider(WidgetTester tester, {bool cancel = false}) async {
    final slider = find.byType(Slider).first;
    final r = tester.getRect(slider);
    final gesture = await tester.startGesture(Offset(r.center.dx, r.center.dy));
    await gesture.moveBy(const Offset(35, 0));
    await settle(tester);
    await gesture.moveBy(const Offset(20, 0));
    await settle(tester);
    if (cancel) {
      await gesture.cancel();
    } else {
      await gesture.up();
    }
    await settle(tester);
  }

  testWidgets(
    'Continuous face parameter drag commits one undo; cancel restores the complete candidate',
    (tester) async {
      await open(tester);
      await brightness(tester);
      await moveSlider(tester, cancel: true);
      expect(changes('face').length, greaterThanOrEqualTo(1));
      final brightnessValue = object(
        changes('face').last['value'],
      )['brightness'];
      expect(brightnessValue, isA<int>());
      expect(brightnessValue, greaterThan(1));
      expect(lastPreviewLocal(), 'start');
      await moveSlider(tester);
      expect(lastPreviewLocal(), isNot('start'));
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      expect(lastPreviewLocal(), 'start');
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Natural retouch analysis is atomic when the second analysis fails',
    (tester) async {
      final portrait = core.snapshots['start']!['portrait'] as Json;
      portrait['hasSkinMask'] = false;
      portrait['faces'] = [];
      core.failAnalyze = 'face';
      await open(tester, enterFace: false);
      await tester.tap(find.text('自然精修'));
      await settle(tester);
      expect(find.textContaining('分析未完成测试'), findsOneWidget);
      expect(changes('skin'), isEmpty);
      expect(lastPreviewLocal(), 'start');
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await tester.tap(find.text('皮肤'));
      await settle(tester);
      expect(
        core.calls
            .where(
              (c) => c.$1 == 'media.retouchAnalyze' && c.$2['mode'] == 'skin',
            )
            .length,
        2,
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Body child cancellation restores parent effects and its independent undo history',
    (tester) async {
      await open(tester);
      await more(tester, '停用此人脸');
      final parent = lastPreviewLocal();
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await tester.tap(find.text('塑形'));
      await settle(tester);
      await moveSlider(tester);
      expect(lastPreviewLocal(), isNot(parent));
      await tester.tap(find.byTooltip('取消塑形并返回人像'));
      await settle(tester);
      expect(lastPreviewLocal(), parent);
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      expect(lastPreviewLocal(), 'start');
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Body multi-person localization cancel installs no masks or guessed area',
    (tester) async {
      await open(tester, enterFace: false);
      await tester.tap(find.text('塑形'));
      await settle(tester);
      await tester.tap(find.text('自动定位'));
      await settle(tester);
      expect(find.text('选择要塑形的人物'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await settle(tester);
      expect(lastPreviewLocal(), 'start');
      final bodyCalls = core.calls
          .where(
            (c) => c.$1 == 'media.retouchAnalyze' && c.$2['mode'] == 'body',
          )
          .toList();
      expect(bodyCalls.single.$2['locate'], false);
      expect(bodyCalls.single.$2['protection'], 100);
      await tester.tap(find.text('背景保护'));
      await settle(tester);
      expect(lastPreviewLocal(), isNot('start'));
      expect(changes('body'), isEmpty);
      await tester.tap(find.text('背景保护 · 开'));
      await settle(tester);
      expect(object(changes('body').last['value'])['protection'], 0);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Regional portrait hides global body entry and keeps every request scoped',
    (tester) async {
      core.regionId = 'region-a';
      await open(tester, enterFace: false, regionId: 'region-a');
      expect(find.text('塑形'), findsNothing);
      expect(find.textContaining('人物局部'), findsOneWidget);
      await tester.tap(find.text('面部'));
      await settle(tester);
      await more(tester, '停用此人脸');
      expect(changes('face').single['regionId'], 'region-a');
      expect(
        core.calls
            .where((c) => c.$1.startsWith('media.retouch'))
            .every((c) => c.$2['regionId'] == 'region-a'),
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Overview retains original global or face mask mode and restores it after body',
    (tester) async {
      List<Json> overlays() => core.calls
          .where(
            (c) => c.$1 == 'media.retouchAnalyze' && c.$2['mode'] == 'overlay',
          )
          .map((c) => c.$2)
          .toList();
      await open(tester, enterFace: false);
      expect(overlays().last['global'], true);
      await tester.tap(find.text('面部'));
      await settle(tester);
      expect(overlays().last['global'], false);
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      expect(overlays().last['global'], false);
      var count = overlays().length;
      await tester.tap(find.text('塑形'));
      await settle(tester);
      expect(overlays().length, count);
      await tester.tap(find.byTooltip('取消塑形并返回人像'));
      await settle(tester);
      expect(overlays().length, greaterThan(count));
      expect(overlays().last['global'], false);
      count = overlays().length;
      await tester.tap(find.text('塑形'));
      await settle(tester);
      await tester.tap(find.text('应用'));
      await settle(tester);
      expect(overlays().length, greaterThan(count));
      expect(overlays().last['global'], false);
      count = overlays().length;
      await tester.tap(find.bySemanticsLabel('显示或隐藏选区'));
      await settle(tester);
      expect(overlays().length, count);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  Completer<void> heldGate(WidgetTester tester) {
    final gate = Completer<void>();
    addTearDown(() async {
      if (!gate.isCompleted) {
        await tester.pumpWidget(const SizedBox());
        gate.complete();
        await tester.pump();
      }
    });
    return gate;
  }

  Future<PortraitRouteReceipt> pushWorkspace(
    WidgetTester tester, {
    String? regionId,
    bool parentStage = false,
  }) async {
    final receipt = PortraitRouteReceipt();
    Widget workspace() => RetouchWorkspace(
      state: state,
      photo: Photo('${directory.path}/original.jpg', '人像样片', const {}),
      owner: 'alice',
      recipe: Recipe().data,
      isCurrent: () => true,
      regionId: regionId,
      regionName: regionId == null ? null : '人物局部',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                if (parentStage) {
                  await Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (parent) => Scaffold(
                        body: Column(
                          children: [
                            const Text('父人像暂存效果'),
                            TextButton(
                              onPressed: () async {
                                receipt.result = await Navigator.of(parent)
                                    .push<Json>(
                                      MaterialPageRoute(
                                        builder: (_) => workspace(),
                                      ),
                                    );
                                receipt.completed++;
                              },
                              child: const Text('打开局部人像'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                } else {
                  receipt.result = await Navigator.of(
                    context,
                  ).push<Json>(MaterialPageRoute(builder: (_) => workspace()));
                  receipt.completed++;
                }
              },
              child: const Text('父编辑器'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('父编辑器'));
    await settle(tester);
    if (parentStage) {
      await tester.tap(find.text('打开局部人像'));
      await settle(tester);
    }
    return receipt;
  }

  int previewCount() =>
      core.calls.where((c) => c.$1 == 'media.reviewPreview').length;
  Future<void> startHeldFace(WidgetTester tester, Completer<void> gate) async {
    core.gates['media.retouchAnalyze/face'] = gate;
    await tester.tap(find.text('自动选脸'));
    await settle(tester);
    await tester.tap(find.text('重新识别'));
    await settle(tester);
  }

  testWidgets(
    'Busy face header cancellation closes only the workspace and rejects native late success during pop animation',
    (tester) async {
      final receipt = await pushWorkspace(tester);
      await tester.tap(find.text('面部'));
      await settle(tester);
      final gate = heldGate(tester);
      await startHeldFace(tester, gate);
      final previews = previewCount(), blocked = core.blockedJobs.single;
      final close = find.byTooltip('取消人像精修');
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: close, matching: find.byType(IconButton)).first,
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(close);
      await tester.pump();
      expect(core.cancelledJobs, contains(blocked));
      gate.complete();
      await tester.pump();
      expect(previewCount(), previews);
      await settle(tester);
      expect(receipt.completed, 1);
      expect(receipt.result, isNull);
      expect(find.text('父编辑器'), findsOneWidget);
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Busy Android system back cancels a held preview before late image installation',
    (tester) async {
      final gate = heldGate(tester);
      core.gates['media.reviewPreview/'] = gate;
      final receipt = await pushWorkspace(tester);
      expect(find.bySemanticsLabel('待编辑照片：人像样片'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(core.cancelledJobs, contains(core.blockedJobs.single));
      gate.complete();
      await tester.pump();
      expect(find.bySemanticsLabel('待编辑照片：人像样片'), findsNothing);
      await settle(tester);
      expect(receipt.completed, 1);
      expect(receipt.result, isNull);
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Busy body cancellation restores parent staged effects and old analysis finally cannot unlock a new face task',
    (tester) async {
      final receipt = await pushWorkspace(tester);
      await tester.tap(find.text('面部'));
      await settle(tester);
      await more(tester, '停用此人脸');
      final parent = lastPreviewLocal();
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await tester.tap(find.text('塑形'));
      await settle(tester);
      final oldBody = heldGate(tester);
      core.gates['media.retouchAnalyze/body'] = oldBody;
      await tester.tap(find.text('自动定位'));
      await settle(tester);
      final blocked = core.blockedJobs.single;
      await tester.tap(find.byTooltip('取消塑形并返回人像'));
      await settle(tester);
      expect(receipt.completed, 0);
      expect(lastPreviewLocal(), parent);
      expect(core.cancelledJobs, contains(blocked));
      expect(find.text('人像'), findsOneWidget);
      await tester.tap(find.text('面部'));
      await settle(tester);
      expect(find.textContaining('已停用'), findsOneWidget);
      final newFace = heldGate(tester);
      await startHeldFace(tester, newFace);
      final previews = previewCount();
      oldBody.complete();
      await settle(tester);
      expect(previewCount(), previews);
      expect(lastPreviewLocal(), parent);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '应用'))
            .onPressed,
        isNull,
      );
      expect(
        core.calls.where(
          (c) =>
              c.$1 == 'media.retouchAnalyze' &&
              c.$2['mode'] == 'body' &&
              c.$2['locate'] == true,
        ),
        isEmpty,
      );
      await tester.tap(find.byTooltip('取消人像精修'));
      await tester.pump();
      newFace.complete();
      await settle(tester);
      expect(receipt.completed, 1);
      expect(receipt.result, isNull);
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Busy body system back returns to its staged portrait without popping that route',
    (tester) async {
      final receipt = await pushWorkspace(tester);
      await tester.tap(find.text('塑形'));
      await settle(tester);
      final gate = heldGate(tester);
      core.gates['media.retouchAnalyze/body'] = gate;
      await tester.tap(find.text('背景保护'));
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(receipt.completed, 0);
      expect(find.text('人像'), findsOneWidget);
      expect(find.text('父编辑器'), findsNothing);
      final previews = previewCount();
      gate.complete();
      await settle(tester);
      expect(previewCount(), previews);
      await tester.tap(find.byTooltip('取消人像精修'));
      await settle(tester);
      expect(receipt.completed, 1);
      expect(receipt.result, isNull);
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Busy regional child cancellation pops only that route and leaves the parent staged portrait',
    (tester) async {
      core.regionId = 'region-a';
      final receipt = await pushWorkspace(
        tester,
        regionId: 'region-a',
        parentStage: true,
      );
      await tester.tap(find.text('面部'));
      await settle(tester);
      final gate = heldGate(tester);
      await startHeldFace(tester, gate);
      final previews = previewCount();
      await tester.tap(find.byTooltip('取消人像精修'));
      await tester.pump();
      gate.complete();
      await settle(tester);
      expect(previewCount(), previews);
      expect(receipt.completed, 1);
      expect(receipt.result, isNull);
      expect(find.text('父人像暂存效果'), findsOneWidget);
      expect(find.text('父编辑器'), findsNothing);
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  List<Json> patchCalls() => core.calls
      .where((c) => c.$1 == 'media.retouchPatch')
      .map((c) => c.$2)
      .toList();
  Future<void> patchPage(WidgetTester tester) async {
    await tester.tap(find.text('修补'));
    await settle(tester);
    expect(find.byTooltip('取消修补'), findsOneWidget);
    expect(find.byType(RetouchOriginalPhotoStage), findsOneWidget);
  }

  Future<void> patchStroke(WidgetTester tester) async {
    final center = tester
        .getRect(find.byType(RetouchOriginalPhotoStage))
        .center;
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(24, 12));
    await gesture.up();
    await settle(tester);
  }

  testWidgets(
    'Repair confirm merges the full portrait and body state once and parent undo restores all prior patches',
    (tester) async {
      final portrait = core.snapshots['start']!['portrait'] as Json;
      ((portrait['body'] as List)[0] as Json)['amount'] = 35;
      core.snapshots['start']!['sourcePositioning'] = true;
      core.beforeBodyCopies = true;
      final receipt = await pushWorkspace(tester);
      await tester.tap(find.text('面部'));
      await settle(tester);
      await more(tester, '停用此人脸');
      final staged = changes('face').last['localData'];
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await patchPage(tester);
      final detail = tester.widget<RetouchDetailPreview>(
        find.byType(RetouchDetailPreview),
      );
      final detailRecipe = object(detail.frame['_detailRecipe']);
      final shown = core.snapshots[detailRecipe['localData']]!;
      expect((object(shown['portrait'])['body'] as List)[0]['amount'], 0);
      expect(detailRecipe['geometry'], isEmpty);
      expect(detailRecipe['border'], isEmpty);
      await patchStroke(tester);
      final payload = patchCalls().single;
      final actual = core.snapshots[payload['localData']]!;
      expect(
        (object(actual['portrait'])['faces'] as List).single['enabled'],
        false,
      );
      expect((object(actual['portrait'])['body'] as List)[0]['amount'], 35);
      expect(payload['localData'], isNot(startsWith('view-')));
      expect(payload['radius'], .025);
      expect(find.text('修补 · 塑形前定位'), findsOneWidget);
      await tester.tap(find.text('应用'));
      await settle(tester);
      expect(receipt.completed, 0);
      expect(find.text('人像'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      await tester.tap(find.text('应用'));
      await settle(tester);
      final result = receipt.result!;
      expect(result['patchCount'], 1);
      expect(
        (object(result['portrait'])['faces'] as List).single['enabled'],
        false,
      );
      expect((object(result['portrait'])['body'] as List)[0]['amount'], 35);
      expect(result['localData'], isNot(staged));
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Repair cancellation preserves staged portrait and ignores a native patch that finishes after cancellation',
    (tester) async {
      final receipt = await pushWorkspace(tester);
      await tester.tap(find.text('面部'));
      await settle(tester);
      await more(tester, '停用此人脸');
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await patchPage(tester);
      final gate = heldGate(tester);
      core.gates['media.retouchPatch/'] = gate;
      await patchStroke(tester);
      expect(patchCalls().length, 1);
      final blocked = core.blockedJobs.last;
      await tester.tap(find.byTooltip('取消修补'));
      await tester.pump();
      expect(core.cancelledJobs, contains(blocked));
      gate.complete();
      await settle(tester);
      expect(receipt.completed, 0);
      expect(find.text('人像'), findsOneWidget);
      await patchPage(tester);
      await patchStroke(tester);
      expect(patchCalls().length, 2);
      await tester.tap(find.byTooltip('取消修补'));
      await settle(tester);
      await tester.tap(find.text('应用'));
      await settle(tester);
      expect(receipt.result!['patchCount'], 1);
      expect(
        (object(receipt.result!['portrait'])['faces'] as List)
            .single['enabled'],
        false,
      );
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Repair canvas multi-touch cancels the whole stroke and only an all-up fresh stroke submits one patch',
    (tester) async {
      await open(tester, enterFace: false);
      await patchPage(tester);
      final center = tester
          .getRect(find.byType(RetouchOriginalPhotoStage))
          .center;
      final first = await tester.startGesture(center, pointer: 1);
      await first.moveBy(const Offset(12, 4));
      await tester.pump();
      final second = await tester.startGesture(
        center + const Offset(60, 0),
        pointer: 2,
      );
      await second.moveBy(const Offset(20, 0));
      await first.moveBy(const Offset(-10, 0));
      await tester.pump();
      await second.up();
      await first.moveBy(const Offset(30, 0));
      await first.up();
      await settle(tester);
      expect(patchCalls(), isEmpty);
      await patchStroke(tester);
      expect(patchCalls().length, 1);
      expect(
        (patchCalls().single['points'] as List).length,
        greaterThanOrEqualTo(4),
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Repair brush slider previews its real radius and cancel restores it without producing patches',
    (tester) async {
      await open(tester, enterFace: false);
      await patchPage(tester);
      final slider = find.byType(Slider).first,
          r = tester.getRect(find.byType(Slider).first);
      final gesture = await tester.startGesture(r.center);
      await gesture.moveBy(const Offset(32, 0));
      await tester.pump();
      final preview = tester.widget<RetouchBrushPreview>(
        find.byType(RetouchBrushPreview),
      );
      expect(preview.visible, true);
      expect(preview.radius, greaterThan(.025));
      expect(patchCalls(), isEmpty);
      await gesture.cancel();
      await settle(tester);
      final reset = tester.widget<RetouchBrushPreview>(
        find.byType(RetouchBrushPreview),
      );
      expect(reset.visible, false);
      expect(reset.radius, .025);
      expect(patchCalls(), isEmpty);
      expect(slider, findsOneWidget);
      final committed = await tester.startGesture(
        tester.getRect(slider).center,
      );
      await committed.moveBy(const Offset(28, 0));
      await tester.pump();
      final changed = tester
          .widget<RetouchBrushPreview>(find.byType(RetouchBrushPreview))
          .radius;
      expect(changed, greaterThan(.025));
      await committed.up();
      await settle(tester);
      final hidden = tester.widget<RetouchBrushPreview>(
        find.byType(RetouchBrushPreview),
      );
      expect(hidden.visible, false);
      expect(hidden.radius, changed);
      expect(hidden.keepVisible, true);
      await patchStroke(tester);
      expect(patchCalls().single['radius'], changed);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Five portrait tools remain reachable without overflow on narrow large-text screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: hueviaTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: RetouchWorkspace(
            state: state,
            photo: Photo('${directory.path}/original.jpg', '人像样片', const {}),
            owner: 'alice',
            recipe: Recipe().data,
            isCurrent: () => true,
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('修补'));
      await tester.tap(find.text('修补'));
      await settle(tester);
      expect(find.byTooltip('取消修补'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Portrait brush sizing excludes photo taps for both release orders and an already-held photo finger',
    (tester) async {
      await open(tester);
      await tester.ensureVisible(find.text('祛痘'));
      await tester.tap(find.text('祛痘'));
      await settle(tester);
      for (final order in ['photo-first', 'slider-first', 'photo-held']) {
        TestGesture? photo;
        if (order == 'photo-held') {
          photo = await tester.startGesture(
            tester.getRect(find.byType(RetouchOriginalPhotoStage)).center,
            pointer: 2,
          );
        }
        final sizing = await tester.startGesture(
          tester.getRect(find.byType(Slider).first).center,
          pointer: 1,
        );
        await sizing.moveBy(const Offset(25, 0));
        await tester.pump();
        expect(
          tester
              .widget<RetouchBrushPreview>(find.byType(RetouchBrushPreview))
              .visible,
          true,
        );
        photo ??= await tester.startGesture(
          tester.getRect(find.byType(RetouchOriginalPhotoStage)).center,
          pointer: 2,
        );
        if (order == 'photo-first') {
          await photo.up();
          await sizing.up();
        } else {
          await sizing.up();
          await photo.up();
        }
        await settle(tester);
        expect(
          core.calls.where((c) => c.$1 == 'media.retouchHeal'),
          isEmpty,
          reason: order,
        );
        expect(
          tester
              .widget<RetouchBrushPreview>(find.byType(RetouchBrushPreview))
              .visible,
          false,
        );
      }
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets(
    'Repair size drag then undo or compare clears its preview and leaves the canvas editable',
    (tester) async {
      await open(tester, enterFace: false);
      await patchPage(tester);
      await patchStroke(tester);
      var slider = find.byType(Slider).first;
      final sizing = await tester.startGesture(
        tester.getRect(slider).center,
        pointer: 1,
      );
      await sizing.moveBy(const Offset(24, 0));
      await tester.pump();
      expect(
        tester
            .widget<RetouchBrushPreview>(find.byType(RetouchBrushPreview))
            .visible,
        true,
      );
      await tester.tap(find.bySemanticsLabel('撤销修补'), pointer: 2);
      await settle(tester);
      await sizing.up();
      await settle(tester);
      expect(
        tester
            .widget<RetouchBrushPreview>(find.byType(RetouchBrushPreview))
            .visible,
        false,
      );
      expect(
        tester
            .widget<RetouchOriginalPhotoStage>(
              find.byType(RetouchOriginalPhotoStage),
            )
            .drawing,
        true,
      );
      expect(tester.widget<Slider>(find.byType(Slider).first).value, 25);
      await patchStroke(tester);
      expect(patchCalls().length, 2);
      slider = find.byType(Slider).first;
      final second = await tester.startGesture(
        tester.getRect(slider).center,
        pointer: 1,
      );
      await second.moveBy(const Offset(25, 0));
      await tester.pump();
      final compare = await tester.startGesture(
        tester.getRect(find.bySemanticsLabel('按住对比进入修补前的照片')).center,
        pointer: 2,
      );
      await tester.pump();
      await compare.up();
      await second.up();
      await settle(tester);
      expect(
        tester
            .widget<RetouchBrushPreview>(find.byType(RetouchBrushPreview))
            .visible,
        false,
      );
      expect(
        tester
            .widget<RetouchOriginalPhotoStage>(
              find.byType(RetouchOriginalPhotoStage),
            )
            .drawing,
        true,
      );
      expect(patchCalls().length, 2);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Custom skin colour updates while open and closes with one undo and no confirmation',
    (tester) async {
      await open(tester);
      await skinPage(tester);
      await tester.tap(find.text('自定义'));
      await settle(tester);
      final dynamic workspace = tester.state(find.byType(RetouchWorkspace));
      final initial = workspace.frame['path'];
      final hue = tester.widget<Slider>(
        find.byKey(const ValueKey('skin-tone-hue')),
      );
      hue.onChanged!(120);
      await settle(tester);
      expect(changes('skin'), isNotEmpty);
      expect(workspace.frame['path'], isNot(initial));
      expect(workspace.undo, isEmpty);
      hue.onChanged!(180);
      await settle(tester);
      final rgb = object(changes('skin').last['value'])['toneRgb'];
      expect(workspace.skin['toneRgb'], rgb);
      expect(find.text('使用此色'), findsNothing);
      expect(find.text('预览效果'), findsNothing);
      await tester.tap(find.byTooltip('关闭肤色选择器'));
      await settle(tester);
      expect(find.text('自定义肤色'), findsNothing);
      expect(find.text('自然米色'), findsOneWidget);
      expect(find.text('强度'), findsOneWidget);
      expect(workspace.skin['toneRgb'], rgb);
      expect(workspace.undo, hasLength(1));
      await tester.tap(find.bySemanticsLabel('撤销'));
      await settle(tester);
      expect(lastPreviewLocal(), 'start');
      expect(core.calls.where((c) => c.$1 == 'draft.save'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Skin palette stays open and only parent apply returns the selected colour',
    (tester) async {
      final cancelled = await pushWorkspace(tester);
      await tester.tap(find.text('皮肤'));
      await settle(tester);
      await tester.tap(find.text('自然米色'));
      await settle(tester);
      expect(find.text('自然米色'), findsOneWidget);
      expect(find.text('强度'), findsOneWidget);
      expect(find.text('继续选色'), findsNothing);
      expect(find.text('使用此色'), findsNothing);
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await tester.tap(find.text('皮肤'));
      await settle(tester);
      final dynamic workspace = tester.state(find.byType(RetouchWorkspace));
      expect(workspace.skin['toneId'], 1);
      await tester.tap(find.byTooltip('返回人像工具'));
      await settle(tester);
      await tester.tap(find.byTooltip('取消人像精修'));
      await settle(tester);
      expect(cancelled.completed, 1);
      expect(cancelled.result, isNull);
      final applied = await pushWorkspace(tester);
      await tester.tap(find.text('皮肤'));
      await settle(tester);
      await tester.tap(find.text('自然米色'));
      await settle(tester);
      await tester.tap(find.widgetWithText(TextButton, '应用'));
      await settle(tester);
      expect(applied.completed, 1);
      expect(object(object(applied.result!['portrait'])['skin'])['toneId'], 1);
      expect(
        core.calls.where((c) => c.$1 == 'draft.save' || c.$1 == 'media.export'),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
  testWidgets(
    'Portrait compare release never turns an already-held photo finger into healing',
    (tester) async {
      await open(tester);
      await tester.ensureVisible(find.text('祛痘'));
      await tester.tap(find.text('祛痘'));
      await settle(tester);
      final compare = await tester.startGesture(
        tester.getRect(find.bySemanticsLabel('按住查看处理前；辅助功能点击切换')).center,
        pointer: 1,
      );
      await settle(tester);
      final photo = await tester.startGesture(
        tester.getRect(find.byType(RetouchOriginalPhotoStage)).center,
        pointer: 2,
      );
      await compare.up();
      await tester.pump();
      await photo.up();
      await settle(tester);
      expect(core.calls.where((c) => c.$1 == 'media.retouchHeal'), isEmpty);
      await tester.tapAt(
        tester.getRect(find.byType(RetouchOriginalPhotoStage)).center,
      );
      await settle(tester);
      expect(core.calls.where((c) => c.$1 == 'media.retouchHeal').length, 1);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
