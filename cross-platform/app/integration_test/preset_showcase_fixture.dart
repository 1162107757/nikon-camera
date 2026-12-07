import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/preset_showcase_compare.dart';

import 'preset_preview_fixtures.dart';

Future<void> runPresetShowcaseFixture(
  HueviaCore core,
  WidgetTester tester, {
  Future<void> Function(String name)? capture,
}) async {
  final directory = await Directory(
    '${core.root}/np3-preview-qa-${DateTime.now().microsecondsSinceEpoch}',
  ).create();
  final added = <String>[];
  final representatives = <Json>[];
  final verifiedSha = <String>[];
  var decodedDetails = 0;
  try {
    for (final fixture in presetPreviewFixtures) {
      final bytes = base64Decode(fixture['data'] as String);
      final sha = fixture['sha256'] as String;
      expect(sha256.convert(bytes).toString(), sha);
      final source = File('${directory.path}/$sha.NP3');
      await source.writeAsBytes(bytes, flush: true);
      final result = await core.call('library.import', {
        'owner': '',
        'path': source.path,
        'name': '${fixture['name']}.NP3',
      });
      final record = object(result['record']);
      expect(record['id'], sha);
      if (result['added'] == true) added.add(sha);
      final inspected = await core.call('library.inspect', {'id': sha});
      expect(
        inspected['previewSupported'],
        true,
        reason: fixture['name'] as String,
      );
      final effect = await core.call('media.showcase', {
        'owner': '',
        'id': sha,
        'category': fixture['category'],
        'original': false,
        'edge': 480,
      });
      final path = effect['path'] as String;
      expect(path.startsWith('${core.root}/'), true);
      final encoded = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(encoded);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, greaterThan(0));
      expect(frame.image.height, greaterThan(0));
      expect(frame.image.width, lessThanOrEqualTo(480));
      expect(frame.image.height, lessThanOrEqualTo(480));
      frame.image.dispose();
      codec.dispose();
      expect(sha256.convert(await source.readAsBytes()).toString(), sha);
      expect(inspected['model'], 'np3-0310-encoded-hsl-zones-spatial-v6');
      verifiedSha.add(sha);
      if ((fixture['name'] as String).startsWith('Vista 200')) {
        representatives.add({...record, 'category': fixture['category']});
      }
      debugPrint('NP3 showcase native verified ${fixture['name']}');
    }
    expect(representatives.length, 2);
    var imageIndex = 0;
    for (final record in representatives) {
      final preset = Preset(record);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(title: Text(preset.name)),
            body: PresetShowcaseCompare(core: core, preset: preset, owner: ''),
          ),
        ),
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 45),
      );
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (true) {
        final images = tester
            .widgetList<RawImage>(find.byType(RawImage))
            .toList();
        if (images.length >= 2 &&
            images.every((image) => image.image != null)) {
          break;
        }
        if (DateTime.now().isAfter(deadline)) {
          fail(
            'The original and effect files did not decode into visible images',
          );
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('重试预览'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(Image), findsWidgets);
      expect(tester.takeException(), isNull);
      decodedDetails++;
      await capture?.call('np3-preview-${++imageIndex}');
    }
    debugPrint('NP3 showcase native details verified 2');
    expect(verifiedSha, hasLength(58));
    expect(decodedDetails, 2);
    await File('${core.root}/np3-preview-native-verification.json').writeAsString(
      jsonEncode({
        'verifiedFiles': verifiedSha.length,
        'decodedDetails': decodedDetails,
        'presetSha256': verifiedSha..sort(),
        'model': 'np3-0310-encoded-hsl-zones-spatial-v6',
      }),
      flush: true,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  } finally {
    for (final id in added) {
      await core.call('library.remove', {'owner': '', 'id': id});
    }
    await directory.delete(recursive: true);
  }
}
