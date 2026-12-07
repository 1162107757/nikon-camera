import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/camera_workbench_preset.dart';
import 'package:huevia/domain.dart';

class _DraftCore extends HueviaCore {
  Json? request;
  bool hasDraft = false;

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    expect(operation, 'draft.save');
    request = payload;
    return {'skipped': hasDraft};
  }
}

const photo = Photo('/originals/new.jpg', 'New', {});
const preset = CameraWorkbenchPreset(
  sourcePath: '/originals/previous.jpg',
  id: 'preset-id',
  name: '预设',
  strength: 63,
);

void main() {
  test(
    'workbench saves a preset-only draft and respects a native skip',
    () async {
      final core = _DraftCore();
      final state = AppState(core);
      addTearDown(state.dispose);

      expect(
        await applyCameraWorkbenchPreset(state, '', photo, preset),
        isTrue,
      );
      expect(core.request, {
        'owner': '',
        'path': photo.path,
        'ifAbsent': true,
        'presetSourcePath': preset.sourcePath,
        'recipe': {
          ...Recipe().data,
          'presetId': preset.id,
          'strength': preset.strength,
        },
      });
      core.hasDraft = true;
      expect(
        await applyCameraWorkbenchPreset(state, '', photo, preset),
        isFalse,
      );
    },
  );

  test(
    'a pending draft settles before application and retired work is skipped',
    () async {
      final core = _DraftCore();
      final state = AppState(core);
      addTearDown(state.dispose);
      final write = Completer<void>();
      final closing = core.queueClosingDraft(
        photo.path,
        '',
        () => write.future,
      );
      var current = true;

      final applying = applyCameraWorkbenchPreset(
        state,
        '',
        photo,
        preset,
        isCurrent: () => current,
      );
      await Future<void>.delayed(Duration.zero);
      expect(core.request, isNull);
      current = false;
      write.complete();
      await closing;
      expect(await applying, isFalse);
      expect(core.request, isNull);
    },
  );
}
