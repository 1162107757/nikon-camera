part of 'ai_retouch_api.dart';

http.AbortableRequest _geminiRequest(
  AiServiceConfig config,
  Uint8List jpeg,
  String prompt,
  Future<void> abort, {
  String? instruction,
}) {
  final model = (instruction == null ? config.imageModel : config.colorModel)
      .trim();
  final request = http.AbortableRequest(
    'POST',
    config._endpoint('models/$model:generateContent'),
    abortTrigger: abort,
  )..headers['Content-Type'] = 'application/json; charset=utf-8';
  request.bodyBytes = utf8.encode(
    jsonEncode({
      if (instruction != null)
        'systemInstruction': {
          'parts': [
            {'text': instruction},
          ],
        },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'inlineData': {
                'mimeType': 'image/jpeg',
                'data': base64Encode(jpeg),
              },
            },
            {'text': prompt.trim()},
          ],
        },
      ],
      'generationConfig': instruction != null
          ? {'responseMimeType': 'application/json'}
          : {
              'responseModalities': ['TEXT', 'IMAGE'],
            },
    }),
  );
  return request;
}

// Gemini may include intermediate reasoning and draft images as thought parts.
// Only return the finished candidate and never expose service text to the UI.
Iterable<Map> _geminiParts(Map<String, dynamic> answer) {
  final candidates = answer['candidates'];
  if (candidates is! List || candidates.isEmpty || candidates.first is! Map) {
    throw const AiServiceException('Gemini 未返回结果，请检查模型或调整修图要求。');
  }
  final candidate = candidates.first as Map;
  final finish = candidate['finishReason'];
  if (finish != null && finish != 'STOP') {
    throw const AiServiceException('Gemini 未完成修图，请调整修图要求后再试。');
  }
  final content = candidate['content'];
  final parts = content is Map ? content['parts'] : null;
  if (parts is! List) throw _invalidReply;
  return parts.whereType<Map>().where((part) => part['thought'] != true);
}

String _geminiText(Map<String, dynamic> answer) {
  final text = _geminiParts(answer)
      .map((part) => part['text'])
      .whereType<String>()
      .join()
      .trim();
  if (text.isEmpty) throw _invalidReply;
  return text;
}

Uint8List _decodeGeminiImage(Uint8List bytes) {
  for (final part in _geminiParts(_decodeJson(bytes))) {
    final inline = part['inlineData'];
    if (inline is! Map) continue;
    final encoded = inline['data'];
    if (encoded is String && encoded.isNotEmpty) return _checkedImage(encoded);
  }
  throw const AiServiceException('Gemini 未返回图片，请选择支持图片编辑的模型。');
}
