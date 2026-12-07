import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/raw_appearance.dart';
import 'package:huevia/raw_develop.dart';
import 'package:huevia/theme.dart';
import 'package:integration_test/integration_test.dart';

import 'copy_adjustments_native_test.dart' show pixelHash;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'NEF camera reference keeps sensor RAW latitude through editor and export',
    (tester) async {
      final core = HueviaCore();
      await core.initialize();
      final source = File('${core.root}/originals/nef-camera-tone.NEF');
      final reference = File('${core.root}/originals/nef-camera-reference.jpg');
      final rawSha = sha256.convert(await source.readAsBytes()).toString();
      final cameraSha = sha256
          .convert(await reference.readAsBytes())
          .toString();
      final rawInfo = await core.call('media.info', {'path': source.path});
      final raw = Photo(source.path, '0A191A5B_001_1.NEF', rawInfo);
      final state = AppState(core)..photos = [raw];
      final originalDraft = await core.call('draft.load', {
        'path': source.path,
        'owner': '',
      });
      Photo? opened;
      final disposable = <File>[];
      final versions = <String>[];
      Json? exportSession;
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: hueviaTheme(Brightness.dark),
            home: RawDevelopPage(
              state: state,
              photo: raw,
              automaticallyEdit: true,
              onDeveloped: (photo, _) => opened = photo,
            ),
          ),
        );
        final end = DateTime.now().add(const Duration(seconds: 45));
        while (opened == null && DateTime.now().isBefore(end)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }
        expect(opened, isNotNull);
        final working = opened!;
        expect(working.info['rawColorStatus'], rawCameraReferenceAppearance);
        expect(working.info['editingBase'], 'RAW_LINEAR_16');
        expect(working.info['development'], rawCameraReferenceSettings);
        expect(
          await pixelHash(await File(working.path).readAsBytes()),
          await pixelHash(await reference.readAsBytes()),
        );
        final carrierSha = sha256
            .convert(await File(working.path).readAsBytes())
            .toString();
        expect(
          carrierSha,
          isNot(cameraSha),
        ); // Separate identity from the old JPEG workflow.
        expect(working.info['width'], 6048);
        expect(working.info['height'], 4024);
        expect(state.workingPhotoFor(raw)?.path, working.path);

        Future<Json> render(String path, Json recipe) async {
          final identity = await core.call('draft.load', {
            'owner': '',
            'path': path,
          });
          final result = await core.call('media.reviewPreview', {
            'owner': '',
            'path': path,
            'recipe': recipe,
            'snapshot': true,
            'expectedSourceSha': identity['sourceSha'],
            'maxEdge': 1280,
          });
          disposable.add(File(result['path'] as String));
          return result;
        }

        final neutral = Recipe().data;
        final preview = await render(working.path, neutral);
        final referencePreview = await render(reference.path, neutral);
        expect(
          await pixelHash(await File(preview['path'] as String).readAsBytes()),
          await pixelHash(
            await File(referencePreview['path'] as String).readAsBytes(),
          ),
        );

        final sourceDraft = await core.call('draft.load', {
          'owner': '',
          'path': working.path,
        });
        final exportPayload = <String, dynamic>{
          'owner': '',
          'path': working.path,
          'recipe': neutral,
          'size': 'full',
          'snapshot': true,
          'expectedSourceSha': sourceDraft['sourceSha'],
        };
        final unchanged = await core.call('media.export', exportPayload);
        versions.add(unchanged['id'] as String);
        expect(unchanged['sha256'], carrierSha);
        expect(
          sha256
              .convert(await File(unchanged['path'] as String).readAsBytes())
              .toString(),
          carrierSha,
        );
        expect(unchanged['exportSpec'], startsWith('camera-jpeg-v1:'));
        exportSession = await core.call('media.exportPreview', exportPayload);
        expect(exportSession['sha256'], carrierSha);
        expect(exportSession['exportSpec'], unchanged['exportSpec']);
        await core.call('media.exportPreviewClose', {
          'id': exportSession['id'],
          'owner': '',
        });
        exportSession = null;

        final edited = Recipe()
          ..setValue(1, -10)
          ..setValue(3, -60); // RAW exposure and highlight recovery
        final editedPreview = await render(working.path, edited.data);
        final editedReference = await render(reference.path, edited.data);
        expect(
          await pixelHash(
            await File(editedPreview['path'] as String).readAsBytes(),
          ),
          isNot(
            await pixelHash(
              await File(editedReference['path'] as String).readAsBytes(),
            ),
          ),
        );
        expect(
          await pixelHash(
            await File(editedPreview['path'] as String).readAsBytes(),
          ),
          isNot(
            await pixelHash(
              await File(preview['path'] as String).readAsBytes(),
            ),
          ),
        );
        final editedExport = await core.call('media.export', {
          ...exportPayload,
          'recipe': edited.data,
        });
        versions.add(editedExport['id'] as String);
        expect(editedExport['exportSpec'], startsWith('jpeg-srgb-v1:'));
        expect(editedExport['sha256'], isNot(cameraSha));
        final referenceDraft = await core.call('draft.load', {
          'owner': '',
          'path': reference.path,
        });
        final referenceExport = await core.call('media.export', {
          ...exportPayload,
          'path': reference.path,
          'recipe': edited.data,
          'expectedSourceSha': referenceDraft['sourceSha'],
        });
        versions.add(referenceExport['id'] as String);
        expect(
          await pixelHash(
            await File(editedExport['path'] as String).readAsBytes(),
          ),
          isNot(
            await pixelHash(
              await File(referenceExport['path'] as String).readAsBytes(),
            ),
          ),
        );
        expect(
          await core.call('draft.load', {'owner': '', 'path': source.path}),
          originalDraft,
        );
        expect(sha256.convert(await source.readAsBytes()).toString(), rawSha);
        expect(
          sha256.convert(await reference.readAsBytes()).toString(),
          cameraSha,
        );
        final missingJpeg = File('${core.root}/originals/no-camera.dng');
        expect(missingJpeg.existsSync(), true);
        await expectLater(
          core.call('media.rawDevelop', {
            'owner': '',
            'path': missingJpeg.path,
            'settings': rawCameraReferenceSettings,
          }),
          throwsA(
            isA<AppFailure>().having(
              (error) => error.message,
              'clear unavailable-camera-JPEG error',
              contains('机内 JPEG'),
            ),
          ),
        );
        final explicitRaw = await core.call('media.rawDevelop', {
          'owner': '',
          'path': missingJpeg.path,
          'settings': {
            'appearance': rawRenderAppearance,
            'appearanceVersion': 1,
            'colorMode': 'NEUTRAL',
          },
        });
        disposable.add(File(explicitRaw['path'] as String));
        expect(explicitRaw['settings']['appearance'], rawRenderAppearance);
        expect(explicitRaw['rawColorStatus'], contains('中性'));
        expect(editedPreview['rawWorkingBits'], 16);
        expect(editedPreview['rawControlsApplied'], true);
        final workspaces = await Directory(
          '${core.root}/reference-raw-workspaces',
        ).list().where((e) => e.path.endsWith('.h16')).toList();
        expect(workspaces, isNotEmpty);
        final cache = File(workspaces.first.path);
        final bytes = await cache.open();
        final header = await bytes.read(72);
        expect(utf8.decode(header.sublist(0, 8)), 'HVRF1601');
        final samples = await bytes.read(1024 * 1024);
        await bytes.close();
        final levels = <int>{};
        for (var i = 0; i + 1 < samples.length; i += 2) {
          levels.add(samples[i] | samples[i + 1] << 8);
        }
        expect(
          levels.length,
          greaterThan(256),
          reason: 'Sensor workspace must not be an 8-bit JPEG expansion',
        );
        final detail = await core.call('media.detailRender', {
          ...exportPayload,
          'recipe': edited.data,
        });
        disposable.add(File(detail['path'] as String));
        expect(
          await pixelHash(await File(detail['path'] as String).readAsBytes()),
          await pixelHash(
            await File(editedExport['path'] as String).readAsBytes(),
          ),
        );
        final hidden = File('${source.path}.test-held');
        await source.rename(hidden.path);
        try {
          await expectLater(
            render(working.path, edited.data),
            throwsA(isA<AppFailure>()),
          );
        } finally {
          await hidden.rename(source.path);
        }
        final report = <String, dynamic>{
          'sourceSha256': rawSha,
          'cameraJpegSha256': cameraSha,
          'editingBase': working.info['editingBase'],
          'width': 6048,
          'height': 4024,
          'defaultReferencePixelsExact': true,
          'editorPreviewPixelExact': true,
          'unchangedExportByteExact': true,
          'exportPreviewByteExact': true,
          'editedPreviewUsesSensorRaw': true,
          'editedExportUsesSensorRaw': true,
          'detailEqualsExport': true,
          'sensorBits': 16,
          'sensorSampleLevels': levels.length,
          'missingSensorFailsInsteadOfJpegFallback': true,
          'rawUnchanged': true,
          'rawDraftUnchanged': true,
          'missingCameraJpegFailsClearly': true,
          'explicitRawDevelopmentRetained': true,
          'defaultPreview': base64Encode(
            await File(preview['path'] as String).readAsBytes(),
          ),
          'editedPreview': base64Encode(
            await File(editedPreview['path'] as String).readAsBytes(),
          ),
        };
        binding.reportData = report;
        debugPrint(
          'HUEVIA_REFERENCE_RAW=${jsonEncode({...report}
            ..remove('defaultPreview')
            ..remove('editedPreview'))}',
        );
      } finally {
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        if (exportSession != null) {
          await core.call('media.exportPreviewClose', {
            'id': exportSession['id'],
            'owner': '',
          });
        }
        for (final file in disposable) {
          if (await file.exists()) await file.delete();
        }
        for (final id in versions.toSet()) {
          await core.call('version.delete', {'owner': '', 'id': id});
        }
        state.dispose();
      }
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
