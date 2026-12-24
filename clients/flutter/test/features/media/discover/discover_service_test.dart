import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocketlink_client/core/settings/app_settings.dart';
import 'package:pocketlink_client/core/network/server_api_models.dart';
import 'package:pocketlink_client/features/media/discover/discover_models.dart';
import 'package:pocketlink_client/features/media/discover/discover_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('pocketlink/saf');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  test('resolve forwards quality, resolver profile, and region to Android', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    await AppSettings.instance.setDiscoverPlaybackOptions(
      audioQuality: 'data_saver',
      resolverProfile: 'player_api_first',
      region: 'JP',
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'discoverResolve');
      expect(call.arguments, {
        'videoId': 'abcdefghijk',
        'quality': 'data_saver',
        'resolverProfile': 'player_api_first',
        'region': 'JP',
      });
      return {
        'url': 'https://r1.googlevideo.com/videoplayback',
        'mimeType': 'audio/webm',
        'userAgent': 'test-agent',
        'bitrateBps': 96000,
        'resolver': 'ANDROID_VR',
        'codec': 'opus',
        'quality': 'data_saver',
        'qualityFallbackReason': '',
        'audioOnly': true,
      };
    });

    final stream = await DiscoverService().resolve(
      const DiscoverTrack(videoId: 'abcdefghijk', title: 'Track', artist: 'Artist'),
    );

    expect(stream.resolver, 'ANDROID_VR');
    expect(stream.codec, 'opus');
    expect(stream.bitrateBps, 96000);
    expect(stream.audioOnly, isTrue);
    messenger.setMockMethodCallHandler(channel, null);
  });


  test('parses dynamic Moods and Moments sections and category endpoints', () {
    final section = DiscoverMoodSection.fromJson({
      'title': 'Moods & moments',
      'items': [
        {
          'title': 'Chill',
          'browseId': 'FEmusic_mood_chill',
          'params': 'browse-params',
          'stripeColor': 4281545523,
        },
      ],
    });

    expect(section.title, 'Moods & moments');
    expect(section.items.single.title, 'Chill');
    expect(section.items.single.browseId, 'FEmusic_mood_chill');
    expect(section.items.single.params, 'browse-params');
    expect(section.items.single.stripeColor, 4281545523);
  });

  test('browseMood forwards both browseId and params to Android bridge', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'discoverMoodBrowse');
      expect(call.arguments, {
        'browseId': 'FEmusic_moods_and_genres_category',
        'params': 'category-params',
        'limit': 30,
        'region': AppSettings.instance.discoverRegion,
      });
      return [
        {
          'videoId': 'abcdefghijk',
          'title': 'Focus track',
          'artist': 'Test artist',
        },
      ];
    });

    final tracks = await DiscoverService().browseMood(
      const DiscoverMood(
        title: 'Focus',
        browseId: 'FEmusic_moods_and_genres_category',
        params: 'category-params',
      ),
    );

    expect(tracks, hasLength(1));
    expect(tracks.single.title, 'Focus track');
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('continuation shelf merge appends new tracks without repeating IDs', () {
    const existing = [
      DiscoverHomeShelf(
        title: 'Trending',
        tracks: [
          DiscoverTrack(videoId: 'abcdefghijk', title: 'First', artist: 'Artist'),
        ],
      ),
    ];
    const incoming = [
      DiscoverHomeShelf(
        title: 'Trending',
        tracks: [
          DiscoverTrack(videoId: 'abcdefghijk', title: 'Duplicate', artist: 'Artist'),
          DiscoverTrack(videoId: 'lmnopqrstuv', title: 'Second', artist: 'Artist'),
        ],
      ),
      DiscoverHomeShelf(
        title: 'New shelf',
        tracks: [
          DiscoverTrack(videoId: 'lmnopqrstuv', title: 'Duplicate again', artist: 'Artist'),
          DiscoverTrack(videoId: 'zyxwvutsrqp', title: 'Third', artist: 'Artist'),
        ],
      ),
    ];

    final merged = mergeDiscoverHomeShelves(existing, incoming);

    expect(merged, hasLength(2));
    expect(merged.first.title, 'Trending');
    expect(merged.first.tracks.map((track) => track.videoId),
        ['abcdefghijk', 'lmnopqrstuv']);
    expect(merged.last.tracks.map((track) => track.videoId), ['zyxwvutsrqp']);
  });

  test('homeFeed parses live YouTube Music shelves and continuation', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    await AppSettings.instance.setDiscoverPlaybackOptions(region: 'IN');
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'discoverHomeFeed');
      expect(call.arguments, {'limit': 30, 'region': 'IN'});
      return {
        'shelves': [
          {
            'title': 'Trending now',
            'tracks': [
              {
                'videoId': 'abcdefghijk',
                'title': 'Fresh track',
                'artist': 'Fresh artist',
              },
            ],
            'items': [
              {
                'type': 'track',
                'id': 'abcdefghijk',
                'videoId': 'abcdefghijk',
                'title': 'Fresh track',
                'subtitle': 'Fresh artist',
              },
              {
                'type': 'playlist',
                'id': 'VLPL1234567890',
                'title': 'Sunday songs',
                'subtitle': 'Community playlist',
                'browseId': 'VLPL1234567890',
                'thumbnailUrl': 'https://example.com/playlist.jpg',
              },
            ],
          },
        ],
        'continuation': 'next-page-token',
      };
    });

    final feed = await DiscoverService().homeFeed();

    expect(feed.shelves, hasLength(1));
    expect(feed.shelves.single.title, 'Trending now');
    expect(feed.shelves.single.tracks.single.videoId, 'abcdefghijk');
    expect(feed.shelves.single.items, hasLength(2));
    expect(feed.shelves.single.items.last.type, DiscoverHomeItemType.playlist);
    expect(feed.shelves.single.items.last.browseId, 'VLPL1234567890');
    expect(feed.continuation, 'next-page-token');
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('retains collection-only shelves without inventing tracks', () {
    final feed = DiscoverHomeFeed.fromJson({
      'shelves': [
        {
          'title': 'From the community',
          'items': [
            {
              'type': 'playlist',
              'id': 'VLPL1234567890',
              'title': 'Sunday songs',
              'browseId': 'VLPL1234567890',
            },
          ],
        },
      ],
    });

    expect(feed.shelves, hasLength(1));
    expect(feed.shelves.single.tracks, isEmpty);
    expect(feed.shelves.single.items.single.type, DiscoverHomeItemType.playlist);
  });

  test('merges collection cards across Home continuation pages', () {
    const current = [
      DiscoverHomeShelf(title: 'From the community', tracks: [], items: [
        DiscoverHomeItem(
          type: DiscoverHomeItemType.playlist,
          id: 'VLPL1234567890',
          title: 'Sunday songs',
          browseId: 'VLPL1234567890',
        ),
      ]),
    ];
    const incoming = [
      DiscoverHomeShelf(title: 'From the community', tracks: [], items: [
        DiscoverHomeItem(
          type: DiscoverHomeItemType.playlist,
          id: 'VLPL1234567890',
          title: 'Duplicate',
          browseId: 'VLPL1234567890',
        ),
        DiscoverHomeItem(
          type: DiscoverHomeItemType.playlist,
          id: 'VLPL0987654321',
          title: 'Favourite',
          browseId: 'VLPL0987654321',
        ),
      ]),
    ];

    final merged = mergeDiscoverHomeShelves(current, incoming);

    expect(merged, hasLength(1));
    expect(merged.single.items.map((item) => item.id),
        ['VLPL1234567890', 'VLPL0987654321']);
  });
  test('moreHome forwards the continuation token and region', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'discoverHomeMore');
      expect(call.arguments, {
        'continuation': 'next-page-token',
        'limit': 30,
        'region': AppSettings.instance.discoverRegion,
      });
      return {
        'shelves': [
          {
            'title': 'More tracks',
            'tracks': [
              {
                'videoId': 'lmnopqrstuv',
                'title': 'Another track',
                'artist': 'Another artist',
              },
            ],
          },
        ],
        'continuation': '',
      };
    });

    final feed = await DiscoverService().moreHome('next-page-token');

    expect(feed.shelves.single.tracks.single.videoId, 'lmnopqrstuv');
    expect(feed.continuation, isEmpty);
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('DiscoverService.parseLrc', () {
    test('parses fractional timestamps and sorts lines', () {
      final lines = DiscoverService.parseLrc('[00:12.34]Second\n[00:02.1]First');
      expect(lines.map((line) => line.text).toList(), ['First', 'Second']);
      expect(lines.first.timeMs, 2100);
      expect(lines.last.timeMs, 12340);
    });

    test('expands multiple timestamps on one line', () {
      final lines = DiscoverService.parseLrc('[00:01.00][00:02.00]Repeat');
      expect(lines.map((line) => line.timeMs).toList(), [1000, 2000]);
    });
  });

  group('DiscoverService radio batch filtering', () {
    test('removes duplicate IDs and repeated title/artist recordings', () {
      const existing = [
        DiscoverTrack(videoId: 'existing12345', title: 'Dreams', artist: 'Fleetwood Mac'),
      ];
      const candidates = [
        DiscoverTrack(videoId: 'existing12345', title: 'Different title', artist: 'Other'),
        DiscoverTrack(videoId: 'newtrack1234', title: '  DREAMS  ', artist: 'Fleetwood Mac'),
        DiscoverTrack(videoId: 'freshtrack123', title: 'Go Your Own Way', artist: 'Fleetwood Mac'),
      ];

      final result = DiscoverService.filterRadioBatch(
        candidates,
        existing: existing,
      );

      expect(result.map((track) => track.videoId), ['freshtrack123']);
    });

    test('deduplicates packaging variants using recording identity', () {
      const existing = [
        DiscoverTrack(
          videoId: 'existingdreams',
          title: 'Dreams (Official Audio)',
          artist: 'Fleetwood Mac',
          durationText: '04:17',
        ),
      ];
      const candidates = [
        DiscoverTrack(
          videoId: 'newdreamsaudio',
          title: 'Dreams',
          artist: 'Fleetwood Mac',
          durationText: '04:18',
        ),
        DiscoverTrack(
          videoId: 'newdreamslive',
          title: 'Dreams (Live)',
          artist: 'Fleetwood Mac',
          durationText: '04:17',
        ),
      ];

      final result = DiscoverService.filterRadioBatch(
        candidates,
        existing: existing,
      );

      expect(result.map((track) => track.videoId), ['newdreamslive']);
    });

    test('limits artist repetition and tracks from the seed artist', () {
      const candidates = [
        DiscoverTrack(videoId: 'seedartist001', title: 'Seed 1', artist: 'Seed Artist'),
        DiscoverTrack(videoId: 'seedartist002', title: 'Seed 2', artist: 'Seed Artist'),
        DiscoverTrack(videoId: 'seedartist003', title: 'Seed 3', artist: 'Seed Artist'),
        DiscoverTrack(videoId: 'seedartist004', title: 'Seed 4', artist: 'Seed Artist'),
        DiscoverTrack(videoId: 'seedartist005', title: 'Seed 5', artist: 'Seed Artist'),
        DiscoverTrack(videoId: 'otherartist001', title: 'Other 1', artist: 'Other Artist'),
        DiscoverTrack(videoId: 'otherartist002', title: 'Other 2', artist: 'Other Artist'),
        DiscoverTrack(videoId: 'otherartist003', title: 'Other 3', artist: 'Other Artist'),
      ];

      final result = DiscoverService.filterRadioBatch(
        candidates,
        existing: const [],
        seedArtist: 'Seed Artist',
      );

      expect(result.where((track) => track.artist == 'Seed Artist'), hasLength(4));
      expect(result.where((track) => track.artist == 'Other Artist'), hasLength(2));
      expect(result.map((track) => track.videoId), [
        'seedartist001',
        'seedartist002',
        'seedartist003',
        'seedartist004',
        'otherartist001',
        'otherartist002',
      ]);
    });

    test('respects the requested batch size', () {
      final candidates = List.generate(
        8,
        (index) => DiscoverTrack(
          videoId: 'trackid$index',
          title: 'Track $index',
          artist: 'Artist $index',
        ),
      );

      final result = DiscoverService.filterRadioBatch(
        candidates,
        existing: const [],
        limit: 3,
      );

      expect(result, hasLength(3));
    });
  });

  group('DiscoverService progressive queue ordering', () {
    test('resolves immediate neighbours before remaining tracks', () {
      expect(
        DiscoverService.progressiveQueueOrder(6, 3),
        [2, 4, 1, 0, 5],
      );
    });

    test('handles first and last selected tracks', () {
      expect(DiscoverService.progressiveQueueOrder(4, 0), [1, 2, 3]);
      expect(DiscoverService.progressiveQueueOrder(4, 3), [2, 1, 0]);
    });

    test('rejects invalid queue positions', () {
      expect(DiscoverService.progressiveQueueOrder(0, 0), isEmpty);
      expect(DiscoverService.progressiveQueueOrder(3, -1), isEmpty);
      expect(DiscoverService.progressiveQueueOrder(3, 3), isEmpty);
    });
  });

  group('DiscoverService lossless matching', () {
    test('estimates Host-file average bitrate from indexed size and duration', () {
      final file = IndexedFile(
        volume: 'internal',
        path: 'Music/Dreams.flac',
        name: 'Dreams.flac',
        type: 'file',
        size: 12000000,
        modified: '',
        mime: 'audio/flac',
        durationMs: 257000,
      );
      expect(DiscoverService.estimateServerBitrateBps(file, ''), 373541);
    });

    test('higher bitrate wins before codec preference', () {
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 800000,
        providerCodec: 'opus',
        providerBitrateBps: 256000,
      ), isTrue);
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 256000,
        providerCodec: 'opus',
        providerBitrateBps: 320000,
      ), isFalse);
    });

    test('compares bitrate when both sources are lossless', () {
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 900000,
        providerCodec: 'flac',
        providerBitrateBps: 800000,
      ), isTrue);
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 700000,
        providerCodec: 'alac',
        providerBitrateBps: 800000,
      ), isFalse);
    });

    test('uses codec only for ties and avoids assuming Host connectivity is better', () {
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 0,
        providerCodec: 'opus',
        providerBitrateBps: 0,
      ), isTrue);
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 256000,
        providerCodec: 'flac',
        providerBitrateBps: 256000,
      ), isFalse);
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 256000,
        providerCodec: 'unknown/container',
        providerBitrateBps: 256000,
      ), isFalse);
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 0,
        providerCodec: '',
        providerBitrateBps: 0,
      ), isFalse);
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.flac',
        serverBitrateBps: 0,
        providerCodec: 'flac',
        providerBitrateBps: 800000,
      ), isFalse);
    });

    test('does not rank an ordinary lossy file as a lossless server source', () {
      expect(DiscoverService.preferServerLossless(
        serverFileName: 'Dreams.mp3',
        serverBitrateBps: 320000,
        providerCodec: 'opus',
        providerBitrateBps: 128000,
      ), isFalse);
    });

    final track = DiscoverTrack(
      videoId: 'abc12345678',
      title: 'Dreams',
      artist: 'Fleetwood Mac',
    );

    test('prefers an exact lossless filename in the artist folder', () {
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/Fleetwood Mac/Dreams.flac',
          name: 'Dreams.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
        ),
        IndexedFile(
          volume: 'internal',
          path: 'Music/Fleetwood Mac/Dreams.mp3',
          name: 'Dreams.mp3',
          type: 'file',
          size: 3000000,
          modified: '',
          mime: 'audio/mpeg',
          category: 'music',
        ),
      ];
      final match = DiscoverService.findServerLosslessMatch(track, files);
      expect(match?.name, 'Dreams.flac');
    });

    test('finds artist from an ancestor when the immediate folder is an album', () {
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/Fleetwood Mac/Rumours/Dreams.flac',
          name: 'Dreams.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
        ),
      ];
      expect(DiscoverService.findServerLosslessMatch(track, files)?.path,
          'Music/Fleetwood Mac/Rumours/Dreams.flac');
    });

    test('matches artist-title filenames outside an artist folder', () {
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/Fleetwood Mac - Dreams.flac',
          name: 'Fleetwood Mac - Dreams.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
        ),
      ];
      expect(DiscoverService.findServerLosslessMatch(track, files)?.name,
          'Fleetwood Mac - Dreams.flac');
    });

    test('matches Unicode regional-language titles without ASCII loss', () {
      final regionalTrack = DiscoverTrack(
        videoId: 'regional12345',
        title: 'പവിഴമഴ',
        artist: 'KS Harisankar',
      );
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/KS Harisankar/പവിഴമഴ.flac',
          name: 'പവിഴമഴ.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
        ),
      ];
      expect(
        DiscoverService.findServerLosslessMatch(regionalTrack, files)?.name,
        'പവിഴമഴ.flac',
      );
    });

    test('allows an exact title without artist credit when duration confirms it', () {
      final noArtist = DiscoverTrack(
        videoId: 'noartist12345',
        title: 'Dreams',
        artist: '',
        durationText: '04:17',
      );
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/Dreams.flac',
          name: 'Dreams.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
          durationMs: 257000,
        ),
      ];
      expect(DiscoverService.findServerLosslessMatch(noArtist, files)?.name,
          'Dreams.flac');
    });

    test('keeps version markers in filenames when artist metadata is missing', () {
      final noArtist = DiscoverTrack(
        videoId: 'noartistlive123',
        title: 'Dreams',
        artist: '',
        durationText: '04:17',
      );
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/Dreams - Live.flac',
          name: 'Dreams - Live.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
          durationMs: 257000,
        ),
      ];
      expect(DiscoverService.findServerLosslessMatch(noArtist, files), isNull);
    });

    test('does not substitute a different recording with a different title', () {
      final files = [
        IndexedFile(
          volume: 'internal',
          path: 'Music/Fleetwood Mac/Go Your Own Way.flac',
          name: 'Go Your Own Way.flac',
          type: 'file',
          size: 12000000,
          modified: '',
          mime: 'audio/flac',
          category: 'music',
        ),
      ];
      expect(DiscoverService.findServerLosslessMatch(track, files), isNull);
    });
  });
}
