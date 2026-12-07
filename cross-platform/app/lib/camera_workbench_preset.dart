import 'domain.dart';

/// The preset and strength chosen when automatic application is enabled.
class CameraWorkbenchPreset {
  const CameraWorkbenchPreset({
    required this.sourcePath,
    required this.id,
    required this.name,
    required this.strength,
  });

  final String sourcePath, id, name;
  final int strength;
}

/// Installs only the selected preset on a newly received photo without a draft.
/// The original file and any existing edits stay intact.
Future<bool> applyCameraWorkbenchPreset(
  AppState state,
  String owner,
  Photo photo,
  CameraWorkbenchPreset preset, {
  bool Function()? isCurrent,
}) async {
  bool allowed() =>
      (state.session['user']?['id'] as String? ?? '') == owner &&
      state.session['logoutPending'] != true &&
      (isCurrent?.call() ?? true);

  if (!allowed() ||
      preset.id.isEmpty ||
      preset.strength <= 0 ||
      preset.sourcePath == photo.path) {
    return false;
  }
  await state.core.waitForClosingDraft(photo.path, owner);
  if (!allowed()) return false;
  final saved = await state.core.call('draft.save', {
    'owner': owner,
    'path': photo.path,
    'ifAbsent': true,
    'presetSourcePath': preset.sourcePath,
    'recipe': {
      ...Recipe().data,
      'presetId': preset.id,
      'strength': preset.strength,
    },
  });
  return saved['skipped'] != true;
}
