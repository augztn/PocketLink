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
}
