import 'package:flutter/material.dart';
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

  testWidgets('Speed Dial sheet renders a three-column track grid', (tester) async {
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
