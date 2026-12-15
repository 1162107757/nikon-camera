import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'domain.dart' show Json;
import 'retouch_original_controls.dart';

const portraitZoneNames = ['眼睛', '鼻子', '耳朵', '脸部皮肤', '头发'];
const portraitZoneEffects = [
  ['眼神清晰', '眼白净化', '淡化眼下'],
  ['鼻翼去红', '鼻尖控油', '柔化高光'],
  ['耳部去红', '匹配肤色', '提亮耳侧'],
  ['原生匀肤', '局部控油', '淡化瑕疵'],
  ['发丝清晰', '暗部层次', '柔化毛躁'],
];
const _keys = [
  [0, 1],
  [2],
  [3, 4],
  [5],
  [6],
];
const _gold = retouchOriginalAccent;
const _ink = retouchOriginalText;
const _surface = Color(0xff23312b);

/// "Left" and "right" always refer to the upright image on the screen.
List<int> portraitZoneKeys(int part, int side) {
  final keys = _keys[part];
  return keys.length == 2 && side != 0 ? [keys[side - 1]] : keys;
}

String _name(int part, int side, {bool compact = false}) {
  if (_keys[part].length == 1) return portraitZoneNames[part];
  final prefix = side == 0 || compact ? '' : '画面';
  return prefix + ['双', '左', '右'][side] + (part == 0 ? '眼' : '耳');
}

Json _zone(List<Json> zones, int id) =>
    id < zones.length ? zones[id] : const {};

int _value(Json zone, int index) {
  final values = zone['values'];
  return values is List && values.length > index
      ? (values[index] as num).round()
      : 0;
}

bool _used(Json zone) =>
    zone['hasPatch'] == true ||
    (zone['strokeCount'] ?? 0) > 0 ||
    [0, 1, 2, 3].any((i) => _value(zone, i) > 0);

int portraitZoneCount(List<Json> zones) =>
    _keys.where((keys) => keys.any((id) => _used(_zone(zones, id)))).length;

Widget _label(
  String text, {
  double size = 12,
  Color color = _ink,
  bool bold = false,
}) => FittedBox(
  fit: BoxFit.scaleDown,
  child: Text(
    text,
    maxLines: 1,
    style: TextStyle(
      color: color,
      fontSize: size,
      height: 1.15,
      fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
    ),
  ),
);

Widget _pill(String label, VoidCallback action, {bool primary = false}) =>
    TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 38),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        backgroundColor: primary ? _gold : const Color(0x16ffffff),
        foregroundColor: primary ? _surface : _ink,
      ),
      onPressed: action,
      child: _label(
        label,
        color: primary ? _surface : _ink,
        size: 13,
        bold: true,
      ),
    );

// Use the same fixed example for every part, even before face detection or
// when a side is not visible. Photo by see plus, Unsplash surF_A0AvC8.
class _PartSample extends StatelessWidget {
  const _PartSample(this.part, this.diameter);
  final int part;
  final double diameter;
  static const _sample = AssetImage('assets/ai-recipes/portrait-parts.jpg');
  // Centres and square edges in the 1030 x 1452 sample.
  static const _regions = [
    (475, 486, 190),
    (620, 542, 193),
    (309, 657, 204),
    (454, 601, 243),
    (349, 261, 227),
  ];

  @override
  Widget build(BuildContext context) {
    final (x, y, edge) = _regions[part];
    final scale = diameter / edge;
    return ClipOval(
      child: SizedBox.square(
        dimension: diameter,
        child: Stack(
          children: [
            Positioned(
              left: diameter / 2 - x * scale,
              top: diameter / 2 - y * scale,
              width: 1030 * scale,
              height: 1452 * scale,
              child: const Image(
                image: _sample,
                fit: BoxFit.fill,
                excludeFromSemantics: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The person picker identifies real people, independently from sample art.
class PortraitPersonThumbnail extends StatelessWidget {
  const PortraitPersonThumbnail(
    this.path,
    this.zone,
    this.diameter, {
    super.key,
  });
  final String? path;
  final Json zone;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final x = (zone['cx'] as num?)?.toDouble();
    final y = (zone['cy'] as num?)?.toDouble();
    final rx = (zone['rx'] as num?)?.toDouble() ?? 0;
    final ry = (zone['ry'] as num?)?.toDouble() ?? 0;
    final fallback = Center(
      child: Icon(
        Icons.face_outlined,
        color: retouchOriginalMuted,
        size: diameter * .55,
      ),
    );
    Widget content = fallback;
    if (path != null &&
        path!.isNotEmpty &&
        x != null &&
        y != null &&
        rx > 0 &&
        ry > 0) {
      // Person selection must still distinguish the people in a group.
      final w = diameter / (rx * 2.25), h = diameter / (ry * 2.25);
      content = Stack(
        children: [
          Positioned(
            left: diameter / 2 - x * w,
            top: diameter / 2 - y * h,
            width: w,
            height: h,
            child: Image.file(
              File(path!),
              fit: BoxFit.contain,
              alignment: Alignment(2 * x - 1, 2 * y - 1),
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) => Transform.translate(
                offset: Offset((x - .5) * w, (y - .5) * h),
                child: fallback,
              ),
            ),
          ),
        ],
      );
    }
    return ClipOval(
      child: ColoredBox(
        color: const Color(0x44000000),
        child: SizedBox.square(dimension: diameter, child: content),
      ),
    );
  }
}

Future<T?> _sheet<T>(
  BuildContext context,
  String title,
  List<Widget> children, {
  Widget? footer,
}) => showModalBottomSheet<T>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  backgroundColor: _surface,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
  ),
  builder: (context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _label(title, size: 16, bold: true),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                color: _gold,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(child: Column(children: children)),
          ),
          if (footer != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: footer),
        ],
      ),
    ),
  ),
);

class PortraitZonePanel extends StatelessWidget {
  const PortraitZonePanel({
    super.key,
    required this.zones,
    required this.part,
    required this.side,
    required this.effect,
    required this.enabled,
    required this.brushing,
    required this.brush,
    required this.radius,
    required this.onPart,
    required this.onSide,
    required this.onEffect,
    required this.onCustom,
    required this.onApply,
    required this.onStart,
    required this.onChanged,
    required this.onEnd,
    this.onCancel,
    required this.onBrush,
    required this.onRadius,
    required this.onResetBrush,
    required this.onCancelBrush,
    required this.onFinishBrush,
  });

  final List<Json> zones;
  final int part, side, effect, brush;
  final bool enabled, brushing;
  final double radius;
  final ValueChanged<int> onPart, onSide, onEffect, onBrush;
  final ValueChanged<double> onStart, onChanged, onEnd, onRadius;
  final VoidCallback? onCancel;
  final VoidCallback onCustom,
      onApply,
      onResetBrush,
      onCancelBrush,
      onFinishBrush;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        if (bounds.maxHeight <= 0) return const SizedBox.shrink();
        // In split-screen and short landscape docks keep both the photo and
        // the action row fixed. Only shrink controls below their minimum size.
        final available = bounds.hasBoundedHeight ? bounds.maxHeight : 180.0;
        final height = math.max(available, brushing ? 180.0 : 148.0);
        final width = bounds.maxWidth * (height / available);
        final narrow = width < 360;
        final controls = SizedBox(
          height: height,
          width: width,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: narrow ? 8 : 13),
            child: brushing ? _brushPanel() : _controls(context, narrow),
          ),
        );
        return IgnorePointer(
          ignoring: !enabled,
          child: Opacity(
            opacity: enabled ? 1 : .5,
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.5,
              child: Material(
                type: MaterialType.transparency,
                child: height == available
                    ? controls
                    : FittedBox(fit: BoxFit.scaleDown, child: controls),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _part(int index, bool narrow) {
    final selected = index == part;
    final keys = _keys[index];
    final used = keys.any((id) => _used(_zone(zones, id)));
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: used ? '已有调整' : null,
        child: InkWell(
          onTap: () => onPart(index),
          child: LayoutBuilder(
            builder: (_, bounds) {
              final size = math
                  .min(
                    narrow ? 42.0 : 46.0,
                    math.min(bounds.maxWidth - 8, bounds.maxHeight - 28),
                  )
                  .clamp(1.0, 46.0);
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Stack(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected ? _gold : Colors.transparent,
                            width: 1.5,
                          ),
                        ),
                        child: _PartSample(index, size),
                      ),
                      if (used)
                        Positioned(
                          top: 3,
                          right: 2,
                          child: Container(
                            width: 11,
                            height: 11,
                            decoration: BoxDecoration(
                              color: _gold,
                              shape: BoxShape.circle,
                              border: Border.all(color: _surface, width: 1.5),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Flexible(
                    child: _label(
                      portraitZoneNames[index],
                      size: 11.5,
                      color: selected ? _gold : _ink,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _choice(
    Widget child,
    bool selected,
    VoidCallback action, {
    bool used = false,
  }) => Semantics(
    button: true,
    selected: selected,
    child: InkWell(
      onTap: action,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: selected ? const Color(0x1affe335) : const Color(0x0effffff),
          border: selected ? Border.all(color: const Color(0x80ffe335)) : null,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Stack(
          children: [
            Center(child: child),
            if (used && !selected)
              const Positioned(
                top: 3,
                right: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _gold,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox.square(dimension: 4),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Future<void> _chooseSide(BuildContext context) async {
    final choice = await _sheet<int>(context, '选择范围', [
      for (var i = 0; i < 3; i++)
        ListTile(
          onTap: () => Navigator.pop(context, i),
          title: Text(
            _name(part, i),
            style: TextStyle(color: side == i ? _gold : _ink),
          ),
          trailing: side == i ? const Icon(Icons.check, color: _gold) : null,
        ),
    ]);
    if (choice != null && context.mounted) onSide(choice);
  }

  Widget _controls(BuildContext context, bool narrow) {
    final scope = portraitZoneKeys(
      part,
      side,
    ).map((i) => _zone(zones, i)).toList();
    // A single-eye result cannot be used to drive both eyes' custom slider.
    final hasPatch = scope.every((z) => z['hasPatch'] == true);
    final value =
        (scope.fold<int>(0, (sum, z) => sum + _value(z, effect)) / scope.length)
            .roundToDouble();
    final names = portraitZoneEffects[part];
    return Column(
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (var i = 0; i < 5; i++) _part(i, narrow)],
          ),
        ),
        SizedBox(
          height: 44,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < 3; i++) ...[
                Expanded(
                  child: _choice(
                    _label(names[i], color: i == effect ? _gold : _ink),
                    i == effect,
                    () => onEffect(i),
                    used: scope.any((z) => _value(z, i) > 0),
                  ),
                ),
                SizedBox(width: narrow ? 4 : 6),
              ],
              SizedBox(
                width: 44,
                child: Tooltip(
                  message: '自定义局部 AI 指令',
                  child: _choice(
                    Icon(
                      Icons.auto_fix_high_rounded,
                      size: 18,
                      color: effect == 3 ? _gold : _ink,
                    ),
                    effect == 3,
                    hasPatch && effect != 3 ? () => onEffect(3) : onCustom,
                    used: scope.any((z) => z['hasPatch'] == true),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 48,
          child: Row(
            children: [
              if (_keys[part].length == 2)
                InkWell(
                  onTap: () => _chooseSide(context),
                  child: SizedBox(
                    width: narrow ? 48 : 56,
                    height: 48,
                    child: Row(
                      children: [
                        Flexible(
                          child: _label(_name(part, side, compact: true)),
                        ),
                        const Icon(Icons.expand_more, color: _ink, size: 16),
                      ],
                    ),
                  ),
                )
              else
                _label('强度'),
              Expanded(
                child: RetouchOriginalSlider(
                  label: '',
                  labelWidth: 0,
                  valueWidth: 34,
                  semanticLabel:
                      '${_name(part, side)} · ${effect == 3 ? '自定义' : names[effect]}强度',
                  min: 0,
                  max: 100,
                  value: value,
                  onChangeStart: onStart,
                  onChanged: onChanged,
                  onChangeEnd: onEnd,
                  onChangeCancel:
                      onCancel ??
                      () {
                        onChanged(value);
                        onEnd(value);
                      },
                ),
              ),
              SizedBox(width: narrow ? 6 : 12),
              SizedBox(
                width: narrow ? 58 : 66,
                child: _pill('应用', onApply, primary: true),
              ),
            ],
          ),
        ),
        const SizedBox(height: 5),
      ],
    );
  }

  Widget _brushPanel() {
    const labels = ['补选', '擦除', '移动'];
    const icons = [
      Icons.brush_outlined,
      Icons.auto_fix_normal_outlined,
      Icons.open_with,
    ];
    return Column(
      children: [
        SizedBox(
          height: 40,
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _label('修正范围 · ${_name(part, side)}', bold: true),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: InkWell(
                  onTap: onResetBrush,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _label('恢复自动选区', color: _gold),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i != 0) const SizedBox(width: 6),
                Expanded(
                  child: _choice(
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icons[i],
                            size: 18,
                            color: i == brush ? _gold : _ink,
                          ),
                          const SizedBox(height: 2),
                          _label(labels[i], color: i == brush ? _gold : _ink),
                        ],
                      ),
                    ),
                    i == brush,
                    () => onBrush(i),
                  ),
                ),
              ],
            ],
          ),
        ),
        Row(
          children: [
            _label('笔刷大小'),
            Expanded(
              child: RetouchOriginalSlider(
                label: '',
                semanticLabel: '笔刷大小',
                labelWidth: 0,
                valueWidth: 28,
                value: radius * 1000,
                min: 3,
                max: 80,
                onChanged: (value) => onRadius(value / 1000),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(flex: 1, child: _pill('取消', onCancelBrush)),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: _pill('完成', onFinishBrush, primary: true)),
          ],
        ),
      ],
    );
  }
}

typedef PortraitZoneSelection = ({String action, List<int> zones});

/// Return the affected IDs to the editor so undo and draft ownership stay there.
Future<PortraitZoneSelection?> showPortraitZoneList(
  BuildContext context,
  List<Json> zones,
) {
  final count = portraitZoneCount(zones);
  final rows = <Widget>[];
  void finish(String action, List<int> keys) =>
      Navigator.pop(context, (action: action, zones: keys));
  for (var part = 0; part < _keys.length; part++) {
    final keys = _keys[part];
    final first = _zone(zones, keys.first), last = _zone(zones, keys.last);
    final split =
        keys.length == 2 &&
        count != 0 &&
        (first['enabled'] != last['enabled'] ||
            first['hasPatch'] != last['hasPatch'] ||
            first['strokeCount'] != last['strokeCount'] ||
            [0, 1, 2, 3].any((i) => _value(first, i) != _value(last, i)));
    for (final side in split ? [1, 2] : [0]) {
      final ids = portraitZoneKeys(part, side);
      final zone = _zone(zones, ids.first);
      if (count > 0 && !_used(zone)) continue;
      final active = zone['enabled'] != false;
      final name = count == 0 ? portraitZoneNames[part] : _name(part, side);
      final details = [
        if (!active) '已停用',
        for (var i = 0; i < 4; i++)
          if (_value(zone, i) > 0)
            '${i == 3 ? '自定义' : portraitZoneEffects[part][i]} ${_value(zone, i)}',
        if (_value(zone, 3) == 0 && zone['hasPatch'] == true) '自定义 0',
        if ((zone['strokeCount'] ?? 0) > 0) '手动选区',
      ];
      rows.add(const Divider(height: 1, color: Color(0x17ffffff)));
      rows.add(
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => finish('edit', ids),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 52),
                  child: Row(
                    children: [
                      _PartSample(part, 34),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                style: const TextStyle(
                                  color: _ink,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (count > 0)
                                Text(
                                  details.join(' · '),
                                  style: const TextStyle(
                                    color: retouchOriginalMuted,
                                    fontSize: 11,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (count > 0) ...[
              IconButton(
                tooltip: '${active ? '停用' : '启用'}$name',
                onPressed: () => finish('toggle', ids),
                icon: Icon(
                  active
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 19,
                  color: active ? _gold : retouchOriginalMuted,
                ),
              ),
              IconButton(
                tooltip: '移除$name',
                onPressed: () => finish('delete', ids),
                icon: const Icon(Icons.delete_outline, color: _ink, size: 20),
              ),
            ],
          ],
        ),
      );
    }
  }
  return _sheet<PortraitZoneSelection>(
    context,
    count == 0 ? '选择部位' : '已选 $count 处',
    rows,
    footer: count == 0
        ? null
        : Row(
            children: [
              Expanded(child: _pill('重置调整', () => finish('reset', const []))),
              const SizedBox(width: 9),
              Expanded(
                flex: 2,
                child: _pill(
                  '继续精修',
                  () => Navigator.pop(context),
                  primary: true,
                ),
              ),
            ],
          ),
  );
}
