import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import 'camera_workbench_layout.dart';

/// A handoff guard for this open workbench, not an account credential.
/// No code or verifier is persisted in the project, logs or preferences.
class ClientPickLock {
  ClientPickLock(String pin) {
    _digest = _hash(pin);
  }

  final _salt = Random.secure().nextInt(1 << 31);
  late final Digest _digest;
  int _failed = 0;
  final _delay = Stopwatch();

  Digest _hash(String pin) => sha256.convert(utf8.encode('$_salt/$pin'));

  String? check(String pin) {
    if (_delay.isRunning && _delay.elapsed.inSeconds < 30) {
      return '请在 ${30 - _delay.elapsed.inSeconds} 秒后重试';
    }
    if (_hash(pin) == _digest) {
      _failed = 0;
      return null;
    }
    if (++_failed >= 5) {
      _failed = 0;
      _delay
        ..reset()
        ..start();
      return '密码错误次数过多，请在 30 秒后重试';
    }
    return '密码不正确，请重试';
  }
}

/// The same touch targets and dark/light palette for setup and unlock.
/// Using a local keypad also keeps the temporary code out of keyboard history.
class ClientPickKeypad extends StatefulWidget {
  const ClientPickKeypad({
    super.key,
    required this.colors,
    required this.onCancel,
    required this.onSuccess,
    this.lock,
    this.projectName,
    this.savedCount = 0,
    this.hasConfirmed = false,
  });

  final WorkbenchColors colors;
  final ClientPickLock? lock;
  final String? projectName;
  final int savedCount;
  final bool hasConfirmed;
  final VoidCallback onCancel;
  final ValueChanged<ClientPickLock> onSuccess;

  @override
  State<ClientPickKeypad> createState() => _ClientPickKeypadState();
}

class _ClientPickKeypadState extends State<ClientPickKeypad> {
  ClientPickLock? _created;
  String _digits = '';
  String? _error;

  void _enter(String digit) {
    ClientPickLock? success;
    setState(() {
      _error = null;
      if (digit == 'back') {
        if (_digits.isNotEmpty) {
          _digits = _digits.substring(0, _digits.length - 1);
        }
        return;
      }
      _digits += digit;
      if (_digits.length < 4) return;
      final lock = widget.lock ?? _created;
      if (lock == null) {
        _created = ClientPickLock(_digits);
      } else if ((_error = lock.check(_digits)) == null) {
        success = lock;
      } else if (widget.lock == null) {
        _created = null;
        _error = '两次输入不一致，请重新设置';
      }
      _digits = '';
    });
    if (success != null) widget.onSuccess(success!);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final unlocking = widget.lock != null;
    final confirming = _created != null;
    final short = MediaQuery.sizeOf(context).height < 500;
    return Dialog(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.all(12),
      child: SizedBox(
        width: 364,
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: 22,
            vertical: short ? 8 : 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                unlocking
                    ? '返回摄影师工作台'
                    : confirming
                    ? '再次输入交接密码'
                    : '客户选片',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              if (!unlocking && !confirming) ...[
                const SizedBox(height: 6),
                Text(
                  '${widget.projectName} · ${widget.hasConfirmed ? '已确认' : '已选'} ${widget.savedCount} 张',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.accent, fontSize: 13),
                ),
              ],
              const SizedBox(height: 6),
              Text(
                unlocking
                    ? '请输入本次交接密码'
                    : confirming
                    ? '确认后即进入客户选片，可将平板交给客户。'
                    : '设置 4 位交接密码，返回工作台时使用。\n仅展示当前项目，选片结果只保存在本机。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: c.muted),
              ),
              SizedBox(height: short ? 6 : 18),
              Semantics(
                label: '已输入 ${_digits.length} 位',
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (int i = 0; i < 4; i++)
                      Container(
                        width: 13,
                        height: 13,
                        margin: const EdgeInsets.symmetric(horizontal: 9),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: c.muted),
                          color: i < _digits.length ? c.ink : null,
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(height: short ? 3 : 8),
              if (_error != null)
                Text(_error!, style: TextStyle(fontSize: 13, color: c.accent)),
              for (final keys in const [
                ['1', '2', '3'],
                ['4', '5', '6'],
                ['7', '8', '9'],
                ['cancel', '0', 'back'],
              ])
                Row(
                  children: [
                    for (final key in keys)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.all(short ? 2 : 4),
                          child: TextButton(
                            key: ValueKey('client-pin-$key'),
                            onPressed: key == 'cancel'
                                ? widget.onCancel
                                : () => _enter(key),
                            style: TextButton.styleFrom(
                              backgroundColor: key.length == 1 ? c.film : null,
                              foregroundColor: c.ink,
                              minimumSize: Size(44, short ? 39 : 50),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(9),
                              ),
                            ),
                            child: switch (key) {
                              'cancel' => const Text('取消'),
                              'back' => const Icon(
                                Icons.backspace_outlined,
                                semanticLabel: '退格',
                                size: 21,
                              ),
                              _ => Text(
                                key,
                                style: const TextStyle(fontSize: 20),
                              ),
                            },
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
