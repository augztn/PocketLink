import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/now_playing_artwork_palette.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fallback palette is deterministic for a track', () {
    final first = NowPlayingArtworkPalette.fallback(
      title: 'Track',
      folderName: 'Album',
      path: 'Music/Album/Track.flac',
    );
    final second = NowPlayingArtworkPalette.fallback(
      title: 'Track',
      folderName: 'Album',
      path: 'Music/Album/Track.flac',
    );
    final other = NowPlayingArtworkPalette.fallback(
      title: 'Different track',
      folderName: 'Album',
      path: 'Music/Album/Other.flac',
    );

    expect(first, hasLength(3));
    expect(second, first);
    expect(other, isNot(first));
  });

  test('uncached transition keeps outgoing artwork palette', () {
    const outgoing = <Color>[
      Color(0xFF8A2635),
      Color(0xFFB56B42),
      Color(0xFF28151A),
    ];
    const incoming = <Color>[
      Color(0xFF2D8A68),
      Color(0xFF75B99A),
      Color(0xFF10291F),
    ];

    expect(
      NowPlayingArtworkPalette.forTransition(current: outgoing),
      outgoing,
    );
    expect(
      NowPlayingArtworkPalette.forTransition(
        current: outgoing,
        cached: incoming,
      ),
      incoming,
    );
  });

  test('morph and settled player use the same ambient palette transform', () {
    const palette = <Color>[
      Color(0xFFB58B5A),
      Color(0xFF80654A),
      Color(0xFF3F3832),
    ];
    expect(
      NowPlayingArtworkPalette.ambientColors(palette),
      <Color>[
        palette[0],
        Color.lerp(palette[0], palette[1], 0.46)!,
        palette[1],
        palette[2],
      ],
    );
  });

  test('extracts a three-color palette from artwork', () async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 48, 48),
      Paint()..color = const Color(0xFFFF0000),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(48, 48);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();

    final palette = await NowPlayingArtworkPalette.extract(
      data!.buffer.asUint8List(),
    );

    expect(palette, hasLength(3));
    expect(palette!.first, const Color(0xFFFF0000));
  });

  test('dominant artwork colour wins over a small saturated accent', () async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 48, 48),
      Paint()..color = const Color(0xFF8A2635),
    );
    // This vivid green patch is intentionally much smaller than the cover.
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 8, 8),
      Paint()..color = const Color(0xFF00FF55),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(48, 48);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();

    final palette = await NowPlayingArtworkPalette.extract(
      data!.buffer.asUint8List(),
    );

    expect(palette, hasLength(3));
    expect(palette!.first.red, greaterThan(palette.first.green));
    expect(palette.first.red, greaterThan(palette.first.blue));
  });

  test('genuinely green-dominant artwork retains a green palette', () async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 48, 48),
      Paint()..color = const Color(0xFF168A55),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(48, 48);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();

    final palette = await NowPlayingArtworkPalette.extract(
      data!.buffer.asUint8List(),
    );

    expect(palette, hasLength(3));
    expect(palette!.first.green, greaterThan(palette.first.red));
    expect(palette.first.green, greaterThan(palette.first.blue));
  });

  test('invalid artwork returns no palette', () async {
    expect(
      await NowPlayingArtworkPalette.extract(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
  });
}
