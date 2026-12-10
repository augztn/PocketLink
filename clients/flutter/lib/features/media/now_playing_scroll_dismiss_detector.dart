import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// Observes downward drags without competing with the scrollable's recognizer.
class NowPlayingScrollDismissDetector extends StatefulWidget {
  const NowPlayingScrollDismissDetector({
    required this.child,
    this.enabled = true,
    this.scrollableKey,
    required this.onDismissDragStart,
    required this.onDismissDragUpdate,
    required this.onDismissDragEnd,
    super.key,
  });

  final Widget child;
  final bool enabled;
  final GlobalKey? scrollableKey;
  final VoidCallback onDismissDragStart;
  final ValueChanged<double> onDismissDragUpdate;
  final ValueChanged<double> onDismissDragEnd;

  @override
  State<NowPlayingScrollDismissDetector> createState() =>
      _NowPlayingScrollDismissDetectorState();
}

class _NowPlayingScrollDismissDetectorState
    extends State<NowPlayingScrollDismissDetector> {
  // Wait for an initial 8 px directional movement before treating the pointer
  // as a dismissal drag. This observes direction without stealing the
  // gesture arena from the nested scrollable.
  static const double _directionLockDistance = 8;
  static const double _minimumDismissVelocity = 220;

  int? _activePointer;
  double _scrollOffset = 0;
  double _scrollOffsetAtPointerDown = 0;
  Offset? _pointerStart;
  Offset? _lastPointerPosition;
  VelocityTracker? _velocityTracker;
  bool _dismissDragStarted = false;
  int _axisLock = 0; // 0 undecided, 1 horizontal, 2 vertical

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled || _activePointer != null) return;
    _activePointer = event.pointer;
    _pointerStart = event.position;
    _lastPointerPosition = event.position;
    _scrollOffsetAtPointerDown = _scrollOffset;
    final key = widget.scrollableKey;
    if (key != null) {
      final renderObject = key.currentContext?.findRenderObject();
      if (renderObject is RenderBox && renderObject.hasSize) {
        final bounds =
            renderObject.localToGlobal(Offset.zero) & renderObject.size;
        if (!bounds.contains(event.position)) _scrollOffsetAtPointerDown = 0;
      } else {
        _scrollOffsetAtPointerDown = 0;
      }
    }
    _dismissDragStarted = false;
    _axisLock = 0;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!widget.enabled || event.pointer != _activePointer) return;
    _velocityTracker?.addPosition(event.timeStamp, event.position);
    _applyPointerPosition(event.position);
  }

  void _applyPointerPosition(Offset position) {
    final start = _pointerStart;
    final previous = _lastPointerPosition;
    if (start == null ||
        previous == null ||
        _scrollOffsetAtPointerDown > 0.5) {
      _lastPointerPosition = position;
      return;
    }

    final total = position - start;
    if (_axisLock == 0 && total.distance >= _directionLockDistance) {
      _axisLock = total.dy.abs() >= total.dx.abs() * 0.85 ? 2 : 1;
    }
    if (_axisLock == 2 && total.dy > 0 && !_dismissDragStarted) {
      _dismissDragStarted = true;
      widget.onDismissDragStart();
      widget.onDismissDragUpdate(total.dy);
    } else if (_axisLock == 2 && _dismissDragStarted) {
      final delta = position.dy - previous.dy;
      if (delta != 0) widget.onDismissDragUpdate(delta);
    }
    // Always advance the sample, including undecided/horizontal movement.
    _lastPointerPosition = position;
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (!widget.enabled || event.pointer != _activePointer) return;
    final tracker = _velocityTracker;
    if (tracker == null) {
      _resetPointer();
      return;
    }
    tracker.addPosition(event.timeStamp, event.position);
    _applyPointerPosition(event.position);
    final start = _pointerStart;
    final total = start == null ? Offset.zero : event.position - start;
    final velocity = tracker.getVelocity().pixelsPerSecond.dy;

    if (_axisLock == 0 && total.distance >= _directionLockDistance) {
      _axisLock = total.dy.abs() >= total.dx.abs() * 0.85 ? 2 : 1;
    }
    if (!_dismissDragStarted &&
        _axisLock == 2 &&
        total.dy > 0 &&
        _scrollOffsetAtPointerDown <= 0.5 &&
        (total.dy >= MediaQuery.sizeOf(context).height * 0.20 ||
            velocity >= _minimumDismissVelocity)) {
      _dismissDragStarted = true;
      widget.onDismissDragStart();
      widget.onDismissDragUpdate(total.dy);
    }

    final shouldEnd = _dismissDragStarted;
    _resetPointer();
    if (shouldEnd) widget.onDismissDragEnd(velocity);
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointer) return;
    final shouldEnd = _dismissDragStarted;
    _resetPointer();
    if (shouldEnd) widget.onDismissDragEnd(0);
  }

  void _resetPointer() {
    _activePointer = null;
    _pointerStart = null;
    _lastPointerPosition = null;
    _velocityTracker = null;
    _dismissDragStarted = false;
    _axisLock = 0;
    _scrollOffsetAtPointerDown = 0;
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (widget.enabled && notification.depth == 0) {
      _scrollOffset = notification.metrics.pixels;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _handleScrollNotification,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _handlePointerDown,
          onPointerMove: _handlePointerMove,
          onPointerUp: _handlePointerUp,
          onPointerCancel: _handlePointerCancel,
          child: widget.child,
        ),
      );
}
