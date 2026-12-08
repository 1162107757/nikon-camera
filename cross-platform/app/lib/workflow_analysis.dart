import 'dart:math' as math;
import 'dart:typed_data';

import 'domain.dart';

/// Bounded sRGB analysis guides edits; original/RAW pixels remain in the renderer.
class WorkflowAnalysis {
  const WorkflowAnalysis({
    required this.luma,
    required this.redGreen,
    required this.blueGreen,
    required this.sharpness,
    required this.clipped,
    required this.skinSaturation,
    required this.hash,
    required this.highlights,
    required this.skin,
    required this.width,
    required this.height,
  });
  final double luma, redGreen, blueGreen, sharpness, clipped, skinSaturation;
  final String hash;
  final Uint8List highlights, skin;
  final int width, height;

  static WorkflowAnalysis fromPixels((Uint8List, int, int) input) {
    final (pixels, w, h) = input;
    if (w < 2 || h < 2 || w * h > 512 * 512 || pixels.length != w * h * 4) {
      throw const AppFailure('照片分析尺寸无效。');
    }
    final luminance = Float64List(w * h),
        highlights = Uint8List(w * h),
        skin = Uint8List(w * h);
    var count = 0, skinCount = 0, clipped = 0;
    double logY = 0, rr = 0, gg = 0, bb = 0, saturation = 0;
    for (var i = 0; i < w * h; i++) {
      if (pixels[i * 4 + 3] < 128) continue;
      final r = pixels[i * 4].toDouble(),
          g = pixels[i * 4 + 1].toDouble(),
          b = pixels[i * 4 + 2].toDouble();
      final y = .2126 * r + .7152 * g + .0722 * b;
      luminance[i] = y;
      logY += math.log(y + 4);
      count++;
      if (y > 24 && y < 232) {
        rr += r;
        gg += g;
        bb += b;
      }
      if (math.max(r, math.max(g, b)) >= 250) {
        highlights[i] = 255;
        clipped++;
      }
      final cb = 128 - .168736 * r - .331264 * g + .5 * b;
      final cr = 128 + .5 * r - .418688 * g - .081312 * b;
      if (y > 35 &&
          y < 245 &&
          cb > 75 &&
          cb < 127 &&
          cr > 135 &&
          cr < 178 &&
          r > g &&
          r > b) {
        skin[i] = 255;
        skinCount++;
        final max = math.max(r, math.max(g, b)),
            min = math.min(r, math.min(g, b));
        saturation += max <= 0 ? 0 : (max - min) / max;
      }
    }
    if (count == 0) throw const AppFailure('照片没有可分析的像素。');
    double lap = 0, lap2 = 0;
    var edges = 0;
    for (var y = 1; y < h - 1; y++) {
      for (var x = 1; x < w - 1; x++) {
        final i = y * w + x;
        if (pixels[i * 4 + 3] < 128) continue;
        final v =
            4 * luminance[i] -
            luminance[i - 1] -
            luminance[i + 1] -
            luminance[i - w] -
            luminance[i + w];
        lap += v;
        lap2 += v * v;
        edges++;
      }
    }
    var hash = BigInt.zero;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final yy = ((y + .5) * h / 8).floor().clamp(0, h - 1);
        final a = ((x + .2) * w / 9).floor().clamp(0, w - 1);
        final b = ((x + 1.2) * w / 9).floor().clamp(0, w - 1);
        hash =
            (hash << 1) |
            (luminance[yy * w + a] > luminance[yy * w + b]
                ? BigInt.one
                : BigInt.zero);
      }
    }
    return WorkflowAnalysis(
      luma: math.exp(logY / count) - 4,
      redGreen: math.log((rr + 1) / (gg + 1)),
      blueGreen: math.log((bb + 1) / (gg + 1)),
      sharpness: edges == 0
          ? 0
          : math.max(0, lap2 / edges - math.pow(lap / edges, 2)),
      clipped: clipped / count,
      skinSaturation: skinCount == 0 ? 0 : saturation / skinCount,
      hash: hash.toRadixString(16).padLeft(16, '0'),
      highlights: highlights,
      skin: skin,
      width: w,
      height: h,
    );
  }
}

int workflowHashDistance(String a, String b) {
  var bits = BigInt.parse(a, radix: 16) ^ BigInt.parse(b, radix: 16), count = 0;
  while (bits != BigInt.zero) {
    bits &= bits - BigInt.one;
    count++;
  }
  return count;
}

class ToneMatchOptions {
  const ToneMatchOptions({
    this.amount = 75,
    this.exposure = true,
    this.whiteBalance = true,
    this.color = true,
    this.skin = true,
  });
  final int amount;
  final bool exposure, whiteBalance, color, skin;
}

/// Reference colour edits + per-image exposure/chroma compensation, never crop/retouch transfer.
Json toneMatchRecipe(
  Json target,
  Json reference,
  WorkflowAnalysis ref,
  WorkflowAnalysis sample,
  ToneMatchOptions options,
) {
  final next = Recipe(data: target).data, base = Recipe(data: reference).data;
  final amount = options.amount.clamp(0, 100) / 100;
  if (amount == 0) return next;
  final original = List<int>.from(next['values'] as List),
      source = List<int>.from(base['values'] as List);
  if (original.length != 17 || source.length != 17) {
    throw const AppFailure('调色参数不完整。');
  }
  if (options.color) {
    for (final key in [
      'presetId',
      'editorPreset',
      'strength',
      'curves',
      'hsl',
      'palette',
      'cleanup',
      'cleanupData',
    ]) {
      if (base.containsKey(key)) {
        next[key] = base[key];
      } else {
        next.remove(key);
      }
    }
    for (var i = 0; i < 17; i++) {
      if (i == 1 && !options.exposure ||
          [7, 8].contains(i) && !options.whiteBalance) {
        continue;
      }
      original[i] = (original[i] * (1 - amount) + source[i] * amount).round();
    }
    next['strength'] = ((base['strength'] as num? ?? 100) * amount).round();
  }
  if (options.exposure) {
    // The shared renderer stores exposure in tenths of one EV, bounded to ±3 EV.
    final delta = (math.log((ref.luma + 8) / (sample.luma + 8)) / math.ln2 * 10)
        .clamp(-20, 20);
    original[1] = (source[1] + delta * amount).round().clamp(-30, 30);
  }
  if (options.whiteBalance) {
    original[7] =
        (source[7] +
                (ref.redGreen -
                        sample.redGreen -
                        ref.blueGreen +
                        sample.blueGreen) *
                    70 *
                    amount)
            .round()
            .clamp(-100, 100);
    original[8] =
        (source[8] +
                (ref.redGreen -
                        sample.redGreen +
                        ref.blueGreen -
                        sample.blueGreen) *
                    35 *
                    amount)
            .round()
            .clamp(-100, 100);
  }
  if (options.skin && sample.skinSaturation > .38) {
    original[9] = math
        .min(
          original[9],
          (original[9] - (sample.skinSaturation - .38) * 35 * amount).round(),
        )
        .clamp(-100, 100);
  }
  next['values'] = original;
  return next;
}

/// Local styles deliberately use the same 17-parameter renderer as ordinary edits.
Json workflowLocalStyle(String name) {
  final recipe = Recipe();
  switch (name) {
    case '温润人像':
      recipe.setValue(0, 6);
      recipe.setValue(7, 9);
      recipe.setValue(9, -7);
      recipe.setValue(4, 8);
    case '柔和胶片':
      recipe.setValue(2, -15);
      recipe.setValue(3, -10);
      recipe.setValue(4, 12);
      recipe.setValue(9, -13);
      recipe.setValue(7, 5);
    case '清透自然':
      recipe.setValue(0, 4);
      recipe.setValue(10, 9);
      recipe.setValue(11, 5);
      recipe.setValue(3, -8);
    default:
      throw const AppFailure('请选择局部预设。');
  }
  return {'values': recipe.values};
}

Json protectWorkflowPreset(
  Json source, {
  required bool highlights,
  required bool skin,
  int? strength,
}) {
  final recipe = Recipe(data: source);
  if (strength != null) recipe.data['strength'] = strength.clamp(0, 100);
  if (highlights) {
    recipe.setValue(3, math.min(recipe.values[3], -25));
    recipe.setValue(5, math.min(recipe.values[5], -8));
  }
  if (skin) {
    final hsl = recipe.data['hsl'] is List
        ? List<int>.from(recipe.data['hsl'] as List)
        : List<int>.filled(24, 0);
    if (hsl.length != 24) throw const AppFailure('HSL 参数不完整。');
    hsl[1] = math.min(hsl[1], -8);
    hsl[4] = math.min(hsl[4], -12);
    recipe.data['hsl'] = hsl;
  }
  return recipe.data;
}
