import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/core/widgets/liquid_glass_pill.dart';
import 'package:pocketlink_client/features/media/global_mini_player_bar.dart';
import 'package:pocketlink_client/features/media/persistent_audio_player.dart';

void main() {
  const surfaceKey = ValueKey('mini-player-surface');
  const item = MediaQueueItem(
    title: 'A long song title.mp3',
    path: '/music/song.mp3',
    artist: 'Anirudh Ravichander',
  );

  Future<void> pumpMiniPlayer(
    WidgetTester tester, {
    bool isPlaying = true,
    bool isLoading = false,
    bool canSkip = true,
    bool visible = true,
    double opacity = 1.0,
    bool surfaceEnabled = true,
    bool showArtwork = true,
    Key? artworkKey,
    Key? surfaceKey,
    VoidCallback? onOpen,
    VoidCallback? onDismiss,
    VoidCallback? onTogglePlayback,
    VoidCallback? onPrevious,
    VoidCallback? onNext,
    VoidCallback? onExpandDragStart,
    ValueChanged<double>? onExpandDragUpdate,
    ValueChanged<double>? onExpandDragEnd,
  }) {
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlobalMiniPlayerBar(
              item: item,
              visible: visible,
              opacity: opacity,
              surfaceIntensity: visible ? 1.0 : 0.0,
              surfaceKey: surfaceKey,
              surfaceEnabled: surfaceEnabled,
              showArtwork: showArtwork,
              artworkKey: artworkKey,
              reduceMotion: true,
              isPlaying: isPlaying,
              isLoading: isLoading,
              canSkipPrevious: canSkip,
              canSkipNext: canSkip,
              onOpen: onOpen ?? () {},
              onDismiss: onDismiss ?? () {},
              onTogglePlayback: onTogglePlayback ?? () {},
              onSkipPrevious: onPrevious ?? () {},
              onSkipNext: onNext ?? () {},
              onExpandDragStart: onExpandDragStart,
              onExpandDragUpdate: onExpandDragUpdate,
              onExpandDragEnd: onExpandDragEnd,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('shows track with the simplified two-control mini player', (tester) async {
    await pumpMiniPlayer(tester);

    expect(find.text('A long song title.mp3'), findsOneWidget);
    expect(find.text('Anirudh Ravichander'), findsOneWidget);
    expect(find.text('NOW PLAYING · SWIPE TO SKIP'), findsNothing);
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.byTooltip('Next track'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(ShaderMask), findsOneWidget);
    final glass = tester.widget<SmokedGlassSurface>(
      find.byType(SmokedGlassSurface),
    );
    expect(glass.radius, BorderRadius.circular(22));
    expect(glass.fillOpacity, 0.68);
  });

  testWidgets('shows loading only while a track selection is pending', (tester) async {
    await pumpMiniPlayer(tester, isLoading: true);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('morph controls render directly on the shared surface without a nested capsule or artwork gap', (tester) async {
    const artworkKey = ValueKey('mini-player-artwork');
    await pumpMiniPlayer(
      tester,
      surfaceEnabled: false,
      showArtwork: false,
      artworkKey: artworkKey,
    );

    final morphSurface = tester.widget<SmokedGlassSurface>(
      find.byType(SmokedGlassSurface),
    );
    expect(morphSurface.enabled, isFalse);
    expect(find.byKey(artworkKey), findsNothing);
    expect(find.text('A long song title.mp3'), findsOneWidget);
    expect(find.text('Anirudh Ravichander'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.byTooltip('Next track'), findsOneWidget);
  });

  testWidgets('transition opacity fades the real mini-player without removing controls', (tester) async {
    await pumpMiniPlayer(tester, opacity: 0.5);

    final opacityFinder = find.descendant(
      of: find.byType(GlobalMiniPlayerBar),
      matching: find.byType(Opacity),
    ).first;
    expect(tester.widget<Opacity>(opacityFinder).opacity, 0.5);
    expect(find.text('A long song title.mp3'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.byTooltip('Next track'), findsOneWidget);
  });

  testWidgets('transport controls invoke the matching callbacks', (tester) async {
    var previous = 0;
    var toggled = 0;
    var next = 0;
    await pumpMiniPlayer(
      tester,
      onPrevious: () => previous++,
      onTogglePlayback: () => toggled++,
      onNext: () => next++,
    );

    await tester.tap(find.byTooltip('Pause'));
    await tester.tap(find.byTooltip('Next track'));

    expect(previous, 0);
    expect(toggled, 1);
    expect(next, 1);
  });

  testWidgets('horizontal swipes skip tracks in the matching direction', (tester) async {
    var previous = 0;
    var next = 0;
    await pumpMiniPlayer(
      tester,
      surfaceKey: surfaceKey,
      onPrevious: () => previous++,
      onNext: () => next++,
    );

    await tester.fling(find.byKey(surfaceKey), const Offset(-120, 0), 1000);
    await tester.pump();
    await tester.fling(find.byKey(surfaceKey), const Offset(120, 0), 1000);
    await tester.pump();

    expect(next, 1);
    expect(previous, 1);
  });

  testWidgets('does not skip when the queue has only one track', (tester) async {
    var previous = 0;
    var next = 0;
    await pumpMiniPlayer(
      tester,
      canSkip: false,
      onPrevious: () => previous++,
      onNext: () => next++,
    );

    expect(find.byTooltip('Previous track'), findsNothing);
    expect(
      tester.widget<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == 'Next track',
        ),
      ).onPressed,
      isNull,
    );

    await tester.fling(
      find.byType(GlobalMiniPlayerBar),
      const Offset(-120, 0),
      1000,
    );
    await tester.pump();

    expect(previous, 0);
    expect(next, 0);
  });

  testWidgets('upward swipe on mini-player requests Now Playing expansion', (tester) async {
    final dragDeltas = <double>[];
    double? releaseVelocity;
    await pumpMiniPlayer(
      tester,
      surfaceKey: surfaceKey,
      onExpandDragUpdate: dragDeltas.add,
      onExpandDragEnd: (velocity) => releaseVelocity = velocity,
    );

    await tester.fling(
      find.byKey(surfaceKey),
      const Offset(0, -140),
      1000,
    );
    await tester.pump();

    expect(dragDeltas, isNotEmpty);
    expect(dragDeltas.any((delta) => delta < 0), isTrue);
    expect(dragDeltas.fold<double>(0, (total, delta) => total + delta),
        closeTo(-140, 1));
    expect(releaseVelocity, isNotNull);
    expect(releaseVelocity, lessThan(0));
  });

  testWidgets('upward swipe retains displacement after initial diagonal jitter',
      (tester) async {
    final dragDeltas = <double>[];
    double? releaseVelocity;
    await pumpMiniPlayer(
      tester,
      onExpandDragStart: () {},
      onExpandDragUpdate: dragDeltas.add,
      onExpandDragEnd: (velocity) => releaseVelocity = velocity,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlobalMiniPlayerBar)),
    );
    await gesture.moveBy(const Offset(7, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(-2, -30));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pump();

    expect(dragDeltas, isNotEmpty);
    expect(dragDeltas.every((delta) => delta <= 0), isTrue);
    expect(
      dragDeltas.fold<double>(0, (total, delta) => total + delta),
      closeTo(-60, 1),
    );
    // Pointer-tracked test moves can be reported with zero estimated
    // velocity by the test binding; displacement is the contract here.
    expect(releaseVelocity, isNotNull);
  });

  testWidgets('upward swipe is still observed when an ancestor wins the gesture arena',
      (tester) async {
    final dragDeltas = <double>[];
    var parentDragUpdates = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GestureDetector(
            onVerticalDragUpdate: (_) => parentDragUpdates++,
            child: Center(
              child: GlobalMiniPlayerBar(
                item: item,
                visible: true,
                reduceMotion: true,
                isPlaying: true,
                canSkipPrevious: true,
                canSkipNext: true,
                onOpen: () {},
                onDismiss: () {},
                onTogglePlayback: () {},
                onSkipPrevious: () {},
                onSkipNext: () {},
                onExpandDragStart: () {},
                onExpandDragUpdate: dragDeltas.add,
                onExpandDragEnd: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlobalMiniPlayerBar)),
    );
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -36));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pump();

    expect(parentDragUpdates, greaterThan(0));
    expect(dragDeltas, isNotEmpty);
    expect(
      dragDeltas.fold<double>(0, (total, delta) => total + delta),
      closeTo(-60, 1),
    );
  });

  testWidgets('hidden mini-player keeps its active drag recognizer hit-testable',
      (tester) async {
    final dragDeltas = <double>[];
    double? releaseVelocity;
    await pumpMiniPlayer(
      tester,
      visible: false,
      onExpandDragStart: () {},
      onExpandDragUpdate: dragDeltas.add,
      onExpandDragEnd: (velocity) => releaseVelocity = velocity,
    );

    await tester.fling(
      find.byType(GlobalMiniPlayerBar),
      const Offset(0, -140),
      1000,
    );
    await tester.pump();

    expect(dragDeltas, isNotEmpty);
    expect(dragDeltas.any((delta) => delta < 0), isTrue);
    expect(releaseVelocity, isNotNull);
    expect(releaseVelocity, lessThan(0));
  });

  testWidgets('hidden mini-player fades its glass shell but keeps drag hit testing',
      (tester) async {
    await pumpMiniPlayer(tester, visible: false);
    final opacityFinder = find.descendant(
      of: find.byType(GlobalMiniPlayerBar),
      matching: find.byType(Opacity),
    ).first;
    expect(tester.widget<Opacity>(opacityFinder).opacity, 0);
  });

  testWidgets('vertical drag start is reported before expansion begins', (tester) async {
    var started = 0;
    await pumpMiniPlayer(
      tester,
      onExpandDragStart: () => started++,
      onExpandDragUpdate: (_) {},
      onExpandDragEnd: (_) {},
    );

    await tester.fling(
      find.byType(GlobalMiniPlayerBar),
      const Offset(0, -100),
      700,
    );
    await tester.pump();

    expect(started, 1);
  });

  testWidgets('vertical drag cancellation settles the morph gesture', (tester) async {
    double? releaseVelocity;
    await pumpMiniPlayer(
      tester,
      onExpandDragUpdate: (_) {},
      onExpandDragEnd: (velocity) => releaseVelocity = velocity,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlobalMiniPlayerBar)),
    );
    await gesture.moveBy(const Offset(0, -48));
    await tester.pump();
    await gesture.cancel();
    await tester.pump();

    expect(releaseVelocity, 0);
  });

  testWidgets('playing mini-player can be dismissed without stopping playback', (tester) async {
    var dismissed = 0;
    await pumpMiniPlayer(
      tester,
      isPlaying: true,
      onDismiss: () => dismissed++,
    );

    await tester.fling(
      find.byType(GlobalMiniPlayerBar),
      const Offset(0, 100),
      1000,
    );
    await tester.pump();

    expect(dismissed, 1);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('short slow downward drag does not dismiss the mini-player', (tester) async {
    var dismissed = 0;
    await pumpMiniPlayer(tester, onDismiss: () => dismissed++);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlobalMiniPlayerBar)),
    );
    for (var index = 0; index < 3; index++) {
      await gesture.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await gesture.up();
    await tester.pump();

    expect(dismissed, 0);
  });

  testWidgets('slow downward drag past the distance threshold dismisses', (tester) async {
    var dismissed = 0;
    await pumpMiniPlayer(tester, onDismiss: () => dismissed++);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlobalMiniPlayerBar)),
    );
    for (var index = 0; index < 4; index++) {
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await gesture.up();
    await tester.pump();

    expect(dismissed, 1);
  });

  testWidgets('paused mini-player can be dismissed with a downward swipe only', (tester) async {
    var dismissed = 0;
    await pumpMiniPlayer(
      tester,
      isPlaying: false,
      onDismiss: () => dismissed++,
    );

    await tester.fling(
      find.byType(GlobalMiniPlayerBar),
      const Offset(0, 100),
      1000,
    );
    await tester.pump();

    expect(dismissed, 1);
    expect(find.text('PAUSED'), findsOneWidget);
  });

}
