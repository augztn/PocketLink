import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/media/music_track_tile.dart';

void main() {
  testWidgets('track actions expose Open in Now Playing without removing queue actions', (tester) async {
    var openedNowPlaying = 0;
    var queued = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MusicTrackTile(
            title: 'Test track',
            artist: 'Test artist',
            artwork: const SizedBox(width: 44, height: 44),
            duration: const Text('3:20'),
            playing: false,
            selected: false,
            favorite: false,
            selectionMode: false,
            onTap: () {},
            onLongPress: () {},
            onOpenNowPlaying: () => openedNowPlaying++,
            onPlayNext: () async {},
            onQueue: () async { queued++; },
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
    expect(find.text('Play next'), findsOneWidget);
    expect(find.text('Add to queue'), findsOneWidget);

    await tester.tap(find.text('Open in Now Playing'));
    await tester.pumpAndSettle();

    expect(openedNowPlaying, 1);
    expect(queued, 0);
  });
}
