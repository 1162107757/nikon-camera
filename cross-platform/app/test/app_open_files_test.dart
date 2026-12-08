import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/app_open_files.dart';
import 'package:huevia/domain.dart';

class OpenCore extends HueviaCore {
  OpenCore(this.directory) {
    root = directory.path;
  }
  final Directory directory;
  int metadataCalls = 0;
  final imports = <Json>[];
  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation == 'media.info') {
      metadataCalls++;
      return {'raw': true, 'width': 6048, 'height': 4024};
    }
    if (operation == 'library.import') {
      imports.add(payload);
      return {
        'record': {
          'id': 'preset-one',
          'displayName': payload['name'],
          'fileFormat': 'NP3',
        },
      };
    }
    if (operation == 'library.list') {
      return {
        'items': [
          {'id': 'preset-one', 'displayName': '夏日.NP3'},
        ],
      };
    }
    return {};
  }
}

class OpenState extends AppState {
  OpenState(super.core);
  final files = <Json>[];
  Completer<void>? gate;
  @override
  Future<Photo> receivePhoto(Json receipt) async {
    if (gate != null) await gate!.future;
    files.add(receipt);
    return Photo(receipt['path'] as String, receipt['name'] as String, {
      'raw': true,
    });
  }

  @override
  Future<Preset> receivePreset(Json receipt) async {
    files.add(receipt);
    return Preset({'id': receipt['path'], 'displayName': receipt['name']});
  }
}

Json file(String name, {String kind = 'photo'}) => {
  'kind': kind,
  'path': '/owned/$name',
  'name': name,
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  setUp(
    () => directory = Directory.systemTemp.createTempSync('huevia-open-files-'),
  );
  tearDown(() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  test('received receipts reject escapes, wrong kind and file identities', () {
    final core = OpenCore(directory), sha = 'a' * 64;
    final good = {
      'kind': 'photo',
      'path': '${directory.path}/originals/$sha.nef',
      'name': '照片.NEF',
      'sha256': sha,
    };
    expect(core.receivedFile(good), good);
    for (final change in [
      {'path': '${directory.path}/originals/../../outside/$sha.nef'},
      {'path': '${directory.path}/incoming/$sha.nef'},
      {'sha256': 'b' * 64},
      {'kind': 'unknown'},
      {'name': '../私有照片.NEF'},
    ]) {
      expect(
        () => core.receivedFile({...good, ...change}),
        throwsA(isA<AppFailure>()),
      );
    }
  });

  test(
    'a received NEF is registered once as RAW without another file copy',
    () async {
      final core = OpenCore(directory), state = AppState(core), sha = 'a' * 64;
      final original = File('${directory.path}/originals/$sha.nef')
        ..parent.createSync();
      original.writeAsBytesSync([1, 2, 3, 4]);
      final receipt = {
        'kind': 'photo',
        'path': original.path,
        'name': '原片.NEF',
        'sha256': sha,
      };
      final first = await state.receivePhoto(receipt),
          again = await state.receivePhoto(receipt);
      expect(first.path, original.path);
      expect(first.info['raw'], true);
      expect(again.path, original.path);
      expect(state.photos, hasLength(1));
      expect(core.metadataCalls, 1);
      expect(original.readAsBytesSync(), [1, 2, 3, 4]);
    },
  );

  test('received NP3 retains its display name and current owner', () async {
    final core = OpenCore(directory), state = AppState(core), sha = 'c' * 64;
    state.session = {
      'user': {'id': 'current-owner'},
    };
    final preset = await state.receivePreset({
      'kind': 'preset',
      'path': '${directory.path}/incoming/$sha.np3',
      'name': '夏日.NP3',
      'sha256': sha,
    });
    expect(preset.id, 'preset-one');
    expect(core.imports.single['name'], '夏日.NP3');
    expect(core.imports.single['owner'], 'current-owner');
    expect(state.presets.single.id, preset.id);
  });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
  }

  for (final early in [true, false]) {
    testWidgets(
      '${early ? 'cold launch' : 'busy editor'} keeps external files until the app can open them',
      (tester) async {
        final state = OpenState(OpenCore(directory))..ready = !early;
        var safe = early;
        var takes = 0;
        final requests = <Json>[
          {
            'id': 'batch-1',
            'items': [file('原片.NEF'), file('另一张.JPG')],
          },
        ];
        final shown = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(AppOpenFiles.channel, (_) async {
              takes++;
              return requests.isEmpty ? null : requests.removeAt(0);
            });
        final service = AppOpenFiles(
          state: state,
          canOpen: () => safe,
          openPhoto: (p) {
            shown.add(p.name);
            safe = false;
          },
          openPreset: (_, _) => fail('Unexpected preset'),
          message: (_) {},
        )..attach();
        addTearDown(service.dispose);
        await flush(tester);
        expect(takes, 0);
        expect(state.files, isEmpty);
        state.ready = true;
        safe = true;
        service.changed();
        await flush(tester);
        expect(state.files.map((f) => f['name']), ['原片.NEF', '另一张.JPG']);
        expect(shown, ['原片.NEF']);
        safe = true;
        service.changed();
        await flush(tester);
        expect(shown, hasLength(1));
      },
    );
  }
  testWidgets(
    'warm delivery reports failures, imports NP2, and resumes a pending photo after backgrounding',
    (tester) async {
      final state = OpenState(OpenCore(directory))..ready = true;
      final requests = <Json>[];
      final shown = <String>[], messages = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            AppOpenFiles.channel,
            (_) async => requests.isEmpty ? null : requests.removeAt(0),
          );
      final service = AppOpenFiles(
        state: state,
        canOpen: () => true,
        openPhoto: (p) => shown.add(p.name),
        openPreset: (p, _) => shown.add(p.name),
        message: messages.add,
      )..attach();
      addTearDown(service.dispose);
      await flush(tester);
      requests.add({
        'id': 'preset',
        'items': [
          {'error': '该文件已不可读'},
          file('胶片.NP2', kind: 'preset'),
        ],
      });
      service.pending = true;
      service.changed();
      await flush(tester);
      expect(shown, ['胶片.NP2']);
      expect(messages, contains('该文件已不可读'));
      state.gate = Completer<void>();
      requests.add({
        'id': 'photo',
        'items': [file('接收.NEF')],
      });
      service.pending = true;
      service.changed();
      await flush(tester);
      service.didChangeAppLifecycleState(AppLifecycleState.paused);
      state.gate!.complete();
      await flush(tester);
      expect(shown, hasLength(1));
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await flush(tester);
      expect(shown, ['胶片.NP2', '接收.NEF']);
    },
  );
}
