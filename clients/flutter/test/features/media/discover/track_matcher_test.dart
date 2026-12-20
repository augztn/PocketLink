import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/discover/track_matcher.dart';

void main() {
  group('TrackMatcher', () {
    test('matches official-audio packaging and close runtimes', () {
      final match = TrackMatcher.compare(
        const TrackIdentity(title: 'Dreams (Official Audio)', artist: 'Fleetwood Mac', durationSeconds: 257),
        const TrackIdentity(title: 'Dreams', artist: 'Fleetwood Mac', durationSeconds: 258),
      );
      expect(match.sameRecording, isTrue);
      expect(match.score, greaterThan(100));
    });

    test('accepts a shared credited artist across different credit lists', () {
      expect(TrackMatcher.isSameRecording(
        const TrackIdentity(title: 'Song', artist: 'Artist A, Artist B', durationSeconds: 180),
        const TrackIdentity(title: 'Song', artist: 'Artist B feat. Artist C', durationSeconds: 181),
      ), isTrue);
    });

    test('keeps live, remix and acoustic versions distinct', () {
      expect(TrackMatcher.isSameRecording(
        const TrackIdentity(title: 'Song (Live)', artist: 'Artist', durationSeconds: 180),
        const TrackIdentity(title: 'Song', artist: 'Artist', durationSeconds: 180),
      ), isFalse);
      expect(TrackMatcher.isSameRecording(
        const TrackIdentity(title: 'Song (Remix)', artist: 'Artist', durationSeconds: 180),
        const TrackIdentity(title: 'Song (Acoustic)', artist: 'Artist', durationSeconds: 180),
      ), isFalse);
    });

    test('rejects conflicting artists and runtimes over 30 seconds apart', () {
      expect(TrackMatcher.isSameRecording(
        const TrackIdentity(title: 'Song', artist: 'Artist A', durationSeconds: 180),
        const TrackIdentity(title: 'Song', artist: 'Artist B', durationSeconds: 180),
      ), isFalse);
      expect(TrackMatcher.isSameRecording(
        const TrackIdentity(title: 'Song', artist: 'Artist', durationSeconds: 180),
        const TrackIdentity(title: 'Song', artist: 'Artist', durationSeconds: 240),
      ), isFalse);
    });

    test('does not infer identity from title alone', () {
      expect(TrackMatcher.isSameRecording(
        const TrackIdentity(title: 'Song'),
        const TrackIdentity(title: 'Song'),
      ), isFalse);
    });

    test('parses mm:ss and hh:mm:ss durations and rejects malformed values', () {
      expect(TrackMatcher.parseDuration('04:17'), 257);
      expect(TrackMatcher.parseDuration('1:02:03'), 3723);
      expect(TrackMatcher.parseDuration('04:99'), isNull);
      expect(TrackMatcher.parseDuration('unknown'), isNull);
    });
  });
}
