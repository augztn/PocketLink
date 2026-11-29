import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/settings/app_settings.dart';

class DiscoverShelfReveal extends StatefulWidget {
  const DiscoverShelfReveal({
    super.key,
    required this.revealKey,
    required this.child,
    required this.scrollController,
    required this.seenKeys,
    required this.revealDelay,
  });

  final String revealKey;
  final Widget child;
  final ScrollController scrollController;
  final Set<String> seenKeys;
  final Duration Function() revealDelay;

  @override
  State<DiscoverShelfReveal> createState() => _DiscoverShelfRevealState();
}

class _DiscoverShelfRevealState extends State<DiscoverShelfReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _visibilityCheckScheduled = false;
  Timer? _revealTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: AppSettings.instance.discoverShelfDurationMs),
      value: widget.seenKeys.contains(widget.revealKey) ? 1 : 0,
    );
    _controller.addStatusListener(_onRevealStatusChanged);
    widget.scrollController.addListener(_scheduleVisibilityCheck);
    AppSettings.instance.addListener(_onSettingsChanged);
    _scheduleVisibilityCheck();
  }

  @override
  void didUpdateWidget(covariant DiscoverShelfReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_scheduleVisibilityCheck);
      widget.scrollController.addListener(_scheduleVisibilityCheck);
    }
    _controller.duration =
        Duration(milliseconds: AppSettings.instance.discoverShelfDurationMs);
    _scheduleVisibilityCheck();
  }

  void _onRevealStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) setState(() {});
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    _controller.duration =
        Duration(milliseconds: AppSettings.instance.discoverShelfDurationMs);
    setState(() {});
    _scheduleVisibilityCheck();
  }

  void _scheduleVisibilityCheck() {
    if (_visibilityCheckScheduled) return;
    _visibilityCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityCheckScheduled = false;
      _checkVisibility();
    });
  }

  void _checkVisibility() {
    if (!mounted ||
        !AppSettings.instance.discoverMotion ||
        widget.seenKeys.contains(widget.revealKey) ||
        !widget.scrollController.hasClients) {
      return;
    }

    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(renderObject);
    if (viewport == null) return;

    if (viewport is! RenderBox) return;
    final viewportBox = viewport as RenderBox;
    final top = renderObject.localToGlobal(
      Offset.zero,
      ancestor: viewportBox,
    ).dy;
    final bottom = top + renderObject.size.height;
    final visible = bottom > 0 && top < viewportBox.size.height;
    if (!visible) return;

    // Mark before starting so a fast fling or sliver disposal never replays this reveal.
    widget.seenKeys.add(widget.revealKey);
    final delay = widget.revealDelay();
    if (delay == Duration.zero) {
      _controller.forward();
    } else {
      _revealTimer = Timer(delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppSettings.instance.discoverMotion ||
        widget.seenKeys.contains(widget.revealKey) && _controller.isCompleted) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final progress = const Cubic(0.2, 0, 0, 1).transform(_controller.value);
        return Opacity(
          opacity: progress,
          child: Transform.translate(
            offset: Offset(0, 20 * (1 - progress)),
            child: child,
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _revealTimer?.cancel();
    widget.scrollController.removeListener(_scheduleVisibilityCheck);
    AppSettings.instance.removeListener(_onSettingsChanged);
    _controller.removeStatusListener(_onRevealStatusChanged);
    _controller.dispose();
    super.dispose();
  }
}

class DiscoverCardReveal extends StatefulWidget {
  const DiscoverCardReveal({
    super.key,
    required this.revealKey,
    required this.child,
    required this.seenKeys,
    required this.delay,
  });

  final String revealKey;
  final Widget child;
  final Set<String> seenKeys;
  final Duration delay;

  @override
  State<DiscoverCardReveal> createState() => _DiscoverCardRevealState();
}

class _DiscoverCardRevealState extends State<DiscoverCardReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _revealTimer;

  @override
  void initState() {
    super.initState();
    final alreadySeen = widget.seenKeys.contains(widget.revealKey);
    final motionEnabled = AppSettings.instance.discoverMotion;
    if (!alreadySeen) widget.seenKeys.add(widget.revealKey);
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: AppSettings.instance.discoverShelfDurationMs),
      value: alreadySeen || !motionEnabled ? 1 : 0,
    );
    _controller.addStatusListener(_onRevealStatusChanged);
    AppSettings.instance.addListener(_onSettingsChanged);
    if (!alreadySeen && motionEnabled) {
      if (widget.delay == Duration.zero) {
        _controller.forward();
      } else {
        _revealTimer = Timer(widget.delay, () {
          if (mounted) _controller.forward();
        });
      }
    }
  }

  void _onRevealStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) setState(() {});
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    _controller.duration =
        Duration(milliseconds: AppSettings.instance.discoverShelfDurationMs);
    if (!AppSettings.instance.discoverMotion) {
      widget.seenKeys.add(widget.revealKey);
      _revealTimer?.cancel();
      _controller.value = 1;
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppSettings.instance.discoverMotion || _controller.isCompleted) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final progress = const Cubic(0.2, 0, 0, 1).transform(_controller.value);
        if (_controller.isCompleted) return child!;
        return Opacity(
          opacity: progress,
          child: Transform.translate(
            offset: Offset(0, 20 * (1 - progress)),
            child: child,
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _revealTimer?.cancel();
    AppSettings.instance.removeListener(_onSettingsChanged);
    _controller.removeStatusListener(_onRevealStatusChanged);
    _controller.dispose();
    super.dispose();
  }
}
