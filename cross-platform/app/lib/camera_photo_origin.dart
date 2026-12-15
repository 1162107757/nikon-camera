import 'domain.dart';

final _cameraHash = RegExp(r'^[a-f0-9]{64}$');

/// Attach provenance only after the receiving path validates the camera receipt.
Json receivedCameraPhotoInfo(
  Json info, {
  required Object? cameraId,
  required Object? descriptor,
  required Object? storage,
  required bool trusted,
  Object? capturedAt,
}) {
  if (cameraId is! String ||
      !_cameraHash.hasMatch(cameraId) ||
      descriptor is! String ||
      !_cameraHash.hasMatch(descriptor) ||
      storage is! num) {
    return info;
  }
  return {
    ...info,
    'cameraSource': {
      'cameraId': cameraId,
      'descriptor': descriptor,
      'storage': storage,
      'trusted': trusted,
      if (capturedAt is String && capturedAt.isNotEmpty)
        'capturedAt': capturedAt,
      'receivedAt': DateTime.now().millisecondsSinceEpoch,
    },
  };
}
