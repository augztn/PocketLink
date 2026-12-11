import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/discover/discover_hero_widgets.dart';
import 'package:pocketlink_client/features/media/discover/discover_models.dart';

void main() {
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
  testWidgets('editorial hero fills its card and exposes one primary action',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 390,
          child: DiscoverHeroEditorialSlide(
            track: const DiscoverTrack(
              videoId: 'local-track',
              title: 'A real track',
              artist: 'PocketLink Artist',
            ),
            label: 'MADE FOR YOU',
            title: 'A real track',
            ctaLabel: 'Play',
            onTap: () => taps++,
          ),
        ),
      ),
    ));

    final hero = find.byType(DiscoverHeroEditorialSlide);
    expect(hero, findsOneWidget);
    expect(tester.getSize(hero), const Size(360, 390));
    expect(find.text('MADE FOR YOU'), findsOneWidget);
    expect(find.text('A real track'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    await tester.tap(find.text('Play'));
    expect(taps, 1);
  });

}
