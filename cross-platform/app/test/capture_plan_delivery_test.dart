import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/capture_plans.dart';
import 'package:huevia/creative_workflows.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/raw_appearance.dart';

import 'workflow_receipts_test.dart' as receipts;

class RestoredStarsCore extends receipts.ReceiptCore {
  final keys = <String>[];
  @override
  Future<Json> call(String op, [Json args = const {}, String? jobId]) async =>
      op == 'photo.stars' ? {'keys': keys} : super.call(op, args, jobId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a RAW capture exports the verified working JPEG', () async {
    final (state, core, root) = receipts.fixture();
    final nef = File('${root.path}/originals/DSC_0003.NEF')
      ..writeAsBytesSync([1, 2, 3]);
    final raw = Photo(nef.path, 'DSC_0003.NEF', {'raw': true});
    final jpeg = File(
      '../../app/src/main/assets/preset-showcase/rainy-tokyo.jpg',
    ).copySync('${root.path}/originals/working.jpg');
    final working = Photo(jpeg.path, 'DSC_0003.JPG', {
      'rawSource': raw.path,
      'rawColorStatus': rawCameraReferenceAppearance,
      'editingBase': 'RAW_LINEAR_16',
      'development': rawCameraReferenceSettings,
    });
    state.photos = [raw, working];
    final plan = CapturePlan({...receipts.plan().data, 'format': 'raw'});
    await rememberCapturePlan(state, raw, plan, projectId: 'event');
    await resumeCapturePlans(state);
    final export = core.calls.singleWhere((c) => c.$1 == 'media.export').$2;
    expect(export['path'], jpeg.path);
    expect(export['expectedSourceSha'], core.sha(jpeg.path));
    final job = await captureJobForPhoto(state, raw.path, projectId: 'event');
    expect(job?['phase'], 'complete');
  });

  test(
    'project look freezes each new receipt and preserves output settings',
    () async {
      final (state, core, _) = receipts.fixture();
      final presetId = 'a' * 64;
      state.presets = [
        Preset({'id': presetId, 'displayName': '测试预设'}),
      ];
      final base = CapturePlan({
        ...receipts.plan().data,
        'watermark': true,
        'signature': '现场摄影',
      });
      await CreativeStore(state).update((data) {
        data['plans'] = [base.data];
        data['activePlan'] = base.id;
      });
      expect(base.strength, 100);
      expect(base.starredOnly, isFalse);
      final look = await applyCapturePlanLook(
        state,
        projectId: 'event',
        expected: base,
        presetId: presetId,
        strength: 65,
      );
      final plain = await activeCapturePlan(state, projectId: 'other');
      expect(plain!.preset, isEmpty);
      expect(look.edge, 2048);
      expect(look.watermark, isTrue);
      await rememberCapturePlan(
        state,
        state.photos.first,
        look,
        projectId: 'event',
      );
      final camera = await applyCapturePlanLook(
        state,
        projectId: 'event',
        expected: look,
        presetId: '',
        strength: 100,
      );
      await expectLater(
        applyCapturePlanLook(
          state,
          projectId: 'event',
          expected: look,
          presetId: presetId,
          strength: 80,
        ),
        throwsA(isA<AppFailure>()),
      );
      final other = state.photos[1];
      await rememberCapturePlan(state, other, camera, projectId: 'event');
      await resumeCapturePlans(state);
      final exports = core.calls
          .where((call) => call.$1 == 'media.export')
          .map((call) => call.$2)
          .toList();
      expect(exports.length, 2);
      expect(exports.first['recipe']['presetId'], presetId);
      expect(exports.first['recipe']['strength'], 65);
      expect(exports.last['recipe']['presetId'], '');
      for (final args in exports) {
        expect(args['snapshot'], isTrue);
        expect(args['expectedSourceSha'], core.sha(args['path'] as String));
        expect(args['longEdge'], 2048);
        expect(args['recipe']['border']['model'], '现场摄影');
      }
      final result = await captureJobForPhoto(
        state,
        other.path,
        projectId: 'event',
      );
      expect(result?['phase'], 'complete');
      expect(result?['completedAt'], greaterThanOrEqualTo(result?['created']));
      expect(
        await captureJobForPhoto(state, other.path, projectId: 'other'),
        isNull,
      );
    },
  );

  test('first look without active plan enables only this project', () async {
    final (state, _, _) = receipts.fixture();
    final look = await applyCapturePlanLook(
      state,
      projectId: 'A',
      expected: null,
      presetId: '',
      strength: 100,
    );
    expect(look.edge, 3000);
    expect(look.format, state.cameraLive.selectedFormat.name);
    expect((await activeCapturePlan(state, projectId: 'A'))!.data, look.data);
    expect(await activeCapturePlan(state, projectId: 'B'), isNull);
    expect(await activeCapturePlan(state), isNull);
    final global = CapturePlan({
      ...receipts.plan().data,
      'preset': 'a' * 64,
      'starredOnly': true,
    });
    await CreativeStore(state).update((data) {
      data['plans'] = [global.data];
      data['activePlan'] = global.id;
    });
    final combined = await activeCapturePlan(state, projectId: 'A');
    expect(combined!.preset, isEmpty);
    expect(combined.starredOnly, isTrue);
    expect(
      (await activeCapturePlan(state, projectId: 'B'))!.preset,
      global.preset,
    );
  });

  test('only starred receives all originals and promotes once through native star update', () async {
    final (state, core, _) = receipts.fixture();
    final plan = CapturePlan({...receipts.plan().data, 'starredOnly': true});
    final photo = state.photos.first;
    final other = state.photos[1];
    final originalCount = state.photos.length;
    for (final original in state.photos) {
      await rememberCapturePlan(state, original, plan, projectId: 'A');
    }
    await resumeCapturePlans(state);
    expect(core.calls.where((call) => call.$1 == 'media.export'), isEmpty);
    expect(state.photos.length, originalCount);
    final revision = captureJobsRevision(state).value;
    state.acceptPhotoStars('', [photo.starKey]);
    await core.exportStarted.future.timeout(const Duration(seconds: 5));
    await resumeCapturePlans(state);
    state.acceptPhotoStars('', []);
    state.acceptPhotoStars('', [photo.starKey]);
    await promoteCaptureStars(state, {photo.starKey});
    await resumeCapturePlans(state);
    expect(captureJobsRevision(state).value, greaterThan(revision));
    final row = await captureJobForPhoto(state, photo.path, projectId: 'A');
    expect(row?['phase'], 'complete');
    expect(row?['output'], isNotEmpty);
    expect(
      (await captureJobForPhoto(state, other.path, projectId: 'A'))?['phase'],
      'awaitingStar',
    );
    expect(core.calls.where((call) => call.$1 == 'media.export').length, 1);
  });

  test('newly starred work runs directly after the in-flight export', () async {
    final (state, core, _) = receipts.fixture();
    final busy = state.photos.first, waiting = state.photos[1];
    final file = await File(busy.path)
        .copy('${File(busy.path).parent.path}/third.png');
    final chosen = Photo(file.path, 'third.png', busy.info);
    state.photos = [...state.photos, chosen];
    for (final original in state.photos) {
      await rememberCapturePlan(state, original, receipts.plan());
    }
    core.exportGate = Completer<void>();
    final worker = resumeCapturePlans(state);
    await core.exportStarted.future;
    await promoteCaptureStars(state, {chosen.starKey});
    core.exportGate!.complete();
    await worker;
    await resumeCapturePlans(state);
    final paths = core.calls
        .where((call) => call.$1 == 'media.export')
        .map((call) => call.$2['path']);
    expect(paths, [busy.path, chosen.path, waiting.path]);
  });

  test('retrying a stopped star-only job still waits for a star', () async {
    final (state, core, _) = receipts.fixture();
    final photo = state.photos.first;
    final plan = CapturePlan({...receipts.plan().data, 'starredOnly': true});
    await rememberCapturePlan(state, photo, plan);
    await changeCaptureJob(state, photo.path, retry: false);
    await changeCaptureJob(state, photo.path, retry: true);
    await resumeCapturePlans(state);
    expect(
      (await captureJobForPhoto(state, photo.path))?['phase'],
      'awaitingStar',
    );
    expect(core.calls.where((call) => call.$1 == 'media.export'), isEmpty);
    await expectLater(
      changeCaptureJob(state, photo.path, retry: true),
      throwsA(isA<AppFailure>()),
    );
  });

  test('reopening repairs a star saved before queue promotion', () async {
    final (previous, _, dir) = receipts.fixture();
    final photo = previous.photos.first;
    final plan = CapturePlan({...receipts.plan().data, 'starredOnly': true});
    await rememberCapturePlan(previous, photo, plan, projectId: 'A');
    final core = RestoredStarsCore()..root = dir.path;
    core.keys.add(photo.starKey);
    final restored = AppState(core)..photos = [...previous.photos];
    addTearDown(restored.dispose);
    await recoverCaptureJobs(restored);
    await resumeCapturePlans(restored);
    await recoverCaptureJobs(restored);
    await resumeCapturePlans(restored);
    expect(
      (await captureJobForPhoto(
        restored,
        photo.path,
        projectId: 'A',
      ))?['phase'],
      'complete',
    );
    expect(core.calls.where((call) => call.$1 == 'media.export').length, 1);
  });

  test(
    'replayed legacy receipt retains its token and exports once per project',
    () async {
      final (state, core, _) = receipts.fixture();
      final photo = state.photos.first;
      final value = receipts.plan();
      await rememberCapturePlan(state, photo, value);
      final before = await captureJobForPhoto(state, photo.path);
      await rememberCapturePlan(state, photo, value, projectId: 'A');
      final adopted = await captureJobForPhoto(
        state,
        photo.path,
        projectId: 'A',
      );
      expect(adopted?['token'], before?['token']);
      expect(adopted?['jobKey'], photo.path);
      expect(
        await captureJobForPhoto(state, photo.path, projectId: 'B'),
        isNull,
      );
      await rememberCapturePlan(state, photo, value, projectId: 'B');
      await rememberCapturePlan(state, photo, value, projectId: 'A');
      await resumeCapturePlans(state);
      expect(core.calls.where((call) => call.$1 == 'media.export').length, 2);
      expect(
        (await captureJobForPhoto(state, photo.path, projectId: 'B'))?['token'],
        isNot(before?['token']),
      );
    },
  );
}
