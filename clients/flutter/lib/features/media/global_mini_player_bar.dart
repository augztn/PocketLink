import 'dart:typed_data';

import 'package:flutter/gestures.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/widgets/liquid_glass_pill.dart';
import 'persistent_audio_player.dart';
import 'now_playing_artwork_palette.dart';
import 'track_artwork_view.dart';
import 'media_metadata.dart';

/// Compact, app-wide music controls shown above the navigation dock.
class GlobalMiniPlayerBar extends StatelessWidget {
  const GlobalMiniPlayerBar({
    required this.item,
    required this.visible,
    required this.reduceMotion,
    required this.isPlaying,
    this.isLoading = false,
    required this.position,
    required this.duration,
    required this.canSkipPrevious,
    required this.canSkipNext,
    required this.onOpen,
    required this.onDismiss,
    required this.onTogglePlayback,
    required this.onSkipPrevious,
    required this.onSkipNext,
    this.surfaceKey,
    this.hasFloatingNavBar = true,
    this.compact = false,
    this.surfaceIntensity = 1.0,
    this.opacity = 1.0,
    this.artworkBytes,
    this.artworkKey,
    this.titleKey,
    this.artistKey,
    this.previousKey,
    this.playPauseKey,
    this.nextKey,
    this.onExpandDragStart,
    this.onExpandDragUpdate,
    this.onExpandDragEnd,
    super.key,
  });

  final MediaQueueItem item;
  final bool visible;
  final bool reduceMotion;
  final bool isPlaying;
  final bool isLoading;
  final Duration position;
  final Duration duration;
  final bool canSkipPrevious;
  final bool canSkipNext;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;
  final VoidCallback onTogglePlayback;
  final VoidCallback onSkipPrevious;
  final VoidCallback onSkipNext;
  final Key? surfaceKey;
  final bool hasFloatingNavBar;
  final bool compact;
  final double surfaceIntensity;
  final double opacity;
  final Uint8List? artworkBytes;
  final Key? artworkKey;
  final Key? titleKey;
  final Key? artistKey;
  final Key? previousKey;
  final Key? playPauseKey;
  final Key? nextKey;
  final VoidCallback? onExpandDragStart;
  final ValueChanged<double>? onExpandDragUpdate;
  final ValueChanged<double>? onExpandDragEnd;

  double get _progress {
    if (duration <= Duration.zero) return 0;
    return (position.inMilliseconds / duration.inMilliseconds)
        .clamp(0.0, 1.0)
        .toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final foreground = isLight ? const Color(0xFF0F172A) : colors.onSurface;
    final secondaryForeground =
        isLight ? const Color(0xFF475569) : colors.onSurfaceVariant;

    final safeInsets = MediaQuery.paddingOf(context);
    final pathParts = item.path.split('/');
    final folderName = pathParts.length > 1
        ? pathParts[pathParts.length - 2]
        : 'Internal storage';
    final artworkPalette = NowPlayingArtworkPalette.fallback(
      title: item.title,
      folderName: folderName,
      path: item.path,
    );

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        // Match the full 3+1 dock width, including the circular Music button.
        padding: compact
            ? const EdgeInsets.only(top: 4)
            : EdgeInsets.fromLTRB(
                safeInsets.left + 16.0,
                4,
                safeInsets.right + 16.0,
                0,
              ),
        // Fade the entire docked surface, not just its controls. The opaque
        // glass shell otherwise remains above the morph overlay as a grey box.
        child: Opacity(
          opacity: visible ? opacity.clamp(0.0, 1.0).toDouble() : 0.0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF17181B),
              borderRadius: BorderRadius.circular(34),
            ),
            child: SmokedGlassSurface(
              key: surfaceKey,
              radius: BorderRadius.circular(34),
              intensity: surfaceIntensity,
              child: _MiniPlayerGestureSurface(
              onTap: onOpen,
              onDismiss: onDismiss,
              isPlaying: isPlaying,
              canSkipPrevious: canSkipPrevious,
              canSkipNext: canSkipNext,
              onSkipPrevious: onSkipPrevious,
              onSkipNext: onSkipNext,
              onExpandDragStart: onExpandDragStart,
              onExpandDragUpdate: onExpandDragUpdate,
              onExpandDragEnd: onExpandDragEnd,
              child: Material(
                  type: MaterialType.transparency,
                borderRadius: BorderRadius.circular(34),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 64,
                        child: Row(
                          children: [
                            const SizedBox(width: 10),
                            Container(
                              key: artworkKey,
                              width: 42,
                              height: 42,
                              clipBehavior: Clip.antiAlias,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: TrackArtworkView(
                                bytes: artworkBytes,
                                artworkUrl: item.artworkUrl,
                                fallbackColors: artworkPalette,
                                fallbackIconSize: 19,
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 260),
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                transitionBuilder: (child, animation) => FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, 0.16),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                                child: Column(
                                  key: ValueKey('${item.volume}:${item.path}:${item.title}'),
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.title,
                                      key: titleKey,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelLarge
                                          ?.copyWith(
                                            color: foreground,
                                            fontWeight: FontWeight.w800,
                                          ),
                                    ),
                                    Text(
                                      key: artistKey,
                                      isPlaying
                                          ? resolveMediaArtist(artist: item.artist, title: item.title, path: item.path, fallback: item.sourceLabel)
                                          : 'PAUSED',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(
                                            fontSize: 8,
                                            letterSpacing: 0.45,
                                            color: secondaryForeground,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            IconButton(
                              key: previousKey,
                              tooltip: 'Previous track',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 32,
                                height: 40,
                              ),
                              onPressed:
                                  canSkipPrevious ? onSkipPrevious : null,
                              color: foreground,
                              icon: const Icon(
                                Icons.skip_previous_rounded,
                                size: 20,
                              ),
                            ),
                            IconButton(
                              key: playPauseKey,
                              tooltip: isPlaying ? 'Pause' : 'Play',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 34,
                                height: 40,
                              ),
                              onPressed: isLoading ? null : onTogglePlayback,
                              color: foreground,
                              icon: isLoading
                                  ? SizedBox(
                                      width: 17,
                                      height: 17,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        valueColor: AlwaysStoppedAnimation<Color>(foreground),
                                      ),
                                    )
                                  : AnimatedSwitcher(
                                      duration: const Duration(milliseconds: 180),
                                      transitionBuilder: (child, animation) => ScaleTransition(
                                        scale: animation,
                                        child: FadeTransition(opacity: animation, child: child),
                                      ),
                                      child: Icon(
                                        isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                        key: ValueKey(isPlaying),
                                        size: 22,
                                      ),
                                    ),
                            ),
                            IconButton(
                              key: nextKey,
                              tooltip: 'Next track',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 32,
                                height: 40,
                              ),
                              onPressed: canSkipNext ? onSkipNext : null,
                              color: foreground,
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 5),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: _progress,
                            minHeight: 2.5,
                            backgroundColor:
                                colors.onSurface.withValues(alpha: 0.07),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              colors.primary.withValues(alpha: 0.92),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
              ),
            ),
          ),
        ),
      ),
    ),
    );
  }
}

/// Locks a shared pan gesture to its dominant axis after pointer-down jitter.
class _MiniPlayerGestureSurface extends StatefulWidget {
  const _MiniPlayerGestureSurface({
    required this.child,
    required this.onTap,
    required this.onDismiss,
    required this.isPlaying,
    required this.canSkipPrevious,
    required this.canSkipNext,
    required this.onSkipPrevious,
    required this.onSkipNext,
    required this.onExpandDragStart,
    required this.onExpandDragUpdate,
    required this.onExpandDragEnd,
  });

  final Widget child;
  final VoidCallback onTap;
  final VoidCallback onDismiss;
  final bool isPlaying;
  final bool canSkipPrevious;
  final bool canSkipNext;
  final VoidCallback onSkipPrevious;
  final VoidCallback onSkipNext;
  final VoidCallback? onExpandDragStart;
  final ValueChanged<double>? onExpandDragUpdate;
  final ValueChanged<double>? onExpandDragEnd;

  @override
  State<_MiniPlayerGestureSurface> createState() =>
      _MiniPlayerGestureSurfaceState();
}

class _MiniPlayerGestureSurfaceState extends State<_MiniPlayerGestureSurface> {
  int? _activePointer;
  Offset? _pointerDownPosition;
  VelocityTracker? _velocityTracker;
  double _deliveredVerticalDistance = 0;
  double _horizontalDistance = 0;
  Axis? _lockedAxis;
  bool _expandStarted = false;

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointer != null) return;
    _activePointer = event.pointer;
    _pointerDownPosition = event.position;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
    _deliveredVerticalDistance = 0;
    _horizontalDistance = 0;
    _lockedAxis = null;
    _expandStarted = false;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    final origin = _pointerDownPosition;
    if (origin == null) return;
    _velocityTracker?.addPosition(event.timeStamp, event.position);
    final total = event.position - origin;

    // Observe pointer movement directly. A parent Scrollable can otherwise win
    // Flutter's gesture arena against this surface's pan recognizer, preventing
    // the mini-player from ever receiving the drag in the real app.
    if (_lockedAxis == null && total.distance >= 8) {
      _lockedAxis = total.dy.abs() > total.dx.abs()
          ? Axis.vertical
          : Axis.horizontal;
    }
    if (_lockedAxis == Axis.vertical) {
      if (!_expandStarted && total.dy < 0) {
        _expandStarted = true;
        _deliveredVerticalDistance = total.dy;
        widget.onExpandDragStart?.call();
        widget.onExpandDragUpdate?.call(total.dy);
      } else if (_expandStarted) {
        final delta = total.dy - _deliveredVerticalDistance;
        _deliveredVerticalDistance = total.dy;
        if (delta.abs() > 0.001) widget.onExpandDragUpdate?.call(delta);
      }
    } else if (_lockedAxis == Axis.horizontal) {
      _horizontalDistance = total.dx;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) return;
    _velocityTracker?.addPosition(event.timeStamp, event.position);
    final velocity = _velocityTracker?.getVelocity().pixelsPerSecond ??
        Offset.zero;
    if (_lockedAxis == Axis.vertical) {
      if (_expandStarted) {
        widget.onExpandDragEnd?.call(velocity.dy);
      } else if (!widget.isPlaying && velocity.dy > 300) {
        widget.onDismiss();
      }
    } else if (_lockedAxis == Axis.horizontal) {
      if (widget.canSkipNext &&
          (_horizontalDistance < -80 || velocity.dx < -500)) {
        widget.onSkipNext();
      } else if (widget.canSkipPrevious &&
          (_horizontalDistance > 80 || velocity.dx > 500)) {
        widget.onSkipPrevious();
      }
    }
    _resetGesture();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointer) return;
    if (_expandStarted) widget.onExpandDragEnd?.call(0);
    _resetGesture();
  }

  void _resetGesture() {
    _activePointer = null;
    _pointerDownPosition = null;
    _velocityTracker = null;
    _deliveredVerticalDistance = 0;
    _horizontalDistance = 0;
    _lockedAxis = null;
    _expandStarted = false;
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: widget.child,
        ),
      );
}
