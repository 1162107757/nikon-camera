import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/raw_appearance.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/photo_format.dart';

void main() {
  test('Sensor RAW with camera reference is default; old JPEG grades stay separate', () {
    expect(rawAppearanceSettings(null), rawCameraReferenceSettings);
    expect(
      rawAppearanceSettings({'colorMode': 'CAMERA_JPEG', 'exposure': 10}),
      rawCameraReferenceSettings,
    );
    final state = AppState(HueviaCore());
    final raw = Photo('/original.NEF', 'original.NEF', {'raw': true});
    final old = Photo('/old.jpg', 'old.jpg', {
      'rawSource': raw.path,
      'development': {'colorMode': 'CAMERA_JPEG'},
      'rawColorStatus': '相机 JPEG 色彩 · 近似还原',
    });
    state.photos = [raw, old];
    final jpegOnly = Photo('/jpeg-only.jpg', 'jpeg-only.jpg', {
      'rawSource': raw.path,
      'development': {...cameraOriginalSettings},
      'rawColorStatus': cameraOriginalAppearance,
      'editingBase': 'CAMERA_JPEG',
    });
    state.photos.add(jpegOnly);
    expect(state.workingPhotoFor(raw), isNull);
    final exact = Photo('/new.jpg', 'new.jpg', {
      'rawSource': raw.path,
      'development': {...rawCameraReferenceSettings},
      'rawColorStatus': rawCameraReferenceAppearance,
      'editingBase': 'RAW_LINEAR_16',
    });
    state.photos.add(exact);
    expect(state.workingPhotoFor(raw), same(exact));
    expect(old.info['development'], {'colorMode': 'CAMERA_JPEG'});
    state.dispose();
  });
  test('Explicit new RAW development is retained, camera mode drops hidden controls', () {
    final raw = {
      'appearance': rawRenderAppearance,
      'appearanceVersion': 1,
      'colorMode': 'NEUTRAL',
      'exposure': -10,
    };
    expect(rawAppearanceSettings(raw), raw);
    expect(
      rawRequestSettings({...raw, 'appearance': cameraOriginalAppearance}),
      cameraOriginalSettings,
    );
    expect(rawRequestSettings(raw), raw);
    expect(
      rawRequestSettings({...raw, ...rawCameraReferenceSettings}),
      rawCameraReferenceSettings,
    );
  });
  test('Header identifies the actual JPEG editing base and preserved NEF', () {
    expect(
      photoEditorFormatLabel(
        filePath: '/base.jpg',
        name: 'photo.jpg',
        rawSourcePath: '/original.NEF',
        cameraOriginal: true,
      ),
      'JPG · 机内效果 · 来源 NEF',
    );
    expect(
      photoEditorFormatLabel(
        filePath: '/carrier.jpg',
        name: 'photo.jpg',
        rawSourcePath: '/original.NEF',
        rawReference: true,
      ),
      'NEF · RAW 编辑 · 机内基准',
    );
  });
}
