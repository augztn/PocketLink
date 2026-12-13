/// Snapshot of the playback selection that failed and started recovery.
class DiscoverRetryGuard {
  const DiscoverRetryGuard({
    required this.queueSession,
    required this.queueIndex,
    required this.playbackTransition,
    required this.trackId,
    required this.selectionGeneration,
  });

  final int queueSession;
  final int queueIndex;
  final int playbackTransition;
  final String trackId;
  final int selectionGeneration;

  bool matches({
    required int queueSession,
    required int queueIndex,
    required int playbackTransition,
    required String? trackId,
    required int selectionGeneration,
  }) =>
      this.queueSession == queueSession &&
      this.queueIndex == queueIndex &&
      this.playbackTransition == playbackTransition &&
      this.trackId == trackId &&
      this.selectionGeneration == selectionGeneration;
}


/// Removes characters rejected by mpv's HTTP User-Agent header validator.
String sanitizeDiscoverUserAgent(String? value) {
  final sanitized = (value ?? '')
      .replaceAll(RegExp(r'[\r\n\x00,]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return sanitized.isEmpty
      ? 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0.0.0 Mobile Safari/537.36'
      : sanitized;
}
