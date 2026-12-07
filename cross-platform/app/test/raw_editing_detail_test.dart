import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huevia/domain.dart';
import 'package:huevia/editing_detail_preview.dart';
import 'package:huevia/raw_develop.dart';
import 'package:huevia/theme.dart';
import 'package:path/path.dart' as p;

import 'raw_realtime_preview_test.dart' show RealtimeRawCore, RealtimeRawState;

class _DetailCall {
  _DetailCall(this.operation, this.payload, this.job);
  final String operation;
  final Json payload;
  final String? job;
  final result = Completer<Json>();
}

/// Native pixels are mocked; the actual RAW widget, transform, queue and shared
/// HD controller run. Device integration separately verifies native ROI pixels.
class _DetailRawCore extends RealtimeRawCore {
  _DetailRawCore() {
    // SharedRuntime returns a canonical root. macOS temp paths may otherwise
    // use /var while resolveSymbolicLinks returns /private/var, which correctly
    // fails the controller's strict file-ownership guard.
    root = Directory(root).resolveSymbolicLinksSync();
  }
  final details = <_DetailCall>[];
  bool holdFull = false;
  int detailSerial = 0;

  @override
  Json image() => {
    ...super.image(),
    'width': 1280,
    'height': 960,
    'sourceSha': 'a' * 64,
  };

  Json full() {
    final path = ownedImage();
    return {
      'path': path,
      'width': 6000,
      'height': 4500,
      'sourceSha': 'a' * 64,
      'detailToken': 'token-$detailSerial',
      'temporary': true,
      'fullResolution': true,
    };
  }

  String ownedImage() {
    final name = (++detailSerial).toString().padLeft(12, '0');
    final path = '$root/previews/00000000-0000-4000-8000-$name.png';
    File(path).writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP48OHDfwAJdAPQXHvArAAAAABJRU5ErkJggg==',
      ),
    );
    return path;
  }

  @override
  Future<Json> call(
    String operation, [
    Json payload = const {},
    String? jobId,
  ]) async {
    if (operation != 'media.rawDetail' && operation != 'media.detailTile') {
      return super.call(operation, payload, jobId);
    }
    operations.add(operation);
    final request = _DetailCall(
      operation,
      object(jsonDecode(jsonEncode(payload))),
      jobId,
    );
    details.add(request);
    if (operation == 'media.rawDetail') {
      return holdFull ? request.result.future : full();
    }
    return {
      'path': ownedImage(),
      'width': 1,
      'height': 1,
      'sourceWidth': 6000,
      'sourceHeight': 4500,
      'sourceSha': payload['expectedSourceSha'],
      'detailToken': payload['detailToken'],
      'region': payload['region'],
      'temporary': true,
    };
  }
}

Future<void> _io(WidgetTester tester, [int turns = 8]) async {
  for (var i = 0; i < turns; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(ready(), isTrue, reason: reason);
}

bool _installedRequest(
  EditingDetailPreviewController controller,
  _DetailCall request,
) {
  if (request.operation != 'media.detailTile' || controller.tile == null) {
    return false;
  }
  final region = object(request.payload['region']);
  return controller.tile!.region ==
      Rect.fromLTRB(
        (region['left'] as num).toDouble(),
        (region['top'] as num).toDouble(),
        (region['right'] as num).toDouble(),
        (region['bottom'] as num).toDouble(),
      );
}

Future<({_DetailRawCore core, RealtimeRawState state})> _open(
  WidgetTester tester, {
  bool withReference = false,
}) async {
  tester.view.physicalSize = const Size(500, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final core = _DetailRawCore();
  final current = RealtimeRawState(core)..owner('alice');
  await tester.pumpWidget(
    MaterialApp(
      theme: hueviaTheme(Brightness.dark),
      home: RawDevelopPage(
        state: current,
        photo: Photo('${core.root}/source.nef', '高清.NEF', {
          'raw': true,
          'lastDevelopment': {
            'appearance': 'RAW_RENDER',
            'appearanceVersion': 1,
          },
          if (withReference)
            'rawJpegReference': {
              'relativePath': 'originals/reference.jpg',
              'sha256': 'b' * 64,
              'sourceSha': 'a' * 64,
              'name': '同次拍摄.jpg',
            },
        }),
      ),
    ),
  );
  await _io(tester);
  expect(find.byType(EditingDetailTileLayer), findsOneWidget);
  return (core: core, state: current);
}

Future<void> _close(WidgetTester tester, RealtimeRawState state) async {
  await tester.pumpWidget(const SizedBox());
  await _io(tester);
  state.dispose();
  tester.binding.imageCache.clear();
  tester.binding.imageCache.clearLiveImages();
}

Future<void> _zoom(
  WidgetTester tester,
  double factor, {
  double x = 0,
  double y = 0,
}) async {
  final viewer = tester.widget<InteractiveViewer>(
    find.byType(InteractiveViewer),
  );
  viewer.transformationController!.value = Matrix4.identity()
    ..translateByDouble(x, y, 0, 1)
    ..scaleByDouble(factor, factor, 1, 1);
  await _io(tester);
}

void main() {
  testWidgets(
    'RAW real viewport requests ROI detail, preserves the ordinary frame and reuses the full file while panning',
    (tester) async {
      final f = await _open(tester, withReference: true), core = f.core;
      expect(
        core.details,
        isEmpty,
        reason: 'Fit preview has sufficient actual pixels at DPR 1',
      );
      final ordinaryFinder = find.byWidgetPredicate(
        (widget) => widget is Image && widget.semanticLabel == 'RAW 显影预览',
      );
      final ordinary = tester.widget<Image>(ordinaryFinder).image;
      await _zoom(tester, 2, x: -180);
      final controller = tester
          .widget<EditingDetailTileLayer>(find.byType(EditingDetailTileLayer))
          .controller;
      await _until(
        tester,
        () =>
            core.details.isNotEmpty &&
            _installedRequest(controller, core.details.last),
        'The 2x RAW viewport must install its native tile before panning',
      );
      expect(
        core.details.where((call) => call.operation == 'media.rawDetail'),
        hasLength(1),
      );
      final firstTile = core.details.last;
      expect(firstTile.operation, 'media.detailTile');
      final region = object(firstTile.payload['region']);
      expect(region['left'], greaterThan(0));
      expect(region['right'], lessThan(1));
      expect(firstTile.payload['maxEdge'], lessThanOrEqualTo(2048));
      expect(tester.widget<Image>(ordinaryFinder).image, ordinary);
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .getMaxScaleOnAxis(),
        2,
      );
      final beforePan = core.details.length;
      await _zoom(tester, 2, x: -350);
      await _until(
        tester,
        () =>
            core.details.length > beforePan &&
            _installedRequest(controller, core.details.last),
        'Panning must request and install a new ROI from the same full RAW frame',
      );
      expect(
        core.details.where((call) => call.operation == 'media.rawDetail'),
        hasLength(1),
      );
      expect(
        core.details.last.payload['region'],
        isNot(firstTile.payload['region']),
      );
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .maxScale,
        32,
      );
      final beforeClose = core.details.length;
      await _zoom(tester, 32, x: -6400, y: -5000);
      await _until(
        tester,
        () =>
            core.details.length > beforeClose &&
            _installedRequest(controller, core.details.last),
        'The actual 32x transform must request and install its own ROI, not reuse the earlier 2x request',
      );
      final closeRegion = object(core.details.last.payload['region']);
      expect(
        (closeRegion['right'] as num) - (closeRegion['left'] as num),
        lessThan(.06),
      );
      expect(
        core.details.where((call) => call.operation == 'media.rawDetail'),
        hasLength(1),
      );
      expect(core.operations, isNot(contains('media.rawDevelop')));
      expect(core.operations, isNot(contains('draft.save')));
      expect(tester.takeException(), isNull);
      await _close(tester, f.state);
    },
  );

  testWidgets(
    'RAW changing settings cancels held HD immediately and resumes only after its final frozen preview',
    (tester) async {
      final f = await _open(tester, withReference: true), core = f.core;
      core.holdFull = true;
      await _zoom(tester, 2, x: -180);
      final initialFull = core.details.single;
      expect(object(initialFull.payload['settings'])['exposure'], 0);
      expect(initialFull.payload['reference'], {
        'path': p.join(core.root, 'originals', 'reference.jpg'),
        'sha256': 'b' * 64,
        'sourceSha': 'a' * 64,
      });
      final sliderFinder = find.byWidgetPredicate(
        (widget) => widget is Slider && widget.min == -50 && widget.max == 50,
      );
      await tester.scrollUntilVisible(sliderFinder, 180);
      final slider = tester.widget<Slider>(sliderFinder);
      core.hold = true;
      slider.onChanged!(10);
      expect(
        core.cancelled,
        contains(initialFull.job),
        reason: 'Cancel precedes waiting for the next ordinary native frame',
      );
      await tester.pump();
      final interactive = core.calls.last;
      slider.onChangeEnd!(10);
      interactive.result.complete(core.image());
      await _io(tester);
      await _until(
        tester,
        () =>
            !identical(core.calls.last, interactive) &&
            object(core.calls.last.payload['settings'])['quality'] == 3,
        'The final preview must actually start before releasing its held result',
      );
      expect(core.details, hasLength(1));
      final finalPreview = core.calls.last;
      expect(finalPreview.exposure, 10);
      expect(object(finalPreview.payload['settings'])['quality'], 3);
      final staleFull = core.full();
      initialFull.result.complete(staleFull);
      await _io(tester);
      expect(
        core.details,
        hasLength(1),
        reason: 'A cancelled full result cannot install while final preview is pending',
      );
      core.holdFull = false;
      finalPreview.result.complete(core.image());
      await _io(tester, 14);
      final latest = core.details.lastWhere(
        (call) => call.operation == 'media.rawDetail',
      );
      expect(object(latest.payload['settings'])['exposure'], 10);
      expect(latest.payload['reference'], initialFull.payload['reference']);
      expect(latest.payload['expectedSourceSha'], 'a' * 64);
      expect(
        find.byType(LinearProgressIndicator),
        findsNothing,
        reason: 'Ordinary previews with an installed frame keep the progress bar hidden',
      );
      expect(tester.takeException(), isNull);
      await _close(tester, f.state);
    },
  );

  testWidgets(
    'RAW owner leave and return rejects held HD and disposes its late private file',
    (tester) async {
      final f = await _open(tester), core = f.core;
      core.holdFull = true;
      await _zoom(tester, 2);
      final held = core.details.single;
      final controller = tester
          .widget<EditingDetailTileLayer>(find.byType(EditingDetailTileLayer))
          .controller;
      f.state.owner('bob');
      f.state.owner('alice');
      expect(core.cancelled, contains(held.job));
      final late = core.full();
      held.result.complete(late);
      await _until(
        tester,
        () =>
            !File(late['path'] as String).existsSync() &&
            controller.ownedFileCount == 0,
        'The retired owner request must finish and delete its late private file',
      );
      expect(core.details, hasLength(1));
      expect(find.byType(EditingDetailTileLayer), findsNothing);
      expect(File(late['path'] as String).existsSync(), isFalse);
      expect(tester.takeException(), isNull);
      await _close(tester, f.state);
    },
  );
}
