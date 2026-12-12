import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Builds BitChord DEFAULT-style artwork colour mesh data off the live player
/// paint path. The returned image is a tiny, pre-softened texture.
abstract final class NowPlayingArtworkMesh {
  static const int textureSize = 32;
  static const int _gridSize = 6;
  static const int _sourceSize = 120;

  static Future<Uint8List?> extractPixels(
    Uint8List encodedArtwork, {
    int seed = 0,
  }) async {
    ui.Codec? codec;
    ui.Image? source;
    try {
      codec = await ui.instantiateImageCodec(
        encodedArtwork,
        targetWidth: _sourceSize,
        targetHeight: _sourceSize,
      );
      source = (await codec.getNextFrame()).image;
      final data = await source.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;

      final sums = List<int>.filled(_gridSize * _gridSize * 3, 0);
      final counts = List<int>.filled(_gridSize * _gridSize, 0);
      for (var y = 0; y < source.height; y++) {
        final row = ((_gridSize - 1 - y) * _gridSize ~/ source.height)
            .clamp(0, _gridSize - 1).toInt();
        for (var x = 0; x < source.width; x++) {
          final column = (x * _gridSize ~/ source.width)
              .clamp(0, _gridSize - 1)
              .toInt();
          final cell = row * _gridSize + column;
          final offset = (y * source.width + x) * 4;
          sums[cell * 3] += data.getUint8(offset);
          sums[cell * 3 + 1] += data.getUint8(offset + 1);
          sums[cell * 3 + 2] += data.getUint8(offset + 2);
          counts[cell]++;
        }
      }

      final grid = List<int>.generate(_gridSize * _gridSize * 4, (index) {
        final cell = index ~/ 4;
        final channel = index % 4;
        if (channel == 3) return 255;
        final count = counts[cell].clamp(1, 1 << 30).toInt();
        return ((sums[cell * 3 + channel] ~/ count) + 4).clamp(0, 255).toInt();
      });

      // Preserve neighbouring colour relationships while moving the reflected
      // field away from the exact horizontal positions of faces and lettering.
      final mirror = seed.isEven;
      final shift = seed.abs() % _gridSize;
      final arranged = List<int>.from(grid);
      for (var row = 1; row < _gridSize; row++) {
        for (var column = 0; column < _gridSize; column++) {
          final sourceColumn = mirror ? _gridSize - 1 - column : column;
          final shifted = (sourceColumn + shift) % _gridSize;
          final from = (row * _gridSize + shifted) * 4;
          final to = (row * _gridSize + column) * 4;
          for (var channel = 0; channel < 4; channel++) {
            arranged[to + channel] = grid[from + channel];
          }
        }
      }

      var pixels = _resample(arranged);
      for (var pass = 0; pass < 3; pass++) {
        pixels = _blurPass(_blurPass(pixels, horizontal: true), horizontal: false);
      }
      return _liftShadowTones(pixels);
    } catch (_) {
      return null;
    } finally {
      source?.dispose();
      codec?.dispose();
    }
  }

  static Future<ui.Image> decode(Uint8List pixels) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels,
      textureSize,
      textureSize,
      ui.PixelFormat.rgba8888,
      completer.complete,
      rowBytes: textureSize * 4,
    );
    return completer.future;
  }

  static Uint8List _resample(List<int> grid) {
    final output = Uint8List(textureSize * textureSize * 4);
    for (var y = 0; y < textureSize; y++) {
      final gy = y * (_gridSize - 1) / (textureSize - 1);
      final y0 = gy.floor();
      final y1 = math.min(y0 + 1, _gridSize - 1).toInt();
      final fy = gy - y0;
      for (var x = 0; x < textureSize; x++) {
        final gx = x * (_gridSize - 1) / (textureSize - 1);
        final x0 = gx.floor();
        final x1 = math.min(x0 + 1, _gridSize - 1).toInt();
        final fx = gx - x0;
        final target = (y * textureSize + x) * 4;
        final a = (y0 * _gridSize + x0) * 4;
        final b = (y0 * _gridSize + x1) * 4;
        final c = (y1 * _gridSize + x0) * 4;
        final d = (y1 * _gridSize + x1) * 4;
        for (var channel = 0; channel < 4; channel++) {
          final top = ui.lerpDouble(
            grid[a + channel].toDouble(),
            grid[b + channel].toDouble(),
            fx,
          )!;
          final bottom = ui.lerpDouble(
            grid[c + channel].toDouble(),
            grid[d + channel].toDouble(),
            fx,
          )!;
          output[target + channel] = ui.lerpDouble(top, bottom, fy)!
              .round()
              .clamp(0, 255)
              .toInt();
        }
      }
    }
    return output;
  }

  // Dark artwork regions otherwise collapse into a black lower canvas. Lift
  // only deep shadows toward a warm sampled-neutral tone; preserve mid/highlights.
  static Uint8List _liftShadowTones(Uint8List input) {
    final output = Uint8List.fromList(input);
    const target = [104.0, 88.0, 70.0];
    for (var offset = 0; offset < output.length; offset += 4) {
      final red = output[offset].toDouble();
      final green = output[offset + 1].toDouble();
      final blue = output[offset + 2].toDouble();
      final luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722;
      if (luminance >= 72) continue;
      final lift = ((72 - luminance) / 72).clamp(0.0, 1.0) * 0.82;
      output[offset] = ui.lerpDouble(red, target[0], lift)!.round();
      output[offset + 1] = ui.lerpDouble(green, target[1], lift)!.round();
      output[offset + 2] = ui.lerpDouble(blue, target[2], lift)!.round();
    }
    return output;
  }

  static Uint8List _blurPass(Uint8List input, {required bool horizontal}) {
    final output = Uint8List(input.length);
    for (var y = 0; y < textureSize; y++) {
      for (var x = 0; x < textureSize; x++) {
        final target = (y * textureSize + x) * 4;
        for (var channel = 0; channel < 4; channel++) {
          var total = 0;
          for (var delta = -1; delta <= 1; delta++) {
            final sx = horizontal
                ? (x + delta).clamp(0, textureSize - 1).toInt()
                : x;
            final sy = horizontal
                ? y
                : (y + delta).clamp(0, textureSize - 1).toInt();
            total += input[(sy * textureSize + sx) * 4 + channel];
          }
          output[target + channel] = (total / 3).round();
        }
      }
    }
    return output;
  }
}

/// Draws the mesh from the artwork's bottom edge down, holding its first row
/// above the seam so the cover and ambient field meet without a hard join.
class NowPlayingArtworkMeshBackdrop extends StatelessWidget {
  const NowPlayingArtworkMeshBackdrop({
    required this.image,
    required this.fallbackColors,
    this.seamFraction = 0.56,
    this.lyricsMode = false,
    super.key,
  });

  final ui.Image? image;
  final List<Color> fallbackColors;
  final double seamFraction;
  final bool lyricsMode;

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _NowPlayingArtworkMeshPainter(
          image: image,
          fallbackColors: fallbackColors,
          seamFraction: seamFraction,
          lyricsMode: lyricsMode,
        ),
        size: Size.infinite,
      );
}

class _NowPlayingArtworkMeshPainter extends CustomPainter {
  const _NowPlayingArtworkMeshPainter({
    required this.image,
    required this.fallbackColors,
    required this.seamFraction,
    required this.lyricsMode,
  });

  final ui.Image? image;
  final List<Color> fallbackColors;
  final double seamFraction;
  final bool lyricsMode;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: fallbackColors,
        ).createShader(bounds),
    );

    final mesh = image;
    if (mesh != null && size.width > 0 && size.height > 0) {
      final seamY = (size.height * seamFraction)
          .clamp(0.0, size.height)
          .toDouble();
      final paint = Paint()..filterQuality = FilterQuality.medium;
      if (seamY > 0) {
        canvas.drawImageRect(
          mesh,
          Rect.fromLTWH(0, 0, mesh.width.toDouble(), 1),
          Rect.fromLTWH(0, 0, size.width, seamY),
          paint,
        );
      }
      if (seamY < size.height) {
        canvas.drawImageRect(
          mesh,
          Rect.fromLTWH(0, 0, mesh.width.toDouble(), mesh.height.toDouble()),
          Rect.fromLTWH(0, seamY, size.width, size.height - seamY),
          paint,
        );
      }
    }

    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: lyricsMode ? 0.10 : 0.015),
            Colors.black.withValues(alpha: lyricsMode ? 0.24 : 0.065),
          ],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(covariant _NowPlayingArtworkMeshPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.seamFraction != seamFraction ||
      oldDelegate.lyricsMode != lyricsMode ||
      !listEquals(oldDelegate.fallbackColors, fallbackColors);
}
