import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'ai_color_plan.dart';
import 'ai_ark_errors.dart';
import 'ai_retouch_providers.dart';

export 'ai_retouch_providers.dart';

part 'ai_retouch_aliyun.dart';
part 'ai_dashscope_tasks.dart';
part 'ai_retouch_gemini.dart';

enum AiBillingMode { none, balance, usage }

// Limit untrusted error bodies, even if a gateway omits Content-Length.
Future<Object?> _readErrorBody(http.StreamedResponse response) async {
  const limit = 16 * 1024;
  if ((response.contentLength ?? 0) > limit) return null;
  final body = BytesBuilder(copy: false);
  await for (final chunk in response.stream) {
    if (body.length + chunk.length > limit) return null;
    body.add(chunk);
  }
  try {
    return jsonDecode(utf8.decode(body.takeBytes()));
  } on FormatException {
    return null;
  }
}

/// A model listing is evidence of connectivity, not permission to run an edit.
class AiConnectionResult {
  const AiConnectionResult(this.message, {this.needsConfirmation = false});

  final String message;
  final bool needsConfirmation;
}

/// API responses and platform exceptions can contain private request data.
/// Only these locally defined messages may reach the interface.
class AiServiceException implements Exception {
  const AiServiceException(
    this.message, {
    this.serverError = false,
    this.requestId,
    this.httpStatus,
    this.errorCode,
  });
  final String message;
  final bool serverError;
  final String? requestId;
  final int? httpStatus;
  final String? errorCode;
  @override
  String toString() => message;
}

class AiServiceConfig {
  const AiServiceConfig({
    this.provider = AiProvider.custom,
    this.baseUrl = '',
    this.apiKey = '',
    this.colorModel = '',
    this.imageModel = '',
    this.billingMode = AiBillingMode.none,
    this.billingPath = '',
    this.billingField = '',
    this.currency = 'CNY',
  });

  factory AiServiceConfig.preset(AiProvider provider) => AiServiceConfig(
    provider: provider,
    baseUrl: provider.baseUrl,
    colorModel: provider.colorModels.keys.firstOrNull ?? '',
    imageModel: provider.imageModels.keys.firstOrNull ?? '',
  );

  final AiProvider provider;
  final String baseUrl, apiKey, colorModel, imageModel;
  final AiBillingMode billingMode;
  final String billingPath, billingField, currency;

  String get host {
    final uri = Uri.tryParse(baseUrl.trim());
    return uri != null && uri.userInfo.isEmpty ? uri.authority : '';
  }

  bool get hasKey => apiKey.trim().isNotEmpty;
  bool get canColor => hasKey && colorModel.trim().isNotEmpty;
  bool get canGenerate => hasKey && imageModel.trim().isNotEmpty;
  // Existing settings must remain readable so users can replace a retired
  // ID without re-entering their API key or changing providers.
  void checkImageModel() {
    if (provider == AiProvider.openai &&
        imageModel.trim() == 'chatgpt-image-latest') {
      throw const AiServiceException(
        'OpenAI 已停用 chatgpt-image-latest，请改选 GPT Image 2.6 Flare 或 Sunburst。',
      );
    }
  }

  bool get supportsImageTasks =>
      provider == AiProvider.aliyun &&
      const {
        'qwen-image-2.1-turbo',
        'qwen-image-2.1-pro',
        'qwen-image-3.0',
        'qwen-image-3.0-pro',
      }.contains(imageModel.trim());
  bool get canQuery =>
      hasKey &&
      billingMode != AiBillingMode.none &&
      billingPath.trim().isNotEmpty &&
      billingField.trim().isNotEmpty;

  static Uri _https(String value) {
    const invalid = AiServiceException('请填写完整的 HTTPS 地址，不含账号、密钥、查询串或片段。');
    if (value.length > 2048 ||
        value.contains(RegExp(r'[\x00-\x20\x7f\\@?#%]')) ||
        value.split('/').any((s) => s == '.' || s == '..')) {
      throw invalid;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.port <= 0 ||
        uri.port > 65535 ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw invalid;
    }
    return uri;
  }

  Uri get _base => _https(baseUrl.trim());

  Uri _endpoint(String relative) {
    final base = _base;
    return base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$relative',
    );
  }

  Uri get _billingUri {
    final value = billingPath.trim();
    // A full same-origin URL also allows billing outside the API's /v1 prefix.
    if (value.toLowerCase().startsWith('https://')) {
      final uri = _https(value);
      if (uri.origin != _base.origin) {
        throw const AiServiceException('账单接口须与服务地址使用同一主机和端口。');
      }
      return uri;
    }
    final segments = value.replaceFirst(RegExp('^/'), '').split('/');
    if (value.length > 1024 ||
        segments.any(
          (s) =>
              s == '.' ||
              s == '..' ||
              !RegExp(r'^[A-Za-z0-9_~.-]+$').hasMatch(s),
        )) {
      throw const AiServiceException('请填写有效的账单路径，例如 /billing/balance。');
    }
    return _endpoint(segments.join('/'));
  }

  void validate() {
    if (provider != AiProvider.custom && baseUrl.trim() != provider.baseUrl) {
      throw const AiServiceException('内置服务地址不匹配，请重新选择服务商。');
    }
    if (baseUrl.trim().isNotEmpty || hasKey) _base;
    if (hasKey &&
        (!RegExp(r'^[!-~]+$').hasMatch(apiKey.trim()) ||
            apiKey.trim().length > 4096)) {
      throw const AiServiceException('请只填写 API Key，不含空格或 Bearer 前缀。');
    }
    for (final model in [colorModel, imageModel]) {
      if (model.length > 256 || model.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        throw const AiServiceException('模型名称过长或包含无效字符。');
      }
      // Gemini places the model ID in the URL. Never allow path components.
      if (provider == AiProvider.gemini &&
          model.trim().isNotEmpty &&
          !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(model.trim())) {
        throw const AiServiceException('请填写 Gemini 模型 ID，无需 models/ 前缀。');
      }
    }
    if (billingMode != AiBillingMode.none && hasKey) {
      _billingUri;
      final field = billingField.trim();
      if (field.length > 192 ||
          !RegExp(r'^[a-zA-Z_0-9-]+(\.[a-zA-Z_0-9-]+)*$').hasMatch(field)) {
        throw const AiServiceException('请填写账单数值字段，例如 data.balance。');
      }
    }
  }

  factory AiServiceConfig._read(AiProvider provider, Map<String, dynamic> v) {
    final config = AiServiceConfig(
      provider: provider,
      baseUrl: v['baseUrl'] as String,
      apiKey: v['apiKey'] as String,
      colorModel: v['colorModel'] as String,
      imageModel: v['imageModel'] as String,
      billingMode: AiBillingMode.values.byName(v['billingMode'] as String),
      billingPath: v['billingPath'] as String,
      billingField: v['billingField'] as String,
      currency: v['currency'] as String,
    );
    config.validate();
    return config;
  }

  Map<String, String> _record({bool stripKey = false}) => {
    'baseUrl': baseUrl.trim(),
    'apiKey': stripKey ? '' : apiKey.trim(),
    'colorModel': colorModel.trim(),
    'imageModel': imageModel.trim(),
    'billingMode': billingMode.name,
    'billingPath': billingPath.trim(),
    'billingField': billingField.trim(),
    'currency': currency.trim(),
  };

  AiServiceConfig withoutKey() =>
      AiServiceConfig._read(provider, _record(stripKey: true));
}

typedef AiServiceProfiles = ({
  AiProvider active,
  Map<AiProvider, AiServiceConfig> saved,
});

/// One atomic secure record per Huevia account, with a separate key per provider.
class AiServiceStore {
  const AiServiceStore({this.owner = ''});
  final String owner;
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
  );
  String get _key => 'huevia.ai.v1.${sha256.convert(utf8.encode(owner))}';

  Future<AiServiceConfig> load() async {
    final profiles = await loadProfiles();
    return profiles.saved[profiles.active] ?? const AiServiceConfig();
  }

  Future<AiServiceProfiles> loadProfiles() async {
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) {
        return (
          active: AiProvider.doubao,
          saved: <AiProvider, AiServiceConfig>{},
        );
      }
      final v = jsonDecode(raw) as Map<String, dynamic>;
      // Existing addresses keep their original protocol even if they happen
      // to point at a built-in provider. A read alone never migrates a secret.
      if (!v.containsKey('profiles')) {
        const p = AiProvider.custom;
        return (active: p, saved: {p: AiServiceConfig._read(p, v)});
      }
      final active = AiProvider.values.byName(v['active'] as String);
      final saved = <AiProvider, AiServiceConfig>{};
      for (final entry in (v['profiles'] as Map<String, dynamic>).entries) {
        final provider = AiProvider.values.byName(entry.key);
        saved[provider] = AiServiceConfig._read(
          provider,
          entry.value as Map<String, dynamic>,
        );
      }
      if (!saved.containsKey(active)) throw const FormatException();
      return (active: active, saved: saved);
    } catch (_) {
      throw const AiServiceException('读取本机 AI 服务配置失败，请重新设置。');
    }
  }

  Future<void> save(AiServiceConfig config, {bool activate = true}) async {
    config.validate();
    final profiles = await loadProfiles();
    profiles.saved[config.provider] = config;
    final active = activate || !profiles.saved.containsKey(profiles.active)
        ? config.provider
        : profiles.active;
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode({
          'active': active.name,
          'profiles': {
            for (final entry in profiles.saved.entries)
              entry.key.name: entry.value._record(),
          },
        }),
      );
    } catch (_) {
      throw const AiServiceException('无法安全保存 AI 服务配置，请重试。');
    }
  }

  Future<void> clear() async {
    try {
      await _storage.delete(key: _key);
    } catch (_) {
      throw const AiServiceException('无法移除本机 AI 服务配置，请重试。');
    }
  }
}

const _mib = 1024 * 1024;
const _invalidReply = AiServiceException('服务返回格式不兼容，请检查地址、模型或接口设置。');
const _cancelled = AiServiceException('已停止等待，服务商仍可能处理已发送的请求。');

Map<String, dynamic> _decodeJson(Uint8List bytes) {
  final data = jsonDecode(utf8.decode(bytes));
  if (data is! Map<String, dynamic>) throw _invalidReply;
  if (data['success'] == false ||
      (data['error'] != null &&
          data['error'] != false &&
          data['error'] != 0 &&
          data['error'] != '')) {
    throw const AiServiceException('服务商未完成请求，请检查模型、密钥权限和可用额度。');
  }
  return data;
}

Uint8List _decodeImage(Uint8List bytes) {
  final data = _decodeJson(bytes)['data'];
  if (data is! List || data.isEmpty || data.first is! Map) throw _invalidReply;
  final first = data.first as Map;
  final encoded = first['b64_json'];
  if (encoded is! String || encoded.isEmpty) {
    if (first['url'] is String) {
      throw const AiServiceException('服务只返回了图片链接，请选择支持 b64_json 的出图模型。');
    }
    throw _invalidReply;
  }
  return _checkedImage(encoded);
}

Uint8List _checkedImage(String encoded) {
  if (encoded.startsWith('data:')) {
    encoded = encoded.replaceFirst(
      RegExp(r'^data:image/(png|jpeg|webp);base64,'),
      '',
    );
  }
  return _checkedImageBytes(base64Decode(encoded));
}

Uint8List _checkedImageBytes(Uint8List b) {
  if (b.length > 16 * _mib) throw const AiServiceException('生成的图片超过 16 MB。');
  if (b.length < 12 ||
      !((b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) ||
          (b[0] == 137 && b[1] == 80 && b[2] == 78 && b[3] == 71) ||
          (String.fromCharCodes(b, 0, 4) == 'RIFF' &&
              String.fromCharCodes(b, 8, 12) == 'WEBP'))) {
    throw const AiServiceException('未收到可用的 JPEG、PNG 或 WebP 图片。');
  }
  // Full decode, pixel bounds and metadata removal run in the native editor.
  return b;
}

class AiRetouchApi {
  AiRetouchApi(this.config, {http.Client? client, this.timeout})
    : _injected = client;

  final AiServiceConfig config;
  final http.Client? _injected;
  final Duration? timeout;
  final _abort = Completer<void>();
  String? _completedImageTask;
  String? get completedImageTask => _completedImageTask;

  void cancel() {
    if (!_abort.isCompleted) _abort.complete();
  }

  void _check() {
    if (_abort.isCompleted) throw _cancelled;
    config.validate();
    if (!config.hasKey) throw const AiServiceException('请先设置 API Key。');
  }

  void _checkPhoto(Uint8List jpeg, String prompt) {
    _check();
    if (prompt.trim().isEmpty || prompt.length > 4000) {
      throw const AiServiceException('请填写修图要求，最多 4000 个字符。');
    }
    if (jpeg.length < 4 ||
        jpeg[0] != 0xff ||
        jpeg[1] != 0xd8 ||
        jpeg[2] != 0xff ||
        jpeg.length > 12 * _mib) {
      throw const AiServiceException('需要不超过 12 MB 的 JPEG 预览图。');
    }
  }

  Future<AiConnectionResult> testConnection() async {
    _check();
    final uri = switch (config.provider) {
      AiProvider.aliyun => config._base.replace(
        path: '/api/v1/models',
        queryParameters: {'page_size': '20'},
      ),
      AiProvider.gemini =>
        config
            ._endpoint('models')
            .replace(queryParameters: {'pageSize': '1000'}),
      _ => config._endpoint('models'),
    };
    final result = await _get(uri, maxBytes: 2 * _mib);
    final output = result['output'];
    final (models, idField) = switch (config.provider) {
      AiProvider.aliyun => (output is Map ? output['models'] : null, 'model'),
      AiProvider.gemini => (result['models'], 'name'),
      _ => (result['data'], 'id'),
    };
    if (models is! List) {
      throw const AiServiceException('模型列表格式不兼容，未能验证服务。');
    }
    final ids = <String>{};
    for (final model in models.whereType<Map>()) {
      final id = model[idField];
      if (id is String && id.trim().isNotEmpty) {
        ids.add(
          config.provider == AiProvider.gemini
              ? id.replaceFirst(RegExp('^models/'), '')
              : id,
        );
      }
    }
    if (models.isNotEmpty && ids.isEmpty) throw _invalidReply;
    final found = <String>[], absent = <String>[];
    for (final entry in {
      if (config.canColor) '调色': config.colorModel.trim(),
      if (config.canGenerate) '出图': config.imageModel.trim(),
    }.entries) {
      (ids.contains(entry.value) ? found : absent).add(entry.key);
    }
    // Only one page is requested. A missing ID is not a failed connection.
    final listed = found.isEmpty ? '' : '已找到${found.join('和')}模型。';
    if (absent.isNotEmpty) {
      final scope = config.provider == AiProvider.aliyun ? '列表首页' : '返回列表中';
      return AiConnectionResult(
        '$listed$scope未找到${absent.join('和')}模型。\n请核对模型 ID 和开通权限。',
        needsConfirmation: true,
      );
    }
    return AiConnectionResult(
      '${listed.isEmpty ? '已读取模型列表。' : listed}\n未发送照片，未验证修图权限。',
    );
  }

  Future<num> queryBalance() async {
    _check();
    if (!config.canQuery) throw const AiServiceException('服务未配置账单查询。');
    dynamic value = await _get(config._billingUri);
    for (final part in config.billingField.trim().split('.')) {
      if (value is Map) {
        value = value[part];
      } else if (value is List) {
        final i = int.tryParse(part);
        value = i != null && i >= 0 && i < value.length ? value[i] : null;
      } else {
        value = null;
        break;
      }
    }
    final number = value is String ? num.tryParse(value.trim()) : value;
    if (number is! num || !number.isFinite) {
      throw const AiServiceException('未查到有效数值，请核对账单路径和返回字段。');
    }
    return number;
  }

  Future<Map<String, dynamic>> adjust({
    required Uint8List jpeg,
    required String prompt,
    bool review = false,
    bool hasPreset = false,
  }) async {
    _checkPhoto(jpeg, prompt);
    if (!config.canColor) throw const AiServiceException('请先设置调色模型。');
    final instruction = AiColorPlan.instruction(
      review: review,
      hasPreset: hasPreset,
    );
    if (config.provider == AiProvider.gemini) {
      final answer = await _send(
        _geminiRequest(
          config,
          jpeg,
          prompt,
          _abort.future,
          instruction: instruction,
        ),
        seconds: 90,
        decode: _decodeJson,
      );
      return _parseAdjustments(_geminiText(answer));
    }
    final request = http.AbortableRequest(
      'POST',
      config._endpoint('chat/completions'),
      abortTrigger: _abort.future,
    )..headers['Content-Type'] = 'application/json; charset=utf-8';
    request.bodyBytes = utf8.encode(
      jsonEncode({
        'model': config.colorModel.trim(),
        if (config.provider == AiProvider.aliyun) 'enable_thinking': false,
        if (config.provider == AiProvider.doubao)
          'thinking': {'type': 'disabled'},
        'response_format': {'type': 'json_object'},
        'messages': [
          {'role': 'system', 'content': instruction},
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': prompt.trim()},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:image/jpeg;base64,${base64Encode(jpeg)}',
                },
              },
            ],
          },
        ],
      }),
    );
    final answer = await _send(request, seconds: 90, decode: _decodeJson);
    final choices = answer['choices'];
    if (choices is! List || choices.isEmpty || choices.first is! Map) {
      throw _invalidColor;
    }
    final message = (choices.first as Map)['message'];
    if (message is! Map || message['content'] is! String) throw _invalidColor;
    return _parseAdjustments(message['content'] as String);
  }

  static const _invalidColor = AiServiceException(
    '未收到有效的调色参数，请检查模型是否支持图像和 JSON 输出。',
  );

  Map<String, dynamic> _parseAdjustments(String text) {
    const invalid = _invalidColor;
    final content = text.trim();
    final raw =
        content.startsWith('```') &&
            content.endsWith('```') &&
            content.length >= 6
        ? content
              .substring(3, content.length - 3)
              .replaceFirst(RegExp('^json', caseSensitive: false), '')
        : content;
    try {
      return AiColorPlan.parse(raw);
    } catch (_) {
      throw invalid;
    }
  }

  Future<Uint8List> generate({
    required Uint8List jpeg,
    required String prompt,
    bool useTask = false,
    void Function(String status)? onTaskStatus,
    void Function(int received, int? total)? onReceive,
  }) async {
    _completedImageTask = null;
    _checkPhoto(jpeg, prompt);
    if (!config.canGenerate) throw const AiServiceException('请先设置出图模型。');
    config.checkImageModel();
    if (useTask) {
      if (!config.supportsImageTasks) {
        throw const AiServiceException('这个模型不支持异步出图，请使用同步方式。');
      }
      return _runImageTask(jpeg, prompt, onTaskStatus, onReceive).timeout(
        timeout ?? const Duration(minutes: 4),
        onTimeout: () {
          cancel();
          throw const AiServiceException('等待百炼任务超时。任务可能仍在处理，请先核对用量。');
        },
      );
    }
    final http.BaseRequest request = switch (config.provider) {
      AiProvider.gemini => _geminiRequest(config, jpeg, prompt, _abort.future),
      AiProvider.aliyun => _dashScopeImageRequest(
        config,
        jpeg,
        prompt,
        _abort.future,
      ),
      AiProvider.doubao =>
        http.AbortableRequest(
            'POST',
            config._endpoint('images/generations'),
            abortTrigger: _abort.future,
          )
          ..headers['Content-Type'] = 'application/json; charset=utf-8'
          ..bodyBytes = utf8.encode(
            jsonEncode({
              'model': config.imageModel.trim(),
              'prompt': prompt.trim(),
              'image': 'data:image/jpeg;base64,${base64Encode(jpeg)}',
              'response_format': 'b64_json',
            }),
          ),
      AiProvider.openai || AiProvider.custom =>
        http.AbortableMultipartRequest(
            'POST',
            config._endpoint('images/edits'),
            abortTrigger: _abort.future,
          )
          ..fields.addAll({
            'model': config.imageModel.trim(),
            'prompt': prompt.trim(),
            'n': '1',
            // Ask for a photographic output with less transfer overhead than
            // lossless PNG. Keep custom endpoints on their existing protocol.
            if (config.provider == AiProvider.openai &&
                AiProvider.openai.imageModels.containsKey(
                  config.imageModel.trim(),
                )) ...{
              'output_format': 'jpeg',
              'output_compression': '95',
              'size': 'auto',
            },
          })
          ..files.add(
            http.MultipartFile.fromBytes(
              'image',
              jpeg,
              filename: 'photo.jpg',
              contentType: http.MediaType('image', 'jpeg'),
            ),
          ),
    };
    return _send(
      request,
      seconds: 210,
      maxBytes: 23 * _mib,
      onReceive: onReceive,
      decode: switch (config.provider) {
        AiProvider.aliyun => _decodeDashScopeImage,
        AiProvider.gemini => _decodeGeminiImage,
        _ => _decodeImage,
      },
    );
  }

  Future<Map<String, dynamic>> _get(
    Uri uri, {
    int maxBytes = 256 * 1024,
    http.Client? taskClient,
  }) => _send(
    http.AbortableRequest('GET', uri, abortTrigger: _abort.future),
    seconds: 18,
    taskClient: taskClient,
    maxBytes: maxBytes,
    decode: _decodeJson,
  );

  Future<T> _send<T>(
    http.BaseRequest request, {
    required int seconds,
    required T Function(Uint8List) decode,
    int maxBytes = 256 * 1024,
    bool signedResult = false,
    http.Client? taskClient,
    void Function(int received, int? total)? onReceive,
  }) async {
    if (_abort.isCompleted) throw _cancelled;
    if (signedResult) {
      if (config.provider != AiProvider.aliyun ||
          request.method != 'GET' ||
          !_trustedResult(request.url)) {
        throw const AiServiceException('百炼图片下载地址不受信任，已停止下载。');
      }
    } else if (config.provider == AiProvider.gemini) {
      request.headers['x-goog-api-key'] = config.apiKey.trim();
    } else {
      request.headers['Authorization'] = 'Bearer ${config.apiKey.trim()}';
    }
    request
      ..followRedirects = false
      ..maxRedirects = 0
      ..headers['Accept'] = signedResult ? 'image/*' : 'application/json';
    final shared = taskClient ?? _injected;
    final client = shared ?? http.Client();
    Future<T> send() async {
      final response = await client.send(request);
      if (_abort.isCompleted) throw _cancelled;
      final status = response.statusCode;
      if (status < 200 || status >= 300) {
        if (signedResult) {
          throw AiServiceException(
            '百炼已出图，下载失败（HTTP $status）。请先核对用量。',
            httpStatus: status,
          );
        }
        if ((config.provider == AiProvider.aliyun ||
                config.provider == AiProvider.doubao) &&
            status >= 400 &&
            status < 600) {
          final body = await _readErrorBody(response);
          if (_abort.isCompleted) throw _cancelled;
          if (config.provider == AiProvider.doubao) {
            final detail = arkError(status, body, response.headers);
            throw AiServiceException(
              detail.message,
              httpStatus: status,
              errorCode: detail.code,
              requestId: detail.requestId,
              serverError: status >= 500,
            );
          }
          final error = _dashScopeError(body, status: status);
          if (error != null) throw error;
        }
        throw AiServiceException(
          switch (status) {
            >= 300 && < 400 => '已阻止重定向，请直接填写最终 HTTPS 服务地址。',
            401 => '密钥无效或已过期，请检查 API Key。',
            403 => '当前密钥没有访问权限，请核对服务商授权。',
            402 => '服务商要求付费，请检查账户余额和额度。',
            404 || 405 => '接口或模型不存在，请核对服务地址、路径和模型。',
            413 => '上传的预览图超过服务商大小限制。',
            429 => '请求过于频繁或额度不足，请检查用量后再试。',
            >= 500 && < 600 => '服务商处理请求时出错（HTTP $status），请稍后再试。',
            _ => '服务请求未完成（HTTP $status），请检查配置或稍后再试。',
          },
          serverError: status >= 500 && status < 600,
          httpStatus: status,
        );
      }
      const tooLarge = AiServiceException('服务响应过大，已停止接收。');
      if ((response.contentLength ?? 0) > maxBytes) throw tooLarge;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (_abort.isCompleted) throw _cancelled;
        if (bytes.length + chunk.length > maxBytes) throw tooLarge;
        bytes.add(chunk);
        if (chunk.isNotEmpty) {
          onReceive?.call(bytes.length, response.contentLength);
        }
      }
      // Signed image downloads only inspect a few magic bytes. Sending a
      // multi-megabyte binary through a new isolate costs more than the check.
      if (!signedResult && bytes.length > 512 * 1024) {
        return compute(decode, bytes.takeBytes());
      }
      return decode(bytes.takeBytes());
    }

    try {
      return await Future.any([
        send(),
        _abort.future.then<T>((_) => throw _cancelled),
      ]).timeout(timeout ?? Duration(seconds: seconds));
    } on AiServiceException {
      rethrow;
    } on TimeoutException {
      cancel();
      throw AiServiceException(
        request.method == 'POST'
            ? '等待超时。请求可能已计费，请核对账单后再决定是否重试。'
            : '查询超时，请检查网络后重试。',
      );
    } on FormatException {
      throw _invalidReply;
    } catch (_) {
      if (_abort.isCompleted) throw _cancelled;
      throw const AiServiceException('无法连接 AI 服务，请检查网络、HTTPS 地址和证书。');
    } finally {
      if (shared == null) client.close();
    }
  }
}
