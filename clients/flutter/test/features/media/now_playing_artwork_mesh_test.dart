import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/now_playing_artwork_mesh.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
      seed: 17,
    );

    expect(pixels, isNotNull);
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
