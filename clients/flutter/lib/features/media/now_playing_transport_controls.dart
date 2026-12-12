import 'package:material_ui/material_ui.dart';

import 'now_playing_scrubber.dart';

/// Stream-driven transport controls for the expanded Now Playing screen.
class NowPlayingTransportControls extends StatelessWidget {
  const NowPlayingTransportControls({
    required this.playing,
    required this.buffering,
    required this.duration,
    required this.position,
    required this.initialPlaying,
    required this.initialBuffering,
    required this.initialDuration,
    required this.initialPosition,
    required this.selectionLoading,
    required this.hasMultipleTracks,
    required this.onPrevious,
    required this.onPlayPause,
    required this.onNext,
    this.previousKey,
    this.playKey,
    this.nextKey,
    super.key,
  });

  final Stream<bool> playing;
  final Stream<bool> buffering;
  final Stream<Duration> duration;
  final Stream<Duration> position;
  final bool initialPlaying;
  final bool initialBuffering;
  final Duration initialDuration;
  final Duration initialPosition;
  final bool Function() selectionLoading;
  final bool Function() hasMultipleTracks;
  final VoidCallback onPrevious;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final Key? previousKey;
  final Key? playKey;
  final Key? nextKey;

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
        stream: position,
        initialData: initialPosition,
        builder: (context, positionSnapshot) => StreamBuilder<bool>(
          stream: playing,
          initialData: initialPlaying,
          builder: (context, playingSnapshot) => StreamBuilder<bool>(
            stream: buffering,
            initialData: initialBuffering,
            builder: (context, bufferingSnapshot) => StreamBuilder<Duration>(
              stream: duration,
              initialData: initialDuration,
              builder: (context, durationSnapshot) {
                final isPlaying = playingSnapshot.data ?? false;
                final currentPosition = positionSnapshot.data ?? Duration.zero;
                final loading = selectionLoading() ||
                    (bufferingSnapshot.data ?? false) ||
                    (durationSnapshot.data ?? Duration.zero) <= Duration.zero ||
                    // playWhenReady can become true before the first decoded
                    // audio frame advances the playback clock. Keep the
                    // transport visibly busy during that startup interval.
                    (isPlaying && currentPosition <= Duration.zero);
                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _TransportGlyph(
                      key: previousKey,
                      tooltip: 'Previous track',
                      icon: Icons.fast_rewind_rounded,
                      size: 44,
                      touchSize: 78,
                      enabled: hasMultipleTracks(),
                      onTap: onPrevious,
                    ),
                    PlaybackLoadingIndicator(
                      loading: loading,
                      size: 92,
                      indicatorSize: 38,
                      child: _TransportGlyph(
                        key: playKey,
                        tooltip: isPlaying ? 'Pause' : 'Play',
                        icon: isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 74,
                        touchSize: 92,
                        enabled: !loading,
                        onTap: onPlayPause,
                      ),
                    ),
                    _TransportGlyph(
                      key: nextKey,
                      tooltip: 'Next track',
                      icon: Icons.fast_forward_rounded,
                      size: 44,
                      touchSize: 78,
                      enabled: hasMultipleTracks(),
                      onTap: onNext,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
}

class _TransportGlyph extends StatefulWidget {
  const _TransportGlyph({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.size,
    this.touchSize = 78,
    required this.enabled,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final double size;
  final double touchSize;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_TransportGlyph> createState() => _TransportGlyphState();
}

class _TransportGlyphState extends State<_TransportGlyph> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: widget.tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onTap : null,
          onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: () => setState(() => _pressed = false),
          child: SizedBox(
            width: widget.touchSize,
            height: widget.touchSize,
            child: Center(
              child: AnimatedScale(
                scale: _pressed ? 0.88 : 1,
                duration: const Duration(milliseconds: 110),
                curve: Curves.easeOutCubic,
                child: Icon(
                  widget.icon,
                  size: widget.size,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      );
}
