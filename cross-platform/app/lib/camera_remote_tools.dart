import 'package:flutter/material.dart';

import 'camera_remote_preview.dart' show RemoteGrid;

const _ink = Color(0xfff0f1e9);
const _muted = Color(0xffb6c3b7);
const _accent = Color(0xffd6e7c2);

class CameraRemoteTools extends StatelessWidget {
  const CameraRemoteTools({
    super.key,
    required this.grid,
    required this.histogram,
    required this.fullFrame,
    required this.live,
    required this.transfer,
    required this.onGrid,
    required this.onHistogram,
    required this.onFullFrame,
    required this.onLive,
    required this.onTransfer,
    required this.onClose,
  });

  final RemoteGrid grid;
  final bool histogram, fullFrame, live, transfer;
  final ValueChanged<RemoteGrid>? onGrid;
  final ValueChanged<bool>? onHistogram, onFullFrame, onLive, onTransfer;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const Key('remote-tools-panel'),
      color: const Color(0xf71b251f),
      elevation: 8,
      shadowColor: const Color(0x6007110d),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Color(0xff58685b)),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: const Text(
                      '取景工具',
                      style: TextStyle(
                        color: _ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭取景工具',
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  onPressed: onClose,
                  icon: const Icon(Icons.close, size: 18, color: _muted),
                ),
              ],
            ),
            const Text(
              '构图网格',
              style: TextStyle(
                color: _muted,
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 7),
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xff111a15),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: const Color(0xff39473c)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Row(
                  spacing: 5,
                  children: [
                    for (final choice in const [
                      RemoteGrid.off,
                      RemoteGrid.thirds,
                      RemoteGrid.quarters,
                    ])
                      Expanded(child: gridOption(choice)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              spacing: 7,
              children: [
                Expanded(
                  child: _ToolTile(
                    label: '直方图',
                    icon: Icons.show_chart,
                    value: histogram,
                    onChanged: onHistogram,
                  ),
                ),
                Expanded(
                  child: _ToolTile(
                    label: '横屏完整画幅',
                    icon: Icons.fit_screen_outlined,
                    value: fullFrame,
                    onChanged: onFullFrame,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            Row(
              spacing: 7,
              children: [
                Expanded(
                  child: _ToolTile(
                    label: '实时取景',
                    icon: Icons.stay_current_portrait,
                    value: live,
                    onChanged: onLive,
                  ),
                ),
                Expanded(
                  child: _ToolTile(
                    label: '自动传入 JPEG',
                    icon: Icons.image_outlined,
                    value: transfer,
                    onChanged: onTransfer,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget gridOption(RemoteGrid choice) {
    final selected = grid == choice;
    final label = choice == RemoteGrid.off ? '关闭' : choice.label;
    final color = selected ? const Color(0xff1d3021) : const Color(0xffbcc8bc);
    final onTap = onGrid == null ? null : () => onGrid!(choice);
    return Semantics(
      label: choice.label,
      button: true,
      inMutuallyExclusiveGroup: true,
      selected: selected,
      enabled: onTap != null,
      onTap: onTap,
      excludeSemantics: true,
      child: Opacity(
        opacity: onTap == null ? .5 : 1,
        child: Material(
          color: selected ? _accent : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 53),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                spacing: 5,
                children: [
                  CustomPaint(
                    size: const Size(28, 18),
                    painter: _GridSample(choice.divisions, color),
                  ),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: color,
                      fontSize: 11,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GridSample extends CustomPainter {
  const _GridSample(this.count, this.color);
  final int count;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final box = (Offset.zero & size).deflate(.6);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(3)),
      pen,
    );
    for (var i = 1; i < count; i++) {
      final x = box.left + box.width * i / count;
      final y = box.top + box.height * i / count;
      canvas.drawLine(Offset(x, box.top), Offset(x, box.bottom), pen);
      canvas.drawLine(Offset(box.left, y), Offset(box.right, y), pen);
    }
  }

  @override
  bool shouldRepaint(_GridSample oldDelegate) =>
      count != oldDelegate.count || color != oldDelegate.color;
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.label,
    required this.icon,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final IconData icon;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final onTap = onChanged == null ? null : () => onChanged!(!value);
    return Semantics(
      label: label,
      toggled: value,
      enabled: onTap != null,
      onTap: onTap,
      excludeSemantics: true,
      child: Opacity(
        opacity: onTap == null ? .5 : 1,
        child: Material(
          color: value ? const Color(0xff324137) : const Color(0xff253029),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
            side: BorderSide(
              color: value ? const Color(0xff61745f) : const Color(0xff425048),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 63),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Icon(icon, color: value ? _accent : _muted, size: 16),
                        Container(
                          width: 27,
                          height: 16,
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: value ? _accent : const Color(0xff17201a),
                            border: Border.all(
                              color: value ? _accent : const Color(0xff718073),
                            ),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: AnimatedAlign(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 140),
                            alignment: value
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: value
                                    ? const Color(0xff334637)
                                    : const Color(0xffb3bcb3),
                              ),
                              child: const SizedBox.square(dimension: 10),
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: _ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
