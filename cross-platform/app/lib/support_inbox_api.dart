import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'domain.dart';

String supportRequestId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return [
    hex.substring(0, 8),
    hex.substring(8, 12),
    hex.substring(12, 16),
    hex.substring(16, 20),
    hex.substring(20),
  ].join('-');
}

class SupportInboxApi {
  const SupportInboxApi();

  static final _note = RegExp(r'^HV-[2-9A-HJ-NP-Z]{12}$');
  static final _uuid = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$');

  Future<String> donationNote(String channel, String requestId) async {
    final reply = await _post('support/notes', {
      'channel': channel,
      'requestId': requestId,
    });
    final note = reply['note'];
    if (reply['channel'] != channel ||
        note is! String ||
        !_note.hasMatch(note)) {
      throw const AppFailure('付款备注未能确认，请重试。');
    }
    return note;
  }

  Future<String> sendFeedback(
    String message, {
    required String requestId,
    String contact = '',
    Json? diagnostics,
  }) async {
    final reply = await _post('feedback', {
      'requestId': requestId,
      'message': message,
      if (contact.isNotEmpty) 'contact': contact,
      'diagnostics': ?diagnostics,
    });
    final id = reply['id'];
    if (id is! String || !_uuid.hasMatch(id)) {
      throw const AppFailure('反馈回执未能确认，请重试。');
    }
    return id;
  }

  Future<Json> _post(String endpoint, Json body) async {
    const timeout = Duration(seconds: 12);
    const failed = AppFailure('服务暂不可用，请稍后重试。');
    final payload = utf8.encode(jsonEncode(body));
    if (payload.length > 272 * 1024) {
      throw const AppFailure('附带的诊断过大，请重新生成。');
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final uri = Uri.https('huevia.cc', '/preset-library/app/$endpoint');
      final request = await client.postUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.contentLength = payload.length;
      request.add(payload);
      final response = await request.close().timeout(timeout);
      if (response.statusCode == HttpStatus.notFound ||
          response.statusCode == HttpStatus.methodNotAllowed) {
        throw AppFailure(
          endpoint == 'support/notes' ? '付款备注服务暂不可用。' : '反馈服务暂不可用。',
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (bytes.length + chunk.length > 8192) throw failed;
        bytes.add(chunk);
      }
      final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (decoded is! Map) throw failed;
      if (response.statusCode != HttpStatus.ok &&
          response.statusCode != HttpStatus.created) {
        final error = decoded['error'];
        final message = error is Map ? error['message'] : null;
        if (message is String && message.isNotEmpty && message.length <= 160) {
          throw AppFailure(message);
        }
        throw failed;
      }
      return object(decoded);
    } on TimeoutException {
      throw const AppFailure('服务器响应超时，请重试。');
    } on FormatException {
      throw failed;
    } on IOException {
      throw failed;
    } finally {
      client.close(force: true);
    }
  }
}
