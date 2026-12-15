import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/client_pick_store.dart';
import 'package:huevia/domain.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late ClientPickStore store;
  final first = const Photo(
    '/secret/location/first.jpg',
    'DSC_1001.JPG',
    {},
  ).starKey;
  final second = const Photo(
    '/secret/location/second.nef',
    'DSC_1002.NEF',
    {},
  ).starKey;
  final at = DateTime.utc(2026, 12, 13, 11, 30, 21, 256, 889);
  final initial = ClientPickRecord(
    marks: {first: ClientMark.picked, second: ClientMark.pending},
    confirmed: {first},
    confirmedAt: at,
  );
  final fails = throwsA(isA<AppFailure>());
  ClientPickStore open({
    String owner = 'account-007',
    String projectId = 'studio-shoot',
    bool Function()? isCurrent,
  }) => ClientPickStore(
    root: root.path,
    owner: owner,
    projectId: projectId,
    isCurrent: isCurrent,
  );
  File recordFile() => root.listSync(recursive: true).whereType<File>().single;

  setUp(() {
    root = Directory.systemTemp.createTempSync('huevia-client-picks-');
    store = open();
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('a new project opens empty without creating any files', () async {
    final blank = await store.read();
    expect(blank.marks, isEmpty);
    expect(blank.confirmed, isNull);
    expect(blank.confirmedAt, isNull);
    expect(root.listSync(), isEmpty);
  });

  test('reopens local marks separately from the last confirmed set', () async {
    await store.write(initial);
    final reopened = await open().read();
    expect(reopened.marks, initial.marks);
    expect(reopened.confirmed, {first});
    expect(reopened.confirmedAt!.toUtc(), at);
    expect(() => reopened.marks.clear(), throwsUnsupportedError);
    expect(() => reopened.confirmed!.clear(), throwsUnsupportedError);

    await store.write(
      ClientPickRecord(
        marks: {second: ClientMark.picked},
        confirmed: reopened.confirmed,
        confirmedAt: reopened.confirmedAt,
      ),
    );
    final updated = await open().read();
    expect(updated.marks, {second: ClientMark.picked});
    expect(updated.confirmed, {first});
    final file = recordFile();
    final persisted = file.path + file.readAsStringSync();
    for (final private in [
      'account-007',
      'studio-shoot',
      'secret/location',
      'first.jpg',
      'second.nef',
      'DSC_1001',
    ]) {
      expect(persisted, isNot(contains(private)));
    }
  });

  test(
    'separates guest, account and project even with path separators',
    () async {
      await store.write(initial);
      await open(owner: 'a/b', projectId: 'c').write(initial);
      expect((await open(owner: 'a', projectId: 'b/c').read()).marks, isEmpty);
      expect((await open(owner: '').read()).marks, isEmpty);
      expect((await open(owner: 'account-008').read()).marks, isEmpty);
      expect((await open(projectId: '../studio-shoot').read()).marks, isEmpty);
      await expectLater(open(projectId: '').read(), fails);
      expect((await open().read()).marks, initial.marks);
    },
  );

  test(
    'concurrent taps snapshot input and reads wait across page instances',
    () async {
      final draft = {first: ClientMark.pending};
      final write1 = store.write(ClientPickRecord(marks: draft));
      draft.clear();
      final between = open().read();
      final write2 = open().write(initial);
      final last = open().read();
      await Future.wait([write1, write2]);
      expect((await between).marks, {first: ClientMark.pending});
      expect((await last).marks, initial.marks);
      expect(recordFile().path, endsWith('.json'));
    },
  );

  test('rejects invalid photo keys and incomplete confirmation', () async {
    await store.write(initial);
    final original = recordFile().readAsStringSync();
    for (final invalid in [
      const ClientPickRecord(marks: {'/local/path.jpg': ClientMark.picked}),
      ClientPickRecord(confirmed: {'DSC_1001.JPG'}, confirmedAt: at),
      ClientPickRecord(confirmedAt: at),
      ClientPickRecord(confirmed: {first}),
    ]) {
      await expectLater(store.write(invalid), fails);
    }
    expect(recordFile().readAsStringSync(), original);
  });

  test(
    'does not treat a corrupt, swapped or future snapshot as empty',
    () async {
      await store.write(initial);
      final file = recordFile();
      final saved = jsonDecode(file.readAsStringSync()) as Json;
      for (final text in [
        '{',
        '[]',
        jsonEncode({...saved, 'schema': 2}),
        jsonEncode({...saved, 'scope': 'different-project'}),
        jsonEncode({
          ...saved,
          'marks': {first: 'unknown'},
        }),
        jsonEncode({
          ...saved,
          'confirmed': [first, first],
        }),
        jsonEncode({...saved, 'confirmedAt': null}),
        jsonEncode({...saved, 'confirmedAt': '2026-99-99'}),
      ]) {
        file.writeAsStringSync(text);
        await expectLater(store.read(), fails);
        expect(file.readAsStringSync(), text);
      }
    },
  );

  test('an account change before replacement preserves the old file and permits retry', () async {
    await store.write(initial);
    final file = recordFile();
    final partial = File('${file.path}.part');
    final changing = open(isCurrent: () => !partial.existsSync());
    await expectLater(changing.write(const ClientPickRecord()), fails);
    expect(partial.existsSync(), isFalse);
    expect((await open().read()).marks, initial.marks);
    await expectLater(open(isCurrent: () => false).read(), fails);
    await open().write(const ClientPickRecord());
    expect((await store.read()).marks, isEmpty);
  });

  test(
    'a failing filesystem write cannot replace the saved selection',
    () async {
      await store.write(initial);
      final file = recordFile();
      final temporaryPath = p.join(
        file.parent.path,
        '${p.basename(file.path)}.part',
      );
      Directory(temporaryPath).createSync();
      await expectLater(store.write(const ClientPickRecord()), fails);
      expect((await open().read()).confirmed, {first});
    },
  );
}
