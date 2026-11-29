import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/discover/discover_hero_widgets.dart';
import 'package:pocketlink_client/features/media/discover/discover_models.dart';

const _tracks = [
  DiscoverTrack(videoId: 'one', title: 'First track', artist: 'Artist A'),
  DiscoverTrack(videoId: 'two', title: 'Second track', artist: 'Artist B'),
  DiscoverTrack(videoId: 'three', title: 'Third track', artist: 'Artist C'),
];

void main() {
  testWidgets('Gacha roll disables repeat input and plays the landed track', (tester) async {
    DiscoverTrack? played;
    final rollingChanges = <bool>[];

    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        height: 430,
        child: DiscoverHeroGachaSlide(
          tracks: _tracks,
          onPlay: (track) async {
            played = track;
          },
          onRollingChanged: rollingChanges.add,
        ),
      ),
    ));

    expect(find.text('roll!!'), findsOneWidget);
    await tester.tap(find.text('roll!!'));
    await tester.pump();

    expect(find.text('rolling!!'), findsOneWidget);
    expect(find.text('roll!!'), findsNothing);
    expect(rollingChanges, [true]);

    await tester.pump(const Duration(milliseconds: 2300));
    await tester.pumpAndSettle();

    expect(played, isNotNull);
    expect(rollingChanges, [true, false]);
    expect(find.text('roll!!'), findsOneWidget);
  });

  testWidgets('transparent reel reveals the ambient gradient in wheel gaps', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RepaintBoundary(
        key: const ValueKey('gacha-reel-capture'),
        child: SizedBox(
          width: 400,
          height: 430,
          child: DiscoverHeroGachaSlide(
            tracks: _tracks,
            onPlay: (_) async {},
            onRollingChanged: (_) {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('gacha-reel-capture')),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(bytes, isNotNull);
    final rgba = bytes!;

    // The first cover is inset 8px inside its 240px wheel slot. This
    // point sits inside that gap, where the ambient gradient must show.
    final offset = (99 * image.width + 150) * 4;
    final red = rgba.getUint8(offset);
    final green = rgba.getUint8(offset + 1);
    final blue = rgba.getUint8(offset + 2);
    image.dispose();

    expect(red + green + blue, greaterThan(24));
  });

  testWidgets('Gacha hero uses the full-bleed Mochy-style layout', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        height: 430,
        child: DiscoverHeroGachaSlide(
          tracks: _tracks,
          onPlay: (_) async {},
          onRollingChanged: (_) {},
        ),
      ),
    ));

    expect(find.text('Gacha here!'), findsOneWidget);
    expect(find.text('Random plays'), findsOneWidget);

    final background = tester.widget<AnimatedContainer>(
      find.byKey(const ValueKey('discover-gacha-background')),
    );
    final gradient = (background.decoration! as BoxDecoration).gradient! as RadialGradient;
    expect(gradient.center, const Alignment(-.35, -.15));

    expect(
      tester.getSize(find.byKey(const ValueKey('discover-gacha-reel'))).width,
      closeTo(224, .01),
    );
    final reelSurface = tester.widget<Material>(
      find.byKey(const ValueKey('discover-gacha-reel-surface')),
    );
    expect(reelSurface.type, MaterialType.transparency);
    expect(reelSurface.color, Colors.transparent);
    expect(
      tester.getSize(find.byKey(const ValueKey('discover-gacha-bottom-scrim'))).height,
      150,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('discover-gacha-play-pointer'))),
      const Size(68, 68),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('discover-gacha-roll-pill'))).height,
      38,
    );
    final pillMaterial = tester.widget<Material>(
      find.descendant(
        of: find.byKey(const ValueKey('discover-gacha-roll-pill')),
        matching: find.byType(Material),
      ),
    );
    expect(pillMaterial.color, const Color(0xFFCFCFD4));
  });

  testWidgets('Speed Dial sheet renders a three-column track grid', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 650,
          child: Material(
            color: const Color(0xFF0E0E10),
            child: DiscoverSpeedDialSheet(
              tracks: List.generate(
                9,
                (index) => DiscoverTrack(
                  videoId: 'track-$index',
                  title: 'Track $index',
                  artist: 'Artist',
                ),
              ),
              onPlay: (_) async {},
              onRemove: (_) {},
            ),
          ),
        ),
      ),
    ));

    expect(find.text('Your Speed Dial'), findsOneWidget);
    expect(find.text('Random'), findsOneWidget);
    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('Track 0'), findsOneWidget);
    expect(find.text('Track 8'), findsOneWidget);
  });
}
