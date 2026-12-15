import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_trial_store.dart';
import 'package:huevia/domain.dart';
import 'package:path/path.dart' as p;

void main() {
  final presetSha = 'a' * 64;
  final cameraId = 'b' * 64;
  final receiptId = 'c' * 64;
  final writeTime = DateTime.utc(2026, 12, 11, 1, 35);
  final jpeg = [0xff, 0xd8, 0xff, 0xe0, 9, 8, 7, 0xff, 0xd9];
  late Directory root;
  late AppState state;
  late CameraTrialStore store;

  CameraTrialWrite trial({String id = 'write-one', String slot = 'C2'}) =>
      CameraTrialWrite(
        id: id,
        presetSha: presetSha,
        presetName: '青灰旧巷',
        format: 'NP3',
        cameraId: cameraId,
        model: 'Nikon Z 6_2',
        slot: slot,
        writtenAt: writeTime,
        photoCameraIds: [receiptId],
        conversion: {'installedSha': 'e' * 64},
      );

  Future<void> record(CameraTrialWrite write) => store.recordSlot(
    operationId: write.id,
    cameraId: write.cameraId,
    slot: write.slot,
    verifiedAt: write.writtenAt,
    write: write,
  );

  Photo receipt({
    String? from,
    bool trusted = true,
    DateTime? received,
    String? captured = '20261211T013707Z',
    bool writeWrongBytes = false,
  }) {
    final sha = sha256.convert(jpeg);
    final file = File(p.join(root.path, 'originals', '$sha.jpg'))
      ..writeAsBytesSync(writeWrongBytes ? [0xff, 0xd8, 0xff, 0x00] : jpeg);
    return Photo(file.path, 'DSC_5084.JPG', {
      'cameraSource': {
        'cameraId': from ?? receiptId,
        'trusted': trusted,
        'receivedAt': (received ?? writeTime.add(const Duration(minutes: 3)))
            .millisecondsSinceEpoch,
        'capturedAt': captured,
      },
    });
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('huevia-trial-');
    Directory(p.join(root.path, 'originals')).createSync();
    state = AppState(HueviaCore()..root = root.path);
    store = CameraTrialStore(state);
  });

  tearDown(() {
    state.dispose();
    root.deleteSync(recursive: true);
  });

  test(
    'restores a pending write, saves one copy, and keeps the historical JPEG',
    () async {
      final write = trial();
      await record(write);
      final reopened = CameraTrialStore(state);
      expect((await reopened.read(presetSha)).pending!.photoCameraIds, [
        receiptId,
      ]);
      final photo = receipt();
      final samples = await Future.wait([
        store.save(write, photo),
        reopened.save(write, photo),
      ]);
      expect(samples[0].id, samples[1].id);
      expect(
        samples[0].capturedAt!.toUtc(),
        DateTime.utc(2026, 12, 11, 1, 37, 7),
      );
      File(photo.path).deleteSync();
      await store.recordSlot(
        operationId: 'delete-two',
        cameraId: cameraId,
        slot: 'C2',
        verifiedAt: writeTime.add(const Duration(minutes: 20)),
      );
      final history = await reopened.read(presetSha);
      expect(history.pending, isNull);
      expect(history.samples, hasLength(1));
      expect(history.samples.single.write.slot, 'C2');
      expect(history.samples.single.write.conversion['installedSha'], 'e' * 64);
      expect(reopened.fileFor(history.samples.single).readAsBytesSync(), jpeg);
    },
  );

  test(
    'known overwrite and late journal replay bound pending candidates',
    () async {
      final write = trial();
      await record(write);
      final overwrittenAt = writeTime.add(const Duration(minutes: 10));
      await store.recordSlot(
        operationId: 'overwrite-two',
        cameraId: cameraId,
        slot: 'C2',
        verifiedAt: overwrittenAt,
      );
      await store.recordSlot(
        operationId: 'write-one',
        cameraId: cameraId,
        slot: 'C2',
        verifiedAt: overwrittenAt.add(const Duration(minutes: 1)),
        write: write,
      );
      final pending = (await store.read(presetSha)).pending!;
      expect(pending.supersededAt!.toUtc(), overwrittenAt);
      final uncertain = receipt(
        received: overwrittenAt.add(const Duration(minutes: 1)),
        captured: '2026:12:11 09:37:07',
      );
      expect(cameraTrialAccepts(uncertain, pending), isFalse);
      // A picker opened before the rewrite must still use the current bound.
      await expectLater(
        store.save(write, uncertain),
        throwsA(isA<AppFailure>()),
      );
      final known = receipt(
        received: overwrittenAt.add(const Duration(minutes: 1)),
      );
      expect(cameraTrialAccepts(known, pending), isTrue);
      await store.save(write, known);
      expect((await store.read(presetSha)).samples, hasLength(1));
    },
  );

  test(
    'requires exact trusted provenance and validates original bytes',
    () async {
      final write = trial();
      await record(write);
      expect(cameraTrialAccepts(receipt(from: 'd' * 64), write), isFalse);
      expect(cameraTrialAccepts(receipt(trusted: false), write), isFalse);
      expect(
        cameraTrialAccepts(
          receipt(received: writeTime.subtract(const Duration(seconds: 1))),
          write,
        ),
        isFalse,
      );
      expect(
        cameraTrialAccepts(const Photo('/a/b.jpg', '本机照片', {}), write),
        isFalse,
      );
      await expectLater(
        store.save(write, receipt(writeWrongBytes: true)),
        throwsA(isA<AppFailure>()),
      );
      expect((await store.read(presetSha)).samples, isEmpty);
      await store.save(write, receipt());
      expect((await store.read(presetSha)).samples, hasLength(1));
    },
  );

  test(
    'isolates trial histories and rejects a store from an earlier account',
    () async {
      final write = trial();
      await record(write);
      state.acceptAuthenticatedSession({
        'verified': true,
        'user': {'id': 'second-user'},
      });
      final next = CameraTrialStore(state);
      expect((await next.read(presetSha)).pending, isNull);
      await expectLater(store.findWrite(write.id), throwsA(isA<AppFailure>()));
    },
  );
}
