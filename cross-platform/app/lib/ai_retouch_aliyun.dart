part of 'ai_retouch_api.dart';

// DashScope uses different endpoints and output formats for tasks and sync.
// Keep the validated Beijing origin and the existing chat URL for Qwen VL.
http.AbortableRequest _dashScopeImageRequest(
  AiServiceConfig config,
  Uint8List jpeg,
  String prompt,
  Future<void> abort, {
  bool task = false,
}) {
  if (jpeg.length > 10 * _mib) {
    throw const AiServiceException('百炼出图的参考图不能超过 10 MB。');
  }
  return http.AbortableRequest(
      'POST',
      config._base.replace(
        path: task
            ? '/api/v1/services/aigc/image-generation/generation'
            : '/api/v1/services/aigc/multimodal-generation/generation',
      ),
      abortTrigger: abort,
    )
    ..headers.addAll({
      'Content-Type': 'application/json; charset=utf-8',
      if (task) 'X-DashScope-Async': 'enable',
    })
    ..bodyBytes = utf8.encode(
      jsonEncode({
        'model': config.imageModel.trim(),
        'input': {
          'messages': [
            {
              'role': 'user',
              'content': [
                {'image': 'data:image/jpeg;base64,${base64Encode(jpeg)}'},
                {'text': prompt.trim()},
              ],
            },
          ],
        },
        'parameters': {'n': 1, if (!task) 'response_format': 'b64_json'},
      }),
    );
}

Uint8List _decodeDashScopeImage(Uint8List bytes) {
  final reply = _decodeJson(bytes);
  if (reply['code'] != null) {
    final error = _dashScopeError(reply);
    if (error != null) throw error;
  }
  final image = _dashScopeResult(reply['output']);
  if (image.startsWith('https://') || image.startsWith('http://')) {
    throw const AiServiceException('百炼只返回了图片链接，未返回图片数据。请核对用量后再试。');
  }
  return _checkedImage(image);
}

String _dashScopeResult(Object? output) {
  final choices = output is Map ? output['choices'] : null;
  if (choices is! List) throw _invalidReply;
  for (final choice in choices.whereType<Map>()) {
    final finish = choice['finish_reason'];
    if (finish != null && finish != 'stop') continue;
    final message = choice['message'];
    final content = message is Map ? message['content'] : null;
    if (content is! List) continue;
    for (final part in content.whereType<Map>()) {
      final image = part['image'];
      if (image is! String || image.isEmpty) continue;
      return image;
    }
  }
  throw const AiServiceException('百炼未返回可用的图片，请检查出图模型和修图要求。');
}

final _dashScopeId = RegExp(
  r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
);

// Only match known codes. Never copy server messages, echoed input, URLs or
// arbitrary code strings into the UI.
AiServiceException? _dashScopeError(Object? reply, {int? status}) {
  final error = reply is Map ? reply['error'] : null;
  final code = error is Map
      ? error['code']
      : reply is Map
      ? reply['code']
      : null;
  final detail = switch (code) {
    'ModelNotFound' ||
    'model_not_found' => '当前业务空间找不到或无权使用该模型，请核对北京地域的 API Key、模型 ID 和授权。',
    'model_not_supported' => '当前模型不支持此调用方式，请检查模型和接口类型。',
    'AllocationQuota.FreeTierOnly' => '免费额度已用完，百炼已按“用完即停”设置停止调用。',
    'WorkSpaceNotFound' ||
    'Workspace.AccessDenied' => '当前密钥无法访问该业务空间，请核对北京地域的 API Key 和业务空间。',
    'AccessDenied' ||
    'access_denied' ||
    'Model.AccessDenied' ||
    'AccessDenied.Unpurchased' => '当前密钥没有模型调用权限，请在对应业务空间检查模型授权。',
    'InvalidParameter' ||
    'invalid_parameter_error' => '请求参数不符合模型要求，请检查模型是否支持图像输入。',
    'DataInspectionFailed' => '输入或生成内容未通过服务商审核，请调整修图要求。',
    'Arrearage' => '账户欠费，请核对百炼账单。',
    'InternalError' || 'internal_error' => '模型服务发生内部错误，请稍后再试。',
    'InternalError.Algo' => '模型处理失败，可稍后再试或调整输入。',
    'InternalError.Timeout' => '模型处理超时，请稍后再试。',
    'InternalError.Upload' => '生成结果上传失败，请先核对用量。',
    'InternalError.FileUpload' => '服务端上传文件失败，请稍后再试。',
    'InternalError.Configuration' => '百炼服务配置异常，请稍后再试。',
    'InternalError.DataInspection' => '百炼内容检查服务异常，请稍后再试。',
    _ => null,
  };
  if (status != null && status >= 500 || status == 200) {
    final id = reply is Map ? reply['request_id'] : null;
    final label = status == 200
        ? (detail == null ? '任务失败' : '任务失败 · $code')
        : detail == null
        ? 'HTTP $status'
        : 'HTTP $status · $code';
    final message = detail ?? '服务端处理请求时出错，请稍后再试。';
    return AiServiceException(
      '百炼（$label）$message',
      serverError:
          status != 200 ||
          (detail != null &&
              code is String &&
              code.startsWith('InternalError')),
      httpStatus: status,
      errorCode: detail != null ? code as String : null,
      requestId: id is String && _dashScopeId.hasMatch(id) ? id : null,
    );
  }
  if (detail != null) {
    final label = status == null ? code : 'HTTP $status · $code';
    return AiServiceException(
      '百炼（$label）$detail',
      httpStatus: status,
      errorCode: code as String,
    );
  }
  return switch (status) {
    401 => const AiServiceException('百炼鉴权失败（HTTP 401），请使用北京地域的百炼通用 API Key。'),
    404 => const AiServiceException('百炼未找到请求的接口或资源（HTTP 404），请核对密钥地域和业务空间。'),
    405 => const AiServiceException('百炼接口不支持此请求方式（HTTP 405）。'),
    _ => null,
  };
}
