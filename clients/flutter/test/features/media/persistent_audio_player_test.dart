import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/discover_retry_guard.dart';
import 'package:pocketlink_client/features/media/persistent_audio_player.dart';

void main() {
  test('Discover retry User-Agent is safe for mpv HTTP headers', () {
    expect(
      sanitizeDiscoverUserAgent('Mozilla/5.0 (Android)\\r\\nInjected: yes,extra'),
      'Mozilla/5.0 (Android) Injected: yes extra',
    );
    expect(
      sanitizeDiscoverUserAgent('\\r\\n,'),
      startsWith('Mozilla/5.0 (Linux; Android'),
    );
  });

  test('Discover retry guard rejects a newer track selection', () {
    const guard = DiscoverRetryGuard(
      queueSession: 4,
      queueIndex: 1,
      playbackTransition: 2,
      trackId: 'discover:track-a',
      selectionGeneration: 7,
    );

    expect(guard.matches(
      queueSession: 4,
      queueIndex: 1,
      playbackTransition: 2,
      trackId: 'discover:track-a',
      selectionGeneration: 7,
    ), isTrue);
    expect(guard.matches(
      queueSession: 5,
      queueIndex: 1,
      playbackTransition: 2,
      trackId: 'discover:track-a',
      selectionGeneration: 7,
    ), isFalse);
    expect(guard.matches(
      queueSession: 4,
      queueIndex: 2,
      playbackTransition: 2,
      trackId: 'discover:track-a',
      selectionGeneration: 7,
    ), isFalse);
    expect(guard.matches(
      queueSession: 4,
      queueIndex: 1,
      playbackTransition: 3,
      trackId: 'discover:track-a',
      selectionGeneration: 7,
    ), isFalse);
    expect(guard.matches(
      queueSession: 4,
      queueIndex: 1,
      playbackTransition: 2,
      trackId: 'discover:track-b',
      selectionGeneration: 7,
    ), isFalse);
    expect(guard.matches(
      queueSession: 4,
      queueIndex: 1,
      playbackTransition: 2,
      trackId: 'discover:track-a',
      selectionGeneration: 8,
    ), isFalse);
  });

  test('provisional Discover tracks retain their source before stream resolution', () {
    const item = MediaQueueItem(
      title: 'Discover track',
      path: 'abcdefghijk',
      lyricsVideoId: 'abcdefghijk',
      isDiscover: true,
    );

    expect(item.sourceLabel, 'Discover');
    expect(item.stableTrackId, 'discover:abcdefghijk');
    expect(
      item.mergeMetadata(const MediaQueueItem(
        title: 'Discover track',
        path: 'abcdefghijk',
        streamUrl: 'https://example.invalid/audio',
      )).sourceLabel,
      'Discover',
    );
  });

  test('local and PocketLink file sources remain distinct from Discover', () {
    const local = MediaQueueItem(
      title: 'Local track',
      path: '/storage/music/local.flac',
      localPath: '/storage/music/local.flac',
    );
    const server = MediaQueueItem(
      title: 'Server track',
      path: 'Music/server.flac',
    );

    expect(local.sourceLabel, 'Local');
    expect(server.sourceLabel, 'PocketLink');
  });
}
