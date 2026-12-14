import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/media/music_track_tile.dart';

void main() {
  testWidgets('track actions open the selected item in Now Playing', (tester) async {
    var opened = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MusicTrackTile(
            title: 'Test track',
            artist: 'Test artist',
            artwork: const SizedBox(width: 40, height: 40),
            duration: const Text('3:22'),
            playing: false,
            selected: false,
            favorite: false,
            selectionMode: false,
            onTap: () {},
            onLongPress: () {},
            onPlayNext: () async {},
            onOpenNowPlaying: () async { opened = true; },
            onQueue: () async {},
            onDownload: () async {},
            onToggleFavorite: () async {},
            onDelete: () async {},
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Track actions'));
    await tester.pumpAndSettle();
    expect(find.text('Open in Now Playing'), findsOneWidget);

    await tester.tap(find.text('Open in Now Playing'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
  });
}
