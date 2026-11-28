import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Interactive seek arc used by Mochy's Poster-style player.
///
/// The arc follows the visible lower rim in portrait and the visible right rim
/// in landscape. Pointer hit testing is restricted to the ring so ordinary
/// gestures elsewhere in Now Playing remain available.
class PosterCoverRing extends StatefulWidget {
  const PosterCoverRing({
    required this.center,
    required this.radius,
    required this.landscape,
    required this.position,
    required this.duration,
    required this.onSeek,
    required this.expansion,
    required this.isPlaying,
    required this.trackIdentity,
    super.key,
  });

  final Offset center;
  final double radius;
  final bool landscape;
  final Duration position;
  final Duration duration;
  final ValueChanged<Duration> onSeek;
  final ValueNotifier<double> expansion;
  final bool isPlaying;
  final String trackIdentity;

  @override
  State<PosterCoverRing> createState() => _PosterCoverRingState();
}

class _PosterCoverRingState extends State<PosterCoverRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _expandController;
  Timer? _collapseTimer;
  Offset? _dragOrigin;
  double _scrubProgress = -1;
  bool _scrubbing = false;

  @override
  void initState() {
    super.initState();
    _expandController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 300),
    )..addListener(_publishExpansion);
    if (widget.isPlaying) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _peekRingFor(const Duration(seconds: 3));
      });
    }
  }

  @override
  void didUpdateWidget(covariant PosterCoverRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.center != widget.center ||
        oldWidget.radius != widget.radius ||
        oldWidget.landscape != widget.landscape) {
      _dragOrigin = null;
      _scrubProgress = -1;
      _scrubbing = false;
    }
    if (widget.isPlaying &&
        (!oldWidget.isPlaying || oldWidget.trackIdentity != widget.trackIdentity)) {
      _peekRingFor(const Duration(seconds: 3));
    }
  }

  @override
  void dispose() {
    _collapseTimer?.cancel();
    _expandController
      ..removeListener(_publishExpansion)
      ..dispose();
    super.dispose();
  }

  void _publishExpansion() {
    if (widget.expansion.value != _expandController.value) {
      widget.expansion.value = _expandController.value;
    }
  }

  void _showExpandedRing() {
    _collapseTimer?.cancel();
    _expandController.forward();
  }

  void _peekRingFor(Duration duration) {
    _showExpandedRing();
    _collapseTimer?.cancel();
    _collapseTimer = Timer(duration, () {
      if (mounted && !_scrubbing) _expandController.reverse();
    });
  }

  void _collapseRingSoon() {
    _collapseTimer?.cancel();
    _collapseTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) _expandController.reverse();
    });
  }

  double _fractionAt(Offset point, Size size) =>
      PosterRingGeometry(
        center: widget.center,
        radius: widget.radius,
        size: size,
        landscape: widget.landscape,
      ).fractionAt(point);

  void _onPanStart(DragStartDetails details) {
    _dragOrigin = details.localPosition;
    _scrubProgress = -1;
    _scrubbing = false;
    _showExpandedRing();
  }

  void _onPanUpdate(DragUpdateDetails details, Size size) {
    final origin = _dragOrigin;
    if (origin == null || widget.duration <= Duration.zero) return;
    final point = details.localPosition;
    final movement = point - origin;
    if (movement.distance < 8) return;

    final radial = point - widget.center;
    final radialLength = radial.distance;
    final movementLength = movement.distance;
    if (radialLength <= 0 || movementLength <= 0) return;
    final radialComponent =
        (movement.dx * radial.dx + movement.dy * radial.dy) /
            (radialLength * movementLength);
    final alongness =
        math.sqrt((1 - radialComponent * radialComponent).clamp(0.0, 1.0));
    // A movement across the ring is a dismissal/scroll gesture, not a seek.
    if (!_scrubbing && alongness < 0.55) return;

    _scrubbing = true;
    setState(() {
      _scrubProgress = _fractionAt(point, size);
    });
  }

  void _finishScrub() {
    if (_scrubbing && _scrubProgress >= 0 && widget.duration > Duration.zero) {
      final milliseconds =
          (widget.duration.inMilliseconds * _scrubProgress).round();
      widget.onSeek(Duration(milliseconds: milliseconds));
    }
    _dragOrigin = null;
    _scrubProgress = -1;
    _scrubbing = false;
    _collapseRingSoon();
  }

  void _onTapUp(TapUpDetails details, Size size) {
    if (widget.duration <= Duration.zero) return;
    final fraction = _fractionAt(details.localPosition, size);
    widget.onSeek(
      Duration(
        milliseconds: (widget.duration.inMilliseconds * fraction).round(),
      ),
    );
    _showExpandedRing();
    _collapseRingSoon();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          return GestureDetector(
            behavior: HitTestBehavior.deferToChild,
            onTapUp: (details) => _onTapUp(details, size),
            onPanStart: _onPanStart,
            onPanUpdate: (details) => _onPanUpdate(details, size),
            onPanEnd: (_) => _finishScrub(),
            onPanCancel: _finishScrub,
            child: AnimatedBuilder(
              animation: _expandController,
              builder: (context, _) => CustomPaint(
                size: size,
                painter: _PosterRingPainter(
                  geometry: PosterRingGeometry(
                    center: widget.center,
                    radius: widget.radius,
                    size: size,
                    landscape: widget.landscape,
                  ),
                  progress: _scrubProgress >= 0
                      ? _scrubProgress
                      : widget.duration > Duration.zero
                          ? (widget.position.inMilliseconds /
                                  widget.duration.inMilliseconds)
                              .clamp(0.0, 1.0)
                              .toDouble()
                          : 0,
                  expanded: _expandController.value,
                  position: _scrubProgress >= 0
                      ? Duration(
                          milliseconds:
                              (widget.duration.inMilliseconds * _scrubProgress)
                                  .round(),
                        )
                      : widget.position,
                  duration: widget.duration,
                ),
              ),
            ),
          );
        },
      );
}

/// Geometry shared by the painter and its hit testing; useful for regression
/// tests because portrait and landscape use different visible circle edges.
class PosterRingGeometry {
  const PosterRingGeometry({
    required this.center,
    required this.radius,
    required this.size,
    required this.landscape,
  });

  final Offset center;
  final double radius;
  final Size size;
  final bool landscape;

  double _angleAtX(double x, double radius) {
    final dx = (x - center.dx).clamp(-radius * 0.999, radius * 0.999);
    return math.atan2(math.sqrt(radius * radius - dx * dx), dx);
  }

  double _angleAtY(double y, double radius) {
    final dy = (y - center.dy).clamp(-radius * 0.999, radius * 0.999);
    return math.atan2(dy, math.sqrt(radius * radius - dy * dy));
  }

  double get startAngle => landscape
      ? _angleAtY(10, radius)
      : _angleAtX(14, radius);

  double get endAngle => landscape
      ? _angleAtY(size.height - 10, radius)
      : _angleAtX(size.width - 10, radius);

  double get barRadius => radius - 15;

  double fractionAt(Offset point) {
    final angle = math.atan2(point.dy - center.dy, point.dx - center.dx);
    final span = endAngle - startAngle;
    if (span.abs() < 0.0001) return 0;
    return ((angle - startAngle) / span).clamp(0.0, 1.0).toDouble();
  }

  bool hitTest(Offset point) {
    final distance = (point - center).distance;
    final radiusDistance = (distance - barRadius).abs();
    if (radiusDistance > 50) return false;
    final angle = math.atan2(point.dy - center.dy, point.dx - center.dx);
    final lower = math.min(startAngle, endAngle) - 0.07;
    final upper = math.max(startAngle, endAngle) + 0.07;
    return angle >= lower && angle <= upper;
  }
}

class _PosterRingPainter extends CustomPainter {
  const _PosterRingPainter({
    required this.geometry,
    required this.progress,
    required this.expanded,
    required this.position,
    required this.duration,
  });

  final PosterRingGeometry geometry;
  final double progress;
  final double expanded;
  final Duration position;
  final Duration duration;

  @override
  bool? hitTest(Offset position) => geometry.hitTest(position);

  @override
  void paint(Canvas canvas, Size size) {
    final radius = geometry.barRadius + 37 * expanded;
    final rect = Rect.fromCircle(center: geometry.center, radius: radius);
    final start = geometry.startAngle;
    final sweep = geometry.endAngle - start;
    final ink = 0.3 + 0.7 * expanded;
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 + 4 * expanded
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: 0.38 * ink);
    final playedPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 + 4 * expanded
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: 0.96 * ink);

    canvas.drawArc(rect, start, sweep, false, trackPaint);
    if (progress > 0) {
      canvas.drawArc(
        rect,
        start,
        sweep * progress.clamp(0.0, 1.0),
        false,
        playedPaint,
      );
    }

    final labelsOpacity =
        ((expanded - 0.3) / 0.7).clamp(0.0, 1.0).toDouble();
    if (labelsOpacity <= 0 || duration <= Duration.zero) return;
    _drawTimeLabel(
      canvas,
      _formatTime(position),
      start,
      radius,
      labelsOpacity,
      outward: sweep < 0 ? 1 : -1,
    );
    _drawTimeLabel(
      canvas,
      _formatTime(duration),
      geometry.endAngle,
      radius,
      labelsOpacity,
      outward: sweep < 0 ? -1 : 1,
    );
  }

  void _drawTimeLabel(
    Canvas canvas,
    String text,
    double angle,
    double radius,
    double opacity, {
    required double outward,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: Colors.white.withValues(alpha: opacity),
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final gap = painter.width / 2 + 10;
    final labelAngle = angle + outward * (gap / radius);
    final point = geometry.center +
        Offset(math.cos(labelAngle), math.sin(labelAngle)) * radius;
    var rotation = labelAngle - math.pi / 2;
    while (rotation > math.pi / 2) {
      rotation -= math.pi;
    }
    while (rotation < -math.pi / 2) {
      rotation += math.pi;
    }
    canvas.save();
    canvas.translate(point.dx, point.dy);
    canvas.rotate(rotation);
    painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
    canvas.restore();
  }

  String _formatTime(Duration value) {
    final totalSeconds = value.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  bool shouldRepaint(covariant _PosterRingPainter oldDelegate) =>
      oldDelegate.geometry.center != geometry.center ||
      oldDelegate.geometry.radius != geometry.radius ||
      oldDelegate.geometry.size != geometry.size ||
      oldDelegate.geometry.landscape != geometry.landscape ||
      oldDelegate.progress != progress ||
      oldDelegate.expanded != expanded ||
      oldDelegate.position != position ||
      oldDelegate.duration != duration;
}
