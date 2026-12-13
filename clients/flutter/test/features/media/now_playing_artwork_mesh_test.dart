import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/now_playing_artwork_mesh.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('small vivid accent does not dominate the full ambient mesh', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 120, 120),
      ui.Paint()..color = const ui.Color(0xFF8A2635),
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 20, 20),
      ui.Paint()..color = const ui.Color(0xFF00FF55),
    );
    final picture = recorder.endRecording();
    final artwork = await picture.toImage(120, 120);
    final encoded = await artwork.toByteData(format: ui.ImageByteFormat.png);
    artwork.dispose();
    picture.dispose();

    final pixels = await NowPlayingArtworkMesh.extractPixels(
      encoded!.buffer.asUint8List(
        encoded.offsetInBytes,
        encoded.lengthInBytes,
      ),
      seed: 0,
    );

    expect(pixels, isNotNull);
    final output = pixels!;
    var red = 0;
    var green = 0;
    var blue = 0;
    for (var offset = 0; offset < output.length; offset += 4) {
      red += output[offset];
      green += output[offset + 1];
      blue += output[offset + 2];
    }
    expect(red, greaterThan(green));
    expect(red, greaterThan(blue));
  });

  test('prepares a small softened mesh texture from album artwork', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 120, 120),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset.zero,
          ui.Offset(120, 120),
          [ui.Color(0xFF1648D8), ui.Color(0xFFE34A38)],
        ),
    );
    final picture = recorder.endRecording();
    final artwork = await picture.toImage(120, 120);
    final encoded = await artwork.toByteData(format: ui.ImageByteFormat.png);
    artwork.dispose();
    picture.dispose();

    expect(encoded, isNotNull);
    final pixels = await NowPlayingArtworkMesh.extractPixels(
      encoded!.buffer.asUint8List(
        encoded.offsetInBytes,
        encoded.lengthInBytes,
      ),
      seed: 0,
    );

    expect(pixels, isNotNull);
    // Every output row must contain sampled artwork colour. A regression in
    // source-to-grid scaling previously populated only 7 of the 32 rows,
    // leaving the lower texture black even after blur.
    final rowBrightness = List<double>.generate(
      NowPlayingArtworkMesh.textureSize,
      (row) {
        var total = 0;
        for (var x = 0; x < NowPlayingArtworkMesh.textureSize; x++) {
          final offset = (row * NowPlayingArtworkMesh.textureSize + x) * 4;
          total += pixels![offset] + pixels[offset + 1] + pixels[offset + 2];
        }
        return total / (NowPlayingArtworkMesh.textureSize * 3);
      },
    );
    // The source gradient averages below 120 per channel; require every
    // row to retain real artwork colour rather than an all-black row.
    expect(rowBrightness.reduce((a, b) => a < b ? a : b), greaterThan(100));

    final middleRow = NowPlayingArtworkMesh.textureSize ~/ 2;
    final leftOffset = (middleRow * NowPlayingArtworkMesh.textureSize + 2) * 4;
    final rightOffset =
        (middleRow * NowPlayingArtworkMesh.textureSize +
            NowPlayingArtworkMesh.textureSize - 3) *
        4;
    final spatialColorDistance = List<int>.generate(3, (channel) {
      return (pixels![leftOffset + channel] -
              pixels[rightOffset + channel])
          .abs();
    }).reduce((a, b) => a + b);
    expect(spatialColorDistance, greaterThan(40));
    expect(
      pixels,
      hasLength(
        NowPlayingArtworkMesh.textureSize *
            NowPlayingArtworkMesh.textureSize *
            4,
      ),
    );

    final mesh = await NowPlayingArtworkMesh.decode(pixels!);
    expect(mesh.width, NowPlayingArtworkMesh.textureSize);
    expect(mesh.height, NowPlayingArtworkMesh.textureSize);
    mesh.dispose();
  });
}
