import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../../../core/logging/app_logger.dart';
import '../../../core/network/server_api_models.dart';
import '../../../core/settings/app_settings.dart';

import 'discover_models.dart';
import 'track_matcher.dart';

/// YouTube music discovery and LRCLIB lyrics access.
///
/// Search and stream extraction run in the Android plugin so YouTube's
/// signature/n-parameter handling never runs on the Flutter UI isolate.
class DiscoverService {
  DiscoverService({Dio? httpClient})
      : _http = httpClient ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              sendTimeout: const Duration(seconds: 8),
              headers: const {'User-Agent': 'PocketLink/1.0'},
            ));

  static const MethodChannel _channel = MethodChannel('pocketlink/saf');
  final Dio _http;


  Future<List<DiscoverMoodSection>> moodsAndGenres({String? region}) async {
    final raw = await _channel.invokeListMethod<Object?>(
      'discoverMoods',
      {'region': region ?? AppSettings.instance.discoverRegion},
    );
    return (raw ?? const [])
        .whereType<Map<Object?, Object?>>()
        .map((item) => DiscoverMoodSection.fromJson(
          item.map((key, value) => MapEntry(key.toString(), value)),
        ))
        .where((section) => section.title.isNotEmpty && section.items.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<DiscoverTrack>> browseMood(
    DiscoverMood mood, {int limit = 30}
  ) async {
    final raw = await _channel.invokeListMethod<Object?>(
      'discoverMoodBrowse',
      {
        'browseId': mood.browseId,
        if (mood.params != null) 'params': mood.params,
        'limit': limit.clamp(1, 50),
        'region': AppSettings.instance.discoverRegion,
      },
    );
    return _parseTracks(raw);
  }

  Future<List<DiscoverTrack>> search(String query, {int limit = 30}) async {
    final clean = query.trim();
    if (clean.length < 2) return const [];
    final raw = await _channel.invokeListMethod<Object?>(
      'discoverSearch',
      {
        'query': clean,
        'limit': limit.clamp(1, 50),
        'region': AppSettings.instance.discoverRegion,
      },
    );
    return _parseTracks(raw);
  }

  Future<DiscoverHomeFeed> homeFeed({int limit = 30, String? region}) async {
    final selectedRegion = region ?? AppSettings.instance.discoverRegion;
    final stopwatch = Stopwatch()..start();
    AppLogger.event(
      'discover.home_feed_request_started',
      category: 'discover',
      component: 'discover_service',
      fields: {'limit': limit.clamp(1, 50), 'region': selectedRegion},
    );
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'discoverHomeFeed',
        {
          'limit': limit.clamp(1, 50),
          'region': selectedRegion,
        },
      );
      final feed = DiscoverHomeFeed.fromJson(raw ?? const {});
      final playableVideoIds = <String>{};
      for (final shelf in feed.shelves) {
        playableVideoIds.addAll(
          shelf.tracks
              .map((track) => track.videoId)
              .where((id) => id.isNotEmpty),
        );
        playableVideoIds.addAll(
          shelf.items
              .where((item) => item.isPlayableTrack)
              .map((item) => item.videoId),
        );
      }
      final playableItemCount = feed.shelves.fold<int>(
        0,
        (sum, shelf) =>
            sum + shelf.items.where((item) => item.isPlayableTrack).length,
      );
      stopwatch.stop();
      AppLogger.event(
        'discover.home_feed_request_completed',
        category: 'discover',
        component: 'discover_service',
        fields: {
          'duration_ms': stopwatch.elapsedMilliseconds,
          'shelf_count': feed.shelves.length,
          'track_count': playableVideoIds.length,
          'playable_item_count': playableItemCount,
          'item_count': feed.shelves.fold<int>(
            0,
            (sum, shelf) => sum + shelf.items.length,
          ),
          'has_continuation': feed.continuation.isNotEmpty,
        },
      );
      return feed;
    } catch (error) {
      stopwatch.stop();
      AppLogger.warning(
        'Discover home feed request failed',
        category: 'discover',
        component: 'discover_service',
        fields: {
          'duration_ms': stopwatch.elapsedMilliseconds,
          'failure_type': error.runtimeType.toString(),
        },
      );
      rethrow;
    }
  }

  Future<DiscoverHomeFeed> moreHome(
    String continuation, {int limit = 30, String? region}
  ) async {
    if (continuation.isEmpty) return const DiscoverHomeFeed(shelves: []);
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'discoverHomeMore',
      {
        'continuation': continuation,
        'limit': limit.clamp(1, 50),
        'region': region ?? AppSettings.instance.discoverRegion,
      },
    );
    return DiscoverHomeFeed.fromJson(raw ?? const {});
  }

  Future<List<DiscoverTrack>> home({int limit = 30}) async {
    final raw = await _channel.invokeListMethod<Object?>(
      'discoverHome',
      {
        'limit': limit.clamp(1, 50),
        'region': AppSettings.instance.discoverRegion,
      },
    );
    return _parseTracks(raw);
  }

  Future<List<DiscoverTrack>> radio(DiscoverTrack track, {int limit = 25}) async {
    final raw = await _channel.invokeListMethod<Object?>(
      'discoverRadio',
      {
        'videoId': track.videoId,
        'limit': limit.clamp(1, 50),
        'region': AppSettings.instance.discoverRegion,
      },
    );
    return _parseTracks(raw);
  }

  /// Filters one provider radio batch against the active queue. This keeps
  /// repeated recordings out and limits artist dominance without imposing a
  /// fixed lifetime queue size.
  static List<DiscoverTrack> filterRadioBatch(
    List<DiscoverTrack> candidates, {
    required Iterable<DiscoverTrack> existing,
    String seedArtist = '',
    int limit = 30,
    int maxPerArtist = 2,
    int maxSeedArtist = 4,
  }) {
    final seenIds = <String>{};
    final seenRecordings = <TrackIdentity>[];
    for (final track in existing) {
      if (track.videoId.isNotEmpty) seenIds.add(track.videoId);
      seenRecordings.add(TrackMatcher.fromDiscoverTrack(track));
    }

    final normalizedSeedArtist = TrackMatcher.normalizedArtist(seedArtist);
    final artistCounts = <String, int>{};
    final result = <DiscoverTrack>[];
    for (final candidate in candidates) {
      if (result.length >= limit.clamp(0, 50)) break;
      if (candidate.videoId.isEmpty || candidate.title.trim().isEmpty) continue;
      if (seenIds.contains(candidate.videoId)) continue;

      final identity = TrackMatcher.fromDiscoverTrack(candidate);
      if (seenRecordings.any((seen) =>
          TrackMatcher.isSameRecording(identity, seen))) {
        continue;
      }

      final artist = TrackMatcher.normalizedArtist(candidate.artist);
      if (artist.isNotEmpty) {
        final count = artistCounts[artist] ?? 0;
        final isSeedArtist = normalizedSeedArtist.isNotEmpty &&
            artist == normalizedSeedArtist;
        if (count >= (isSeedArtist ? maxSeedArtist : maxPerArtist)) continue;
        artistCounts[artist] = count + 1;
      }
      seenIds.add(candidate.videoId);
      seenRecordings.add(identity);
      result.add(candidate);
    }
    return List.unmodifiable(result);
  }

  static List<int> progressiveQueueOrder(int trackCount, int selectedIndex) {
    if (trackCount <= 0 || selectedIndex < 0 || selectedIndex >= trackCount) {
      return const [];
    }
    return [
      if (selectedIndex > 0) selectedIndex - 1,
      if (selectedIndex + 1 < trackCount) selectedIndex + 1,
      for (var index = selectedIndex - 2; index >= 0; index--) index,
      for (var index = selectedIndex + 2; index < trackCount; index++) index,
    ];
  }

  List<DiscoverTrack> _parseTracks(List<Object?>? raw) => (raw ?? const [])
      .whereType<Map<Object?, Object?>>()
      .map((item) => DiscoverTrack.fromJson(
            item.map((key, value) => MapEntry(key.toString(), value)),
          ))
      .where((track) => track.videoId.isNotEmpty && track.title.isNotEmpty)
      .toList(growable: false);

  Future<DiscoverResolvedStream> resolve(DiscoverTrack track) async {
    final settings = AppSettings.instance;
    final resolveStopwatch = Stopwatch()..start();
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'discoverResolve',
      {
        'videoId': track.videoId,
        'quality': settings.discoverAudioQuality,
        'resolverProfile': settings.discoverResolverProfile,
        'region': settings.discoverRegion,
      },
    );
    if (raw == null || (raw['url']?.toString().isEmpty ?? true)) {
      throw StateError('No playable audio stream was returned.');
    }
    final stream = DiscoverResolvedStream.fromJson(raw);
    unawaited(AppLogger.info(
      'Discover stream resolved',
      category: 'media',
      component: 'discover_resolver',
      fields: {
        'resolver': stream.resolver,
        'codec': stream.codec,
        'bitrate_bps': stream.bitrateBps,
        'quality': stream.quality,
        'quality_fallback_reason': stream.qualityFallbackReason,
        'region': settings.discoverRegion,
        'audio_only': stream.audioOnly,
        'duration_ms': resolveStopwatch.elapsedMilliseconds,
        'native_timings_ms': (raw['timingsMs'] as Map?)?.map(
          (key, value) => MapEntry(key.toString(), value),
        ) ?? const <String, dynamic>{},
      },
    ));
    return stream;
  }

  Future<DiscoverLyrics?> lyrics(DiscoverTrack track) async {
    final title = _cleanTitle(track.title);
    final artist = _cleanArtist(track.artist);
    if (title.isEmpty) return null;

    final response = await _http.get<List<dynamic>>(
      'https://lrclib.net/api/search',
      queryParameters: {'track_name': title, if (artist.isNotEmpty) 'artist_name': artist},
      options: Options(responseType: ResponseType.json),
    );
    final candidates = response.data ?? const [];
    Map<String, dynamic>? best;
    var bestScore = 0.0;
    for (final value in candidates) {
      if (value is! Map) continue;
      final candidate = value.map((key, item) => MapEntry(key.toString(), item));
      final candidateTitle = _cleanTitle(candidate['trackName']?.toString() ?? '');
      final candidateArtist = _cleanArtist(candidate['artistName']?.toString() ?? '');
      final titleScore = _similarity(title, candidateTitle);
      final artistScore = artist.isEmpty ? 0.5 : _similarity(artist, candidateArtist);
      final duration = (candidate['duration'] as num?)?.toDouble() ?? 0;
      final targetDuration = _durationSeconds(track.durationText);
      final durationScore = targetDuration <= 0 || duration <= 0
          ? 0.0
          : (1 - ((duration - targetDuration).abs() / 30)).clamp(-1.0, 1.0).toDouble();
      final score = titleScore * 0.65 + artistScore * 0.25 + durationScore * 0.10;
      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    if (best == null || bestScore < 0.66) return null;

    final synced = best['syncedLyrics']?.toString();
    final plain = best['plainLyrics']?.toString();
    final sourceText = synced?.trim().isNotEmpty == true ? synced! : plain ?? '';
    if (sourceText.trim().isEmpty) return null;
    final isSynced = synced?.trim().isNotEmpty == true;
    final lines = isSynced ? parseLrc(sourceText) : sourceText
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .map((line) => DiscoverLyricsLine(timeMs: 0, text: line))
        .toList(growable: false);
    if (lines.isEmpty) return null;
    return DiscoverLyrics(
      lines: List.unmodifiable(lines),
      isSynced: isSynced,
      source: 'LRCLIB',
    );
  }

  static List<DiscoverLyricsLine> parseLrc(String input) {
    final result = <DiscoverLyricsLine>[];
    final timestamp = RegExp(r'\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]');
    for (final rawLine in input.split(RegExp(r'\r?\n'))) {
      final matches = timestamp.allMatches(rawLine).toList(growable: false);
      final text = rawLine.replaceAll(timestamp, '').trim();
      if (text.isEmpty) continue;
      for (final match in matches) {
        final minutes = int.tryParse(match.group(1) ?? '') ?? 0;
        final seconds = int.tryParse(match.group(2) ?? '') ?? 0;
        final fraction = (match.group(3) ?? '').padRight(3, '0');
        final milliseconds = int.tryParse(fraction) ?? 0;
        result.add(DiscoverLyricsLine(
          timeMs: minutes * 60000 + seconds * 1000 + milliseconds,
          text: text,
        ));
      }
    }
    result.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return result;
  }

  static bool isLosslessFile(String name) {
    final extension = name.split('.').last.toLowerCase();
    return const {'flac', 'alac', 'wav', 'aiff', 'aif', 'wv', 'ape', 'dsf', 'dff'}
        .contains(extension);
  }

  /// Conservative filename/path matcher. It refuses ambiguous matches rather
  /// than silently substituting a different recording or remix.
  /// Finds a lossless server file only when its indexed tags or path metadata
  /// establish the same recording as the provider track.
  static IndexedFile? findServerLosslessMatch(
    DiscoverTrack track,
    List<IndexedFile> library,
  ) {
    final target = TrackMatcher.fromDiscoverTrack(track);
    IndexedFile? best;
    var bestScore = -1;
    var bestBitrate = -1;

    for (final item in library) {
      if (item.type != 'file' || !isLosslessFile(item.name)) continue;
      final basename = item.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      final pathParts = item.path.split('/')..removeLast();
      const genericFolders = {
        'music', 'audio', 'songs', 'download', 'downloads',
        'media', 'lossless', 'flac', 'artists',
      };
      final pathArtist = pathParts
          .where((part) => !genericFolders.contains(part.toLowerCase()))
          .join(', ');
      final filenameParts = basename
          .split(RegExp(r'\s+[-–—]\s+'))
          .map((part) => part.trim())
          .where((part) => part.isNotEmpty)
          .toList(growable: false);

      final identities = <TrackIdentity>[];
      final taggedTitle = item.title?.trim() ?? '';
      final taggedArtist = item.artist?.trim() ?? '';
      final durationSeconds = item.durationMs != null && item.durationMs! > 0
          ? (item.durationMs! / 1000).round()
          : null;
      if (taggedTitle.isNotEmpty) {
        identities.add(TrackIdentity(
          title: taggedTitle,
          artist: taggedArtist.isNotEmpty ? taggedArtist : pathArtist,
          durationSeconds: durationSeconds,
          album: item.album ?? '',
        ));
      } else if (taggedArtist.isNotEmpty || pathArtist.isNotEmpty) {
        identities.add(TrackIdentity(
          // Keep the complete filename so Live/Remix/Acoustic markers remain
          // visible to TrackMatcher instead of being mistaken for artist text.
          title: basename,
          artist: taggedArtist.isNotEmpty ? taggedArtist : pathArtist,
          durationSeconds: durationSeconds,
          album: item.album ?? '',
        ));
      } else if (filenameParts.length >= 2) {
        // Try both "Artist - Title" and "Title - Artist" conventions, but
        // retain the full filename as the title identity in either case.
        for (var i = 0; i < filenameParts.length; i++) {
          final artistParts = <String>[];
          for (var j = 0; j < filenameParts.length; j++) {
            if (i != j) artistParts.add(filenameParts[j]);
          }
          identities.add(TrackIdentity(
            title: basename,
            artist: artistParts.join(', '),
            durationSeconds: durationSeconds,
            album: item.album ?? '',
          ));
        }
      } else {
        identities.add(TrackIdentity(
          title: basename,
          artist: '',
          durationSeconds: durationSeconds,
          album: item.album ?? '',
        ));
      }
      for (final identity in identities) {
        final match = TrackMatcher.compare(target, identity);
        if (!match.sameRecording) continue;
        final bitrate = estimateServerBitrateBps(item, track.durationText);
        if (match.score > bestScore ||
            (match.score == bestScore && bitrate > bestBitrate)) {
          best = item;
          bestScore = match.score;
          bestBitrate = bitrate;
        }
      }
    }
    return best;
  }

  /// Estimates the file's average encoded bitrate from its indexed byte size
  /// and duration. A zero result means the source cannot be ranked reliably.
  static int estimateServerBitrateBps(
    IndexedFile file,
    String fallbackDurationText,
  ) {
    if (file.size <= 0) return 0;
    final durationMs = file.durationMs != null && file.durationMs! > 0
        ? file.durationMs!
        : (TrackMatcher.parseDuration(fallbackDurationText) ?? 0) * 1000;
    if (durationMs <= 0) return 0;
    return (file.size * 8 * 1000 / durationMs).round();
  }

  /// Compares a matched lossless PocketLink Host file with a provider stream.
  /// A known higher bitrate wins first. If bitrates tie, a lossless Host file
  /// beats a known lossy provider stream; otherwise the already-resolved
  /// provider is retained because Host connectivity may be remote and no
  /// connection-quality advantage has been measured.
  ///
  /// If only one bitrate is available, use codec information to avoid
  /// preferring an unknown-quality source over a known lossless source.
  static bool preferServerLossless({
    required String serverFileName,
    required int serverBitrateBps,
    required String providerCodec,
    required int providerBitrateBps,
  }) {
    if (!isLosslessFile(serverFileName)) return false;

    final provider = providerCodec.toLowerCase();
    const losslessCodecs = {
      'flac', 'alac', 'wav', 'pcm', 'aiff', 'ape', 'wv',
      'wavpack', 'dsd', 'dsf', 'dff',
    };
    const lossyCodecs = {
      'opus', 'aac', 'mp3', 'mpeg', 'vorbis', 'mp2',
      'ac3', 'eac3', 'amr', 'atrac', 'wma',
    };
    final providerIsLossless = losslessCodecs.any(provider.contains);
    final providerIsLossy = lossyCodecs.any(provider.contains);

    if (serverBitrateBps > 0 && providerBitrateBps > 0) {
      if (serverBitrateBps != providerBitrateBps) {
        return serverBitrateBps > providerBitrateBps;
      }
      return providerIsLossy;
    }
    if (serverBitrateBps > 0) return true;
    if (providerBitrateBps > 0) return providerIsLossy;
    return providerIsLossy;
  }

  static String _cleanTitle(String value) => value
      .replaceAll(RegExp(r'\s*\([^)]*(official|audio|video|lyrics?|remaster|live|visualizer)[^)]*\)', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*\[[^]]*(official|audio|video|lyrics?|remaster|live|visualizer)[^]]*\]', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*[-–]\s*(official|audio|video|lyrics?).*$', caseSensitive: false), '')
      .trim();

  static String _cleanArtist(String value) => value
      .replaceAll(RegExp(r'\s*(,|&|feat\.?|ft\.?|featuring).*$', caseSensitive: false), '')
      .trim();

  static String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  static double _similarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1;
    final left = a.split(' ').toSet();
    final right = b.split(' ').toSet();
    final union = left.union(right).length;
    final jaccard = union == 0 ? 0.0 : left.intersection(right).length / union;
    final maxLength = math.max(a.length, b.length);
    final distance = _levenshtein(a, b);
    return (jaccard * 0.65 + (1 - distance / maxLength) * 0.35).clamp(0.0, 1.0).toDouble();
  }

  static int _levenshtein(String a, String b) {
    var previous = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 0; i < a.length; i++) {
      final current = List<int>.filled(b.length + 1, 0)..[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
        current[j + 1] = math.min(
          math.min(current[j] + 1, previous[j + 1] + 1),
          previous[j] + cost,
        );
      }
      previous = current;
    }
    return previous.last;
  }

  static int _durationSeconds(String text) {
    final parts = text.split(':').map(int.tryParse).toList();
    if (parts.length != 2 || parts.any((part) => part == null)) return 0;
    return parts[0]! * 60 + parts[1]!;
  }
}
