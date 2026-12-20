import 'discover_models.dart';

/// Provider-independent metadata used to identify a recording.
class TrackIdentity {
  const TrackIdentity({
    required this.title,
    this.artist = '',
    this.durationSeconds,
    this.album = '',
    this.explicit,
  });
  final String title;
  final String artist;
  final int? durationSeconds;
  final String album;
  final bool? explicit;
}

class TrackMatch {
  const TrackMatch({required this.score, required this.sameRecording});
  final int score;
  final bool sameRecording;
}

class RankedTrackMatch {
  const RankedTrackMatch({required this.candidate, required this.match});
  final TrackIdentity candidate;
  final TrackMatch match;
}

/// Conservative recording matcher. Provider IDs and stream URLs are ignored.
class TrackMatcher {
  static const maximumDurationDifferenceSeconds = 30;
  static const exactDurationDifferenceSeconds = 3;

  static TrackIdentity fromDiscoverTrack(DiscoverTrack track) => TrackIdentity(
    title: track.title,
    artist: track.artist,
    durationSeconds: parseDuration(track.durationText),
  );

  static int? parseDuration(String value) {
    final parts = value.trim().split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    final values = parts.map(int.tryParse).toList(growable: false);
    if (values.any((v) => v == null || v < 0)) return null;
    if (values.length == 2) {
      if (values[1]! >= 60) return null;
      return values[0]! * 60 + values[1]!;
    }
    if (values[1]! >= 60 || values[2]! >= 60) return null;
    return values[0]! * 3600 + values[1]! * 60 + values[2]!;
  }

  static String normalizedArtist(String value) {
    final credits = _artistCredits(value);
    return credits.isEmpty ? '' : credits.first;
  }

  static TrackMatch compare(TrackIdentity a, TrackIdentity b) {
    final titleA = _titleCore(a.title);
    final titleB = _titleCore(b.title);
    if (titleA.isEmpty || titleB.isEmpty) return const TrackMatch(score: 0, sameRecording: false);
    if (!_sameSet(_versions(a.title), _versions(b.title))) {
      return const TrackMatch(score: 0, sameRecording: false);
    }
    if (a.explicit != null && b.explicit != null && a.explicit != b.explicit) {
      return const TrackMatch(score: 0, sameRecording: false);
    }

    final exactTitle = titleA == titleB;
    final containedTitle = titleA.length > 3 && titleB.length > 3 &&
        (titleA.contains(titleB) || titleB.contains(titleA));
    if (!exactTitle && !containedTitle) return const TrackMatch(score: 0, sameRecording: false);

    final artistsA = _artistCredits(a.artist);
    final artistsB = _artistCredits(b.artist);
    final sharedArtist = artistsA.intersection(artistsB).isNotEmpty;
    if (artistsA.isNotEmpty && artistsB.isNotEmpty && !sharedArtist) {
      return const TrackMatch(score: 0, sameRecording: false);
    }

    int? durationDifference;
    if (a.durationSeconds != null && b.durationSeconds != null) {
      durationDifference = (a.durationSeconds! - b.durationSeconds!).abs();
      if (durationDifference > maximumDurationDifferenceSeconds) {
        return const TrackMatch(score: 0, sameRecording: false);
      }
    }
    final albumA = _normalize(a.album);
    final albumB = _normalize(b.album);
    final sameAlbum = albumA.isNotEmpty && albumA == albumB;

    // A title-only collision is insufficient evidence of recording identity.
    if (!sharedArtist && durationDifference == null && !sameAlbum) {
      return const TrackMatch(score: 0, sameRecording: false);
    }

    var score = exactTitle ? 100 : 75;
    if (sharedArtist) score += 25;
    if (durationDifference != null) {
      score += durationDifference <= exactDurationDifferenceSeconds ? 40 : 15;
    }
    if (sameAlbum) score += 35;
    if (a.explicit != null && b.explicit != null) score += 20;
    return TrackMatch(score: score, sameRecording: true);
  }

  static bool isSameRecording(TrackIdentity a, TrackIdentity b) =>
      compare(a, b).sameRecording;

  static List<RankedTrackMatch> ranked(TrackIdentity target, Iterable<TrackIdentity> candidates) {
    final result = candidates.map((candidate) => RankedTrackMatch(
      candidate: candidate,
      match: compare(target, candidate),
    )).where((entry) => entry.match.sameRecording).toList()
      ..sort((a, b) => b.match.score.compareTo(a.match.score));
    return List.unmodifiable(result);
  }

  static String _titleCore(String value) {
    var title = value.replaceAll(
      RegExp(r'\s*[\[(](?:official\s+)?(?:audio|video|lyrics?|visualizer|lyric\s+video)[^\])]*[\])]', caseSensitive: false), ' ');
    title = title.replaceAll(
      RegExp(r'\s*[-–—]\s*(?:official\s+)?(?:audio|video|lyrics?)(?:\s+.*)?$', caseSensitive: false), ' ');
    return _normalize(title);
  }

  static Set<String> _versions(String value) {
    const markers = {
      'remix', 'live', 'unplugged', 'acoustic', 'instrumental', 'karaoke',
      'cover', 'demo', 'remake', 'rework', 'extended', 'edit', 'mix', 'dub',
      'vip', 'session', 'sped', 'slowed', 'reverb', 'nightcore', 'lofi', 'orchestral',
    };
    final text = value.toLowerCase();
    return markers.where((marker) =>
      RegExp(r'(?:^|[^a-z])' + marker + r'(?:[^a-z]|$)').hasMatch(text)).toSet();
  }

  static Set<String> _artistCredits(String value) {
    final text = value
      .replaceAll(RegExp(r'\b(?:feat\.?|ft\.?|featuring)\b', caseSensitive: false), ',')
      .replaceAll('&', ',').replaceAll(' and ', ',').replaceAll(' x ', ',').replaceAll('·', ',');
    return text.split(',').map(_normalize).where((credit) =>
      credit.isNotEmpty && !const {'discover', 'unknown', 'pocketlink'}.contains(credit)).toSet();
  }

  static String _normalize(String value) => value.toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim().replaceAll(RegExp(r'\s+'), ' ');

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}
