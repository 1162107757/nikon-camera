import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_workbench_projects.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/theme.dart';

class _Core extends HueviaCore {
  final requests = <(String, Json)>[];
  final projects = <Json>[
    {
      'id': 'one',
      'name': '夏日外拍',
      'photoCount': 3,
      'lastReceivedAt': DateTime(2026, 12, 1).millisecondsSinceEpoch,
    },
  ];
  Completer<Json>? creation;

  @override
  Future<Json> call(String op, [Json payload = const {}, String? jobId]) async {
    requests.add((op, payload));
    if (op == 'project.list') {
      return {
        'items': [...projects],
      };
    }
    if (op == 'project.create') {
      final created = creation == null
          ? {'id': 'two', 'name': payload['name'], 'photoCount': 0}
          : await creation!.future;
      projects.insert(0, created);
      return created;
    }
    throw StateError(op);
  }
}

class _State extends AppState {
  _State(super.core);
  void changeAccount() {
    session = {
      'user': {'id': 'new-owner'},
    };
    notifyListeners();
  }
}

void main() {
  final create = find.byKey(const Key('workbench-create-project'));
  final submit = find.byKey(const Key('workbench-project-submit'));
  final name = find.byKey(const Key('workbench-project-name'));
  Future<(_Core, _State, List<(String, String)>)> open(
    WidgetTester tester, {
    bool receiving = false,
    Future<void>? opening,
  }) async {
    final core = _Core(), calls = <(String, String)>[];
    final state = _State(core);
    if (receiving) {
      state.cameraLive
        ..active = true
        ..owner = ''
        ..projectId = 'one';
    }
    addTearDown(() {
      state.cameraLive.active = false;
      state.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: hueviaTheme(Brightness.light),
        home: CameraWorkbenchProjectsPage(
          state: state,
          onOpen: (id, label) async {
            calls.add((id, label));
            await opening;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (core, state, calls);
  }

  testWidgets(
    'loads a single lightweight summary and opens the chosen project',
    (tester) async {
      final (core, _, calls) = await open(tester, receiving: true);
      expect(core.requests, hasLength(1));
      expect(core.requests.single.$1, 'project.list');
      expect(core.requests.single.$2, {'owner': '', 'workbench': true});
      expect(find.text('接收中'), findsOneWidget);
      expect(find.text('3 张 · 最近接收 2026-12-01'), findsOneWidget);
      expect(calls, isEmpty);
      await tester.tap(find.byKey(const ValueKey('workbench-project-one')));
      await tester.pumpAndSettle();
      expect(calls, [('one', '夏日外拍')]);
      expect(
        core.requests.where((call) => call.$1 == 'project.create'),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'keeps the picker in place while an old reception is being drained',
    (tester) async {
      final gate = Completer<void>();
      final (_, _, calls) = await open(tester, opening: gate.future);
      final tile = find.byKey(const ValueKey('workbench-project-one'));
      await tester.tap(tile);
      await tester.pump();
      await tester.tap(tile);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('正在打开项目…'), findsOneWidget);
      final back = find.byKey(const Key('workbench-projects-back'));
      expect(tester.widget<IconButton>(back).onPressed, isNull);
      expect(calls, [('one', '夏日外拍')]);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('正在打开项目…'), findsNothing);
      expect(tester.widget<IconButton>(back).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'cancel, validation and a double submission never create extra projects',
    (tester) async {
      final (core, _, calls) = await open(tester);
      await tester.tap(create);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('取消'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(create);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pump();
      expect(find.text('请输入项目名称'), findsOneWidget);
      await tester.enterText(name, '../相册');
      await tester.tap(submit);
      await tester.pump();
      expect(find.textContaining('不能包含路径'), findsOneWidget);
      await tester.enterText(name, '  第二场  ');
      core.creation = Completer<Json>();
      await tester.tap(submit);
      await tester.tap(submit);
      await tester.pump();
      expect(
        core.requests.where((call) => call.$1 == 'project.create').single.$2,
        {'owner': '', 'name': '第二场'},
      );
      core.creation!.complete({'id': 'two', 'name': '第二场', 'photoCount': 0});
      await tester.pumpAndSettle();
      expect(calls, [('two', '第二场')]);
      expect(find.text('第二场'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'switching account discards the open form and delayed creation result',
    (tester) async {
      final (core, state, calls) = await open(tester);
      await tester.tap(create);
      await tester.pumpAndSettle();
      await tester.enterText(name, '原用户项目');
      core.creation = Completer<Json>();
      await tester.tap(submit);
      await tester.pump();
      state.changeAccount();
      core.creation!.complete({'id': 'two', 'name': '原用户项目', 'photoCount': 0});
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(name, findsNothing);
      expect(find.text('夏日外拍'), findsNothing);
      expect(find.text('账号已改变，请重新打开工作台。'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
