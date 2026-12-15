import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'ai_retouch_api.dart';

// Some decoders can display partial frames even when the response was cut off.
// Check the container ending in addition to the API's file signature check.
bool _complete(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final end = bytes.length;
  if (data.getUint16(0) == 0xffd8) return data.getUint16(end - 2) == 0xffd9;
  if (data.getUint32(0) == 0x89504e47) {
    return data.getUint32(end - 8) == 0x49454e44; // PNG IEND
  }
  return data.getUint32(0) == 0x52494646 && // WebP RIFF
      data.getUint32(4, Endian.little) == end - 8;
}

/// Validate a generated sample in memory without opening an editor or saving it.
Future<({int width, int height})> validateAiTestImage(Uint8List bytes) async {
  const invalid = AiServiceException('出图结果无法解码，请检查模型和图片格式。');
  if (bytes.length > 16 * 1024 * 1024) {
    throw const AiServiceException('生成的图片超过 16 MB。');
  }
  if (bytes.length < 12 || !_complete(bytes)) throw invalid;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width, height = descriptor.height;
    final edge = math.max(width, height);
    if (width < 1 || height < 1 || edge > 8192 || width * height > 16777216) {
      throw const AiServiceException('出图尺寸超出支持范围，请降低模型的输出分辨率。');
    }
    final scale = math.min(1.0, 64 / edge);
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (width * scale).round()),
      targetHeight: math.max(1, (height * scale).round()),
    );
    if (codec.frameCount != 1) {
      throw const AiServiceException('请使用返回静态图片的出图模型。');
    }
    final frame = await codec.getNextFrame();
    frame.image.dispose();
    return (width: width, height: height);
  } on AiServiceException {
    rethrow;
  } catch (_) {
    throw invalid;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
