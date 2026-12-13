import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Generates the ambient player colors from track metadata or album artwork.
abstract final class NowPlayingArtworkPalette {
  /// Retains outgoing artwork colours until the incoming track has a
  /// cached artwork palette. Metadata-hash colours are not transition-safe.
  static List<Color> forTransition({
    required List<Color> current,
    List<Color>? cached,
  }) =>
      cached ?? current;

  /// Shared palette transform for the morph shell and settled player.
  static List<Color> ambientColors(List<Color> palette) => [
        palette[0],
        Color.lerp(palette[0], palette[1], 0.46)!,
        palette[1],
        palette[2],
      ];

  static List<Color> fallback({
    required String title,
    required String folderName,
    required String path,
  }) {
    var hash = 2166136261;
    for (final unit in utf8.encode('$title|$folderName|$path')) {
      hash = ((hash ^ unit) * 16777619) & 0xFFFFFFFF;
    }
    final hue = (hash % 360).toDouble();
    final first = HSLColor.fromAHSL(1, hue, 0.72, 0.54).toColor();
    final second = HSLColor.fromAHSL(1, (hue + 76) % 360, 0.68, 0.48).toColor();
    final dark = HSLColor.fromAHSL(1, hue, 0.42, 0.10).toColor();
    return [first, second, dark];
  }

  static Future<List<Color>?> extract(Uint8List bytes) async {
    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 48,
        targetHeight: 48,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;

      // Rank hue families by how much of the artwork they occupy, not by
      // the saturation of one isolated pixel. A tiny neon accent must not
      // become the full-screen ambient backdrop for an otherwise warm cover.
      const hueBucketCount = 24;
      final counts = List<int>.filled(hueBucketCount, 0);
      final redSums = List<int>.filled(hueBucketCount, 0);
      final greenSums = List<int>.filled(hueBucketCount, 0);
      final blueSums = List<int>.filled(hueBucketCount, 0);
      final saturationSums = List<double>.filled(hueBucketCount, 0);
      for (var y = 1; y < image.height; y += 3) {
        for (var x = 1; x < image.width; x += 3) {
          final offset = (y * image.width + x) * 4;
          final alpha = data.getUint8(offset + 3);
          if (alpha < 180) continue;
          final color = Color.fromARGB(
            alpha,
            data.getUint8(offset),
            data.getUint8(offset + 1),
            data.getUint8(offset + 2),
          );
          final hsl = HSLColor.fromColor(color);
          if (hsl.lightness < 0.12 ||
              hsl.lightness > 0.88 ||
              hsl.saturation < 0.18) {
            continue;
          }
          final bucket = (hsl.hue / 360 * hueBucketCount)
              .floor()
              .clamp(0, hueBucketCount - 1)
              .toInt();
          counts[bucket]++;
          redSums[bucket] += color.red;
          greenSums[bucket] += color.green;
          blueSums[bucket] += color.blue;
          saturationSums[bucket] += hsl.saturation;
        }
      }

      final candidates = <
          ({Color color, double saturation, double hue, double score})>[];
      for (var bucket = 0; bucket < hueBucketCount; bucket++) {
        final count = counts[bucket];
        if (count == 0) continue;
        final saturation = saturationSums[bucket] / count;
        candidates.add((
          color: Color.fromARGB(
            255,
            redSums[bucket] ~/ count,
            greenSums[bucket] ~/ count,
            blueSums[bucket] ~/ count,
          ),
          saturation: saturation,
          hue: (bucket + 0.5) * 360 / hueBucketCount,
          score: count * (0.75 + saturation * 0.25),
        ));
      }
      if (candidates.isEmpty) return null;
      candidates.sort((a, b) => b.score.compareTo(a.score));
      final primary = candidates.first;
      if (primary.saturation < 0.22) return null;
      final secondary = candidates.firstWhere(
        (item) {
          final distance = (item.hue - primary.hue).abs();
          return item.saturation > 0.25 &&
              math.min(distance, 360 - distance) > 32;
        },
        orElse: () => (
          color: HSLColor.fromAHSL(
            1,
            (primary.hue + 76) % 360,
            0.68,
            0.48,
          ).toColor(),
          saturation: 0.68,
          hue: (primary.hue + 76) % 360,
          score: 0,
        ),
      );
      final darkColor = HSLColor.fromColor(primary.color)
          .withLightness(0.10)
          .withSaturation(0.48)
          .toColor();
      return [primary.color, secondary.color, darkColor];
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }
}
