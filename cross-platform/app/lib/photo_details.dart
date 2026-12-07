import 'package:flutter/material.dart';

import 'domain.dart';
import 'photo_format.dart';
import 'widgets.dart';

class PhotoDetails {
  const PhotoDetails(this.name, this.values, {this.path = '', this.rawSource});

  final String name, path;
  final Json values;
  final PhotoDetails? rawSource;

  factory PhotoDetails.camera(Json row) =>
      PhotoDetails(row['name'] as String? ?? '相机照片', row);

  factory PhotoDetails.local(Photo photo) =>
      PhotoDetails(photo.name, photo.info, path: photo.path);

  String get fileSummary {
    final label = photoFormatLabel(filePath: path, name: name);
    final format = switch (label) {
      'JPG' => 'JPEG',
      '照片' when values['raw'] == true => 'RAW',
      _ => label,
    };
    final bytes = _number('bytes'),
        width = _number('width'),
        height = _number('height');
    return [
      if (format != '照片') format,
      if (bytes != null && bytes > 0) _size(bytes),
      if (width != null && height != null && width > 0 && height > 0)
        '${width.toInt()} × ${height.toInt()}',
    ].join(' · ');
  }

  String get exposureSummary {
    final aperture = _number('aperture'), seconds = _number('exposureSeconds');
    final iso = _number('iso');
    return [
      if (seconds != null && seconds > 0) _shutter(seconds),
      if (aperture != null && aperture > 0) 'f/${_decimal(aperture)}',
      if (iso != null && iso > 0) 'ISO ${iso.round()}',
    ].join('  ·  ');
  }

  num? _number(String key) => switch (values[key]) {
    final num value when value.isFinite => value,
    _ => null,
  };

  String? _text(String key) => switch (values[key]) {
    final String value when value.trim().isNotEmpty => value.trim(),
    _ => null,
  };
}

Future<PhotoDetails> readPhotoDetails(
  AppState state,
  Photo photo,
  String owner,
) async {
  Future<Json> read(String path) async {
    try {
      return await state.core.call('media.photoDetails', {
        'path': path,
        'owner': owner,
      });
    } catch (_) {
      return {};
    }
  }

  final source = photo.info['rawSource'];
  final hasSource =
      source is String && source.isNotEmpty && source != photo.path;
  final results = await Future.wait([
    read(photo.path),
    if (hasSource) read(source),
  ]);
  final values = {...photo.info, ...results.first};
  PhotoDetails? rawSource;
  if (hasSource && results.last.isNotEmpty) {
    final raw = results.last;
    final associated = state.photos
        .where((item) => item.path == source)
        .firstOrNull;
    rawSource = PhotoDetails(associated?.name ?? '', raw, path: source);
    for (final key in [
      'make',
      'model',
      'lens',
      'aperture',
      'exposureSeconds',
      'iso',
      'focalLength',
      'equivalentFocalLength',
      'exposureBias',
      'exposureProgram',
      'exposureMode',
      'meteringMode',
      'whiteBalance',
      'flash',
      'artist',
      'copyright',
    ]) {
      if (raw[key] != null) values[key] = raw[key];
    }
    if (_captureTime(raw['capturedAt']) != null) {
      values['capturedAt'] = raw['capturedAt'];
      values['timeZone'] = raw['timeZone'];
    }
    if (raw['hasLocation'] == true) {
      for (final key in ['hasLocation', 'latitude', 'longitude', 'altitude']) {
        values[key] = raw[key];
      }
    }
  }
  return PhotoDetails(
    photo.name,
    values,
    path: photo.path,
    rawSource: rawSource,
  );
}

Future<void> showPhotoDetails(
  BuildContext context, {
  required PhotoDetails initial,
  Future<PhotoDetails?>? details,
  AppState? state,
  String? owner,
  bool camera = false,
}) => hueDialog<void>(
  context: context,
  builder: (dialog) {
    Widget content() => FutureBuilder<PhotoDetails?>(
      future: details,
      initialData: initial,
      builder: (context, snapshot) => _PhotoDetailsBody(
        snapshot.data ?? initial,
        loading: snapshot.connectionState == ConnectionState.waiting,
        cameraOnly: camera && identical(snapshot.data ?? initial, initial),
      ),
    );
    return AlertDialog(
      scrollable: true,
      title: const Text('照片信息'),
      content: state == null
          ? content()
          : ListenableBuilder(
              listenable: state,
              builder: (context, _) =>
                  (state.session['user']?['id'] as String? ?? '') == owner &&
                      state.session['logoutPending'] != true
                  ? content()
                  : const Text('账号已切换，请重新打开照片。'),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('完成'),
        ),
      ],
    );
  },
);

class _PhotoDetailsBody extends StatelessWidget {
  const _PhotoDetailsBody(
    this.photo, {
    required this.loading,
    required this.cameraOnly,
  });

  final PhotoDetails photo;
  final bool loading, cameraOnly;

  @override
  Widget build(BuildContext context) {
    final number = photo._number, text = photo._text;
    final theme = Theme.of(context).textTheme;
    final aperture = number('aperture'), seconds = number('exposureSeconds');
    final iso = number('iso'), focal = number('focalLength');
    final bias = number('exposureBias'),
        equivalent = number('equivalentFocalLength');
    final model = text('model'), make = text('make'), lens = text('lens');
    final width = number('width'), height = number('height');
    final latitude = number('latitude'),
        longitude = number('longitude'),
        altitude = number('altitude');
    final time = _captureTime(photo.values['capturedAt']),
        tz = text('timeZone');
    final zone = tz != null && RegExp(r'^[+-]\d{2}:\d{2}$').hasMatch(tz)
        ? ' UTC$tz'
        : '';
    final exposure =
        _exposurePrograms[number('exposureProgram')] ??
        _exposureModes[number('exposureMode')];
    final metering = _meteringModes[number('meteringMode')];
    final whiteBalance = _whiteBalanceModes[number('whiteBalance')];
    final flash = number('flash');
    final colorSpace =
        text('colorSpace') ?? (number('exifColorSpace') == 1 ? 'sRGB' : null);
    final orientation = _orientations[number('orientation')];
    final bitDepth = number('bitDepth'),
        artist = text('artist'),
        copyright = text('copyright');
    final raw = photo.rawSource;
    final capture = [
      if (aperture != null && aperture > 0) 'f/${_decimal(aperture)}',
      if (seconds != null && seconds > 0) _shutter(seconds),
      if (iso != null && iso > 0) 'ISO ${iso.round()}',
      if (focal != null && focal > 0) '${_decimal(focal)} mm',
    ];
    final advanced = [
      if (colorSpace != null) ('色彩空间', colorSpace),
      if (bitDepth != null && bitDepth > 0) ('位深', '${bitDepth.toInt()} bit'),
      if (orientation != null) ('图像方向', orientation),
      if (artist != null) ('摄影师', artist),
      if (copyright != null) ('版权', copyright),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(photo.name, style: theme.titleMedium),
        if (photo.fileSummary.isNotEmpty)
          Text(photo.fileSummary, style: theme.bodyMedium),
        if (width != null && height != null && width > 0 && height > 0)
          Text(
            '${_decimal(width * height / 1000000)} MP · ${_ratio(width, height)}',
            style: theme.bodySmall,
          ),
        if (raw != null) ...[
          const SizedBox(height: 8),
          Text(
            [
              '关联 RAW 原片',
              if (raw.name.isNotEmpty) raw.name,
              raw.fileSummary,
            ].where((value) => value.isNotEmpty).join(' · '),
            style: theme.bodyMedium,
          ),
        ],
        if (loading)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(semanticsLabel: '正在读取照片信息'),
          ),
        if (cameraOnly && !loading)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('保存到应用相册后，可查看原片写入的拍摄参数。'),
          ),
        if (model != null ||
            make != null ||
            lens != null ||
            capture.isNotEmpty ||
            bias != null ||
            equivalent != null ||
            exposure != null ||
            metering != null ||
            whiteBalance != null ||
            flash != null) ...[
          const SizedBox(height: 18),
          Text('拍摄参数', style: theme.titleSmall),
          if (model != null || make != null)
            Text(model ?? make!, style: theme.bodyMedium),
          if (capture.isNotEmpty)
            Text(capture.join(' · '), style: theme.bodyMedium),
          if (lens != null) _row('镜头', lens),
          if (model != null &&
              make != null &&
              !model.toLowerCase().startsWith(make.toLowerCase()))
            _row('品牌', make),
          if (equivalent != null && equivalent > 0)
            _row('35 mm 等效焦距', '${_decimal(equivalent)} mm'),
          if (bias != null)
            _row('曝光补偿', '${bias > 0 ? '+' : ''}${_decimal(bias)} EV'),
          if (exposure != null) _row('拍摄模式', exposure),
          if (metering != null) _row('测光方式', metering),
          if (whiteBalance != null) _row('白平衡', whiteBalance),
          if (flash != null && flash >= 0)
            _row('闪光灯', flash.toInt().isOdd ? '已闪光' : '未闪光'),
        ],
        if (time != null ||
            latitude != null && longitude != null ||
            !loading && photo.values['hasLocation'] is bool) ...[
          const SizedBox(height: 18),
          Text('时间与位置', style: theme.titleSmall),
          if (time != null) _row('拍摄时间', '$time$zone'),
          if (latitude != null && longitude != null)
            _row(
              'GPS 坐标',
              '${latitude.toStringAsFixed(5)}, ${longitude.toStringAsFixed(5)}',
            )
          else if (!loading && photo.values['hasLocation'] is bool)
            Text(photo.values['hasLocation'] == true ? '原片含位置信息' : '原片无位置信息'),
          if (latitude != null && longitude != null && altitude != null)
            _row('海拔', '${_decimal(altitude)} m'),
        ],
        if (advanced.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            title: Text('更多文件信息', style: theme.titleSmall),
            children: [
              for (final (label, value) in advanced) _row(label, value),
            ],
          ),
      ],
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 2, child: Text(label)),
        const SizedBox(width: 12),
        Expanded(flex: 3, child: Text(value, textAlign: TextAlign.end)),
      ],
    ),
  );
}

String _decimal(num value, [int digits = 2]) =>
    value.toStringAsFixed(digits).replaceFirst(RegExp(r'\.?0+$'), '');

String _size(num bytes) {
  if (bytes >= 1000000000) return '${_decimal(bytes / 1000000000)} GB';
  if (bytes >= 1000000) return '${_decimal(bytes / 1000000)} MB';
  if (bytes >= 1000) return '${_decimal(bytes / 1000)} KB';
  return '${bytes.toInt()} B';
}

String _shutter(num seconds) {
  final reciprocal = 1 / seconds;
  if (seconds < 1 && reciprocal.isFinite) {
    final denominator = reciprocal.round();
    if (denominator > 1 && ((1 / denominator) / seconds - 1).abs() < .015) {
      return '1/$denominator 秒';
    }
  }
  return '${_decimal(seconds, 4)} 秒';
}

String? _captureTime(Object? value) {
  if (value is! String) return null;
  final match = RegExp(
    r'^(\d{4})[:-]?(\d{2})[:-]?(\d{2})[T ](\d{2}):?(\d{2}):?(\d{2})',
  ).firstMatch(value.trim());
  if (match == null ||
      match[1] == '0000' ||
      match[2] == '00' ||
      match[3] == '00') {
    return null;
  }
  return '${match[1]}-${match[2]}-${match[3]} ${match[4]}:${match[5]}:${match[6]}';
}

String _ratio(num width, num height) {
  final ratio = width / height;
  final landscape = ratio >= 1;
  final value = landscape ? ratio : 1 / ratio;
  for (final (x, y) in [
    (1, 1),
    (5, 4),
    (4, 3),
    (3, 2),
    (16, 9),
    (2, 1),
    (3, 1),
  ]) {
    if ((value / (x / y) - 1).abs() < .01) return landscape ? '$x:$y' : '$y:$x';
  }
  return landscape ? '${_decimal(value)}:1' : '1:${_decimal(value)}';
}

const _exposurePrograms = {
  1: '手动曝光',
  2: '程序自动',
  3: '光圈优先',
  4: '快门优先',
  5: '创意程序',
  6: '运动程序',
  7: '人像',
  8: '风景',
};
const _exposureModes = {0: '自动曝光', 1: '手动曝光', 2: '自动包围曝光'};
const _meteringModes = {
  1: '平均测光',
  2: '中央重点测光',
  3: '点测光',
  4: '多点测光',
  5: '矩阵测光',
  6: '局部测光',
};
const _whiteBalanceModes = {0: '自动', 1: '手动'};
const _orientations = {
  1: '正常',
  2: '水平镜像',
  3: '旋转 180°',
  4: '垂直镜像',
  5: '沿主对角线镜像',
  6: '顺时针旋转 90°',
  7: '沿副对角线镜像',
  8: '逆时针旋转 90°',
};
