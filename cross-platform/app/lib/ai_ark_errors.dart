// Localized, allowlisted codes only. Provider messages may echo inputs.
// https://docs.volcengine.com/docs/ark/error-codes?lang=zh
const _rate = '请求达到频率或并发限制，请稍后再试。';
const _route = '请求路径或调用方式不受支持，请核对接口和模型。';
const _details = {
  'InvalidEndpointOrModel.NotFound': '模型或接入点不存在，或当前密钥无权访问。请核对北京地域的模型 ID 和授权。',
  'ModelNotOpen': '账号未开通该模型，请在火山方舟「开通管理」检查模型服务。',
  'InvalidAction': _route,
  'PathNotFound': _route,
  'SetLimitExceeded': '已达到设置的用量上限，服务已暂停。请检查模型或接入点的用量限制。',
  'AccountQuotaExceeded': '账号额度不足，请核对方舟的额度和用量。',
  'QuotaExceeded': '已达到服务配额，请核对模型试用额度、用量限制和排队任务。',
  'ModelAccountIpmRateLimitExceeded': '已达到该模型每分钟的出图上限，请稍后再试。',
  'ModelAccountTpdRateLimitExceeded': '已达到模型每日用量上限，请查看今日用量。',
  'ServerOverloaded': '服务繁忙，请稍后再试。',
  'RateLimitExceeded.EndpointRPMExceeded': _rate,
  'RateLimitExceeded.EndpointTPMExceeded': _rate,
  'RateLimitExceeded.EndpointFlexTPMExceeded': _rate,
  'APIAccountRpmRateLimitExceeded': _rate,
  'ModelAccountRpmRateLimitExceeded': _rate,
  'ModelAccountTpmRateLimitExceeded': _rate,
  'ModelAccountFlexTpmRateLimitExceeded': _rate,
  'ModelAccountConcurrentRequestsLimitExceeded': _rate,
  'AccountRateLimitExceeded': _rate,
};

bool isArkCode(String? code) => _details.containsKey(code);

final _id = RegExp(
  r'^(?:02\d{13}[a-fA-F0-9]{24,65}|20\d{12}[A-Fa-f0-9]{14,32})$',
);
bool isArkRequestId(String? id) => id != null && _id.hasMatch(id);

({String message, String? code, String? requestId}) arkError(
  int status,
  Object? body,
  Map<String, String> headers,
) {
  final root = body is Map ? body : const {};
  final nested = root['error'];
  final error = nested is Map ? nested : root;
  final raw = error['code'];
  final code = raw is String && isArkCode(raw) ? raw : null;
  final text = error['message'];
  // Some Ark errors use the same code for trial quota and queue depth.
  final trial =
      code == 'QuotaExceeded' &&
      text is String &&
      text.toLowerCase().contains('exhausted its free trial quota');
  final detail = trial
      ? '该模型的免费试用额度已用完，请在方舟「开通管理」查看。'
      : _details[code] ??
            switch (status) {
              404 => '请核对模型是否已开通、密钥权限及模型或接入点 ID。',
              405 => _route,
              429 => '请求受限，请检查模型限流、试用额度及用量上限。',
              401 => '密钥无效或已过期，请检查 API Key。',
              403 => '当前密钥没有访问权限，请检查方舟授权。',
              402 => '服务商要求付费，请检查账户余额和额度。',
              413 => '预览图超过上传大小限制。',
              >= 500 => '服务暂时无法处理请求，请稍后再试。',
              _ => '请核对模型配置及请求参数。',
            };
  final id = [
    headers['x-request-id'],
    headers['x-tt-logid'],
    root['request_id'],
    error['request_id'],
    if (text is String)
      RegExp(
        r'\bRequest ID:\s*([0-9a-f]{28,80})\.?\s*$',
        caseSensitive: false,
      ).firstMatch(text)?.group(1),
  ].whereType<String>().where(isArkRequestId).firstOrNull;
  final label = code == null ? 'HTTP $status' : 'HTTP $status · $code';
  return (message: '方舟（$label）$detail', code: code, requestId: id);
}
