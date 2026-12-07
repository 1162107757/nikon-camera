import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'camera_connection.dart';
import 'domain.dart';
import 'widgets.dart';

Future<bool> confirmNikonHotspotPairing(
  BuildContext context,
  CameraConnectionRequest request,
  String session,
) async {
  Future<Json> call(String operation, Json payload) => request.run(
    'camera.pairing.$operation',
    {'session': session, 'wifiMode': 'phoneHotspot', ...payload},
    'camera-pair-$operation-${DateTime.now().microsecondsSinceEpoch}',
    timeout: const Duration(seconds: 40),
  );

  final challenge = await call('begin', {});
  if (!context.mounted) return false;
  final pairingId = challenge['pairingId'];
  final codeLength = challenge['codeLength'];
  if (pairingId is! String ||
      codeLength is! int ||
      codeLength < 4 ||
      codeLength > 16) {
    throw const AppFailure('相机未返回有效的配对请求。');
  }

  var code = '', submitting = false;
  String? message;
  Object? failure;
  final accepted = await hueDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, update) {
        Future<void> submit() async {
          if (submitting || code.length != codeLength) return;
          update(() {
            submitting = true;
            message = null;
          });
          try {
            final result = await call('confirm', {
              'pairingId': pairingId,
              'code': code,
            });
            if (!dialog.mounted) return;
            if (result['matched'] == true) {
              Navigator.of(dialog).pop(true);
            } else {
              update(() {
                submitting = false;
                message = '验证码与机身显示的不一致，请核对后重试。';
              });
            }
          } catch (error) {
            failure = error;
            if (dialog.mounted) Navigator.of(dialog).pop(false);
          }
        }

        return PopScope(
          canPop: !submitting,
          child: AlertDialog(
            title: const Text('配对尼康相机'),
            content: TextField(
              key: const Key('nikon-hotspot-pair-code'),
              autofocus: true,
              enabled: !submitting,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.number,
              maxLength: codeLength,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: '机身上的验证码',
                errorText: message,
                counterText: '',
              ),
              onChanged: (value) => update(() {
                code = value;
                message = null;
              }),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: submitting
                    ? null
                    : () => Navigator.of(dialog).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: submitting || code.length != codeLength
                    ? null
                    : submit,
                child: Text(submitting ? '正在配对…' : '确认配对'),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (failure case final error?) throw error;
  if (accepted != true && context.mounted) {
    try {
      await call('cancel', {'pairingId': pairingId});
    } catch (_) {
      // A replaced or expired connection has no pending pairing to cancel.
    }
  }
  return accepted == true;
}
