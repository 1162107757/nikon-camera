import 'dart:async';

import 'package:flutter/material.dart';

enum _Stage { preparing, waiting, receiving, checking }

/// One per request. Only the response transfer has measurable progress.
/// The provider does not report how far along the model itself is.
class AiImageRun extends ChangeNotifier {
  AiImageRun({this.recovering = false});
  final bool recovering;
  var _stage = _Stage.preparing;
  int _received = 0;
  int? _total;

  // A weighted estimate of the whole operation, never a model-reported
  // percentage. Elapsed time alone must not advance a stalled request.
  int _percent = 5;
  int get percent => _percent;
  void _advance(int value) {
    if (value > _percent) _percent = value;
    notifyListeners();
  }

  String _waiting = '等待模型出图';

  void taskStatus(String status) {
    _waiting = switch (status) {
      'PENDING' => '百炼已接单，正在排队',
      'RUNNING' => '百炼正在生成图片',
      'SUCCEEDED' => '已生成，准备接收',
      _ => '等待模型出图',
    };
    _advance(switch (status) {
      'PENDING' => 25,
      'RUNNING' => 45,
      'SUCCEEDED' => 80,
      _ => _percent,
    });
  }

  void waitForModel({bool submittingTask = false}) {
    _stage = _Stage.waiting;
    if (submittingTask) _waiting = '正在提交请求';
    _advance(submittingTask || recovering ? 15 : 25);
  }

  void receive(int bytes, int? total) {
    _stage = _Stage.receiving;
    _received = bytes;
    _total = total != null && total >= bytes && total > 0 ? total : null;
    _advance(80 + (_total == null ? 0 : bytes * 15 ~/ _total!));
  }

  void checkImage() {
    _stage = _Stage.checking;
    _advance(98);
  }

  String get _transfer {
    if (_total != null) return '正在接收图片';
    if (_received < 1024) return '已接收 $_received B';
    if (_received < 1024 * 1024) return '已接收 ${_received ~/ 1024} KB';
    return '已接收 ${(_received / 1048576).toStringAsFixed(1)} MB';
  }
}

class AiImageProgress extends StatefulWidget {
  const AiImageProgress({
    super.key,
    required this.run,
    required this.onStop,
    this.test = false,
  });

  final AiImageRun run;
  final VoidCallback onStop;
  final bool test;

  @override
  State<AiImageProgress> createState() => _AiImageProgressState();
}

class _AiImageProgressState extends State<AiImageProgress> {
  late final Timer _timer;
  int _seconds = 0;
  static const _yellow = Color(0xffffe335);

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _seconds = t.tick);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  String get _elapsed {
    String pad(int n) => n.toString().padLeft(2, '0');
    return '已用 ${pad(_seconds ~/ 60)}:${pad(_seconds % 60)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.run,
    builder: (context, _) {
      final run = widget.run;
      final stage = run._stage;
      final label = switch (stage) {
        _Stage.preparing || _Stage.waiting when run.recovering => '正在取回已有图片',
        _Stage.preparing => widget.test ? '正在准备色卡' : '正在准备照片',
        _Stage.waiting => run._waiting,
        _Stage.receiving => run._transfer,
        _Stage.checking => '正在检查新图',
      };
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: stage != _Stage.receiving,
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '约 ${run.percent}%',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: _yellow,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              minHeight: 5,
              borderRadius: BorderRadius.circular(4),
              backgroundColor: Colors.white24,
              color: _yellow,
              value: run.percent / 100,
              semanticsLabel: '$label，预计进度',
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _elapsed,
                    style: const TextStyle(fontSize: 13, color: Colors.white70),
                  ),
                ),
                TextButton(
                  onPressed: widget.onStop,
                  style: TextButton.styleFrom(foregroundColor: _yellow),
                  child: Text(
                    run.recovering ||
                            stage == _Stage.preparing ||
                            stage == _Stage.checking
                        ? '取消'
                        : '停止等待',
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
