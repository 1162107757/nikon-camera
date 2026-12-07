const cameraOriginalAppearance = 'CAMERA_ORIGINAL';
const rawRenderAppearance = 'RAW_RENDER';
const rawCameraReferenceAppearance = 'RAW_CAMERA_REFERENCE';
const rawCameraReferenceSettings = <String, dynamic>{
  'appearance': rawCameraReferenceAppearance,
  'appearanceVersion': 1,
};
const cameraOriginalSettings = <String, dynamic>{
  'appearance': cameraOriginalAppearance,
  'appearanceVersion': 1,
};

/// JPEG-only carriers from 311 and old fitted developments retain their edits,
/// but cannot be reused as sensor-backed RAW working sources.
Map<String, dynamic> rawAppearanceSettings(Object? saved) {
  if (saved is Map && saved['appearance'] == rawRenderAppearance) {
    return {...Map<String, dynamic>.from(saved), 'appearanceVersion': 1};
  }
  return {...rawCameraReferenceSettings};
}

bool isCameraOriginalSettings(Map<String, dynamic> settings) =>
    settings['appearance'] == cameraOriginalAppearance ||
    settings['appearance'] == rawCameraReferenceAppearance;

Map<String, dynamic> rawRequestSettings(Map<String, dynamic> controls) =>
    controls['appearance'] == rawCameraReferenceAppearance
    ? {...rawCameraReferenceSettings}
    : isCameraOriginalSettings(controls)
    ? {...cameraOriginalSettings}
    : {...controls, 'appearance': rawRenderAppearance, 'appearanceVersion': 1};
