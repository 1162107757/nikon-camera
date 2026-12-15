import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'ai_ark_errors.dart';
import 'ai_retouch_providers.dart';

// As with the native operation trace, this holds only a bounded, in-memory
// history. The account digest is used for filtering and is never exported.
const _limit = 8;

enum AiImageStage { submit, queued, running, download, verify, complete }

final _images = _Trace();
final _tests = _Trace();

class _Trace {
  final _recent = <(String, Map<String, Object>)>[];
  String _account(String owner) =>
      sha256.convert(utf8.encode(owner)).toString();

  void add(String owner, Map<String, Object> entry) {
    _recent.add((_account(owner), entry));
    if (_recent.length > _limit) _recent.removeAt(0);
  }

  List<Map<String, Object>> read(String owner) {
    final digest = _account(owner);
    return [
      for (final (account, entry) in _recent)
        if (account == digest) Map.of(entry),
    ];
  }
}

const _codes = {
  'ModelNotFound',
  'model_not_found',
  'model_not_supported',
  'AllocationQuota.FreeTierOnly',
  'WorkSpaceNotFound',
  'Workspace.AccessDenied',
  'AccessDenied',
  'access_denied',
  'Model.AccessDenied',
  'AccessDenied.Unpurchased',
  'InvalidParameter',
  'invalid_parameter_error',
  'DataInspectionFailed',
  'Arrearage',
  'InternalError',
  'internal_error',
  'InternalError.Algo',
  'InternalError.Timeout',
  'InternalError.Upload',
  'InternalError.FileUpload',
  'InternalError.Configuration',
  'InternalError.DataInspection',
};

final _requestId = RegExp(
  r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
);

/// No photo bytes, file names, prompts, credentials, endpoint addresses or
/// provider messages belong in this trace. Model names can be user input.
Map<String, Object> _details(
  AiProvider provider,
  String model,
  bool image,
  int? httpStatus,
  String? errorCode,
  String? requestId,
) => {
  'at': DateTime.now().toUtc().toIso8601String(),
  'provider': provider.name,
  'model':
      (image ? provider.imageModels : provider.colorModels).containsKey(model)
      ? model
      : 'custom',
  if (httpStatus != null && httpStatus >= 100 && httpStatus <= 599)
    'httpStatus': httpStatus,
  if (errorCode != null &&
      (provider == AiProvider.aliyun && _codes.contains(errorCode) ||
          provider == AiProvider.doubao && isArkCode(errorCode)))
    'errorCode': errorCode,
  if (requestId != null &&
      (provider == AiProvider.aliyun && _requestId.hasMatch(requestId) ||
          provider == AiProvider.doubao && isArkRequestId(requestId)))
    'requestId': requestId,
};

void recordAiModelTestDiagnostic({
  required String owner,
  required AiProvider provider,
  required String model,
  required bool image,
  required bool success,
  bool stopped = false,
  int? httpStatus,
  String? errorCode,
  String? requestId,
}) => _tests.add(owner, {
  ..._details(provider, model, image, httpStatus, errorCode, requestId),
  'type': image ? 'image' : 'color',
  'result': stopped
      ? 'stopped'
      : success
      ? 'success'
      : 'failed',
});

List<Map<String, Object>> aiModelTests(String owner) => _tests.read(owner);

Future<void> recordAiImageDiagnostic({
  required String owner,
  required AiProvider provider,
  required String model,
  required int maxEdge,
  required int? width,
  required int? height,
  required int bytes,
  required int elapsedMs,
  int? preparationMs,
  int? responseMs,
  bool? referenceReused,
  required bool asyncMode,
  required bool success,
  AiImageStage? stage,
  int? httpStatus,
  String? errorCode,
  String? requestId,
}) async {
  _images.add(owner, {
    ..._details(provider, model, true, httpStatus, errorCode, requestId),
    'mode': asyncMode ? 'async' : 'sync',
    'maxEdge': maxEdge,
    if (width != null && height != null) ...{'width': width, 'height': height},
    'bytes': bytes,
    'elapsedMs': elapsedMs,
    'preparationMs': ?preparationMs,
    if (responseMs != null) ...{
      'responseMs': responseMs,
      'verificationMs': elapsedMs - responseMs,
    },
    'referenceReused': ?referenceReused,
    'success': success,
    if (stage != null) 'stage': stage.name,
  });
}

List<Map<String, Object>> aiImageDiagnostics(String owner) =>
    _images.read(owner);
