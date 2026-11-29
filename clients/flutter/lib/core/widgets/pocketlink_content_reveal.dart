import 'package:material_ui/material_ui.dart';

import '../motion/pocketlink_motion.dart';
import '../settings/app_settings.dart';

/// Mochy-style first-entry content reveal shared by feature screens.
///
/// Each screen reveals once per app session. Route transitions remain owned by
/// PocketLinkPageTransitionsBuilder, while this handles the screen's content.
class PocketLinkContentReveal extends StatefulWidget {
  const PocketLinkContentReveal({
    required this.child,
    required this.revealId,
    this.distance = 20,
    super.key,
  });

  final Widget child;
  final String revealId;
  final double distance;

  static final Set<String> _revealed = <String>{};

  @override
  State<PocketLinkContentReveal> createState() => _PocketLinkContentRevealState();
}

class _PocketLinkContentRevealState extends State<PocketLinkContentReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: PocketLinkMotion.contentReveal,
    );
    _controller.addStatusListener(_onAnimationStatus);
    AppSettings.instance.addListener(_onSettingsChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _startIfNeeded());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!PocketLinkMotion.enabled(context)) _finishImmediately();
    else _startIfNeeded();
  }

  @override
  void didUpdateWidget(covariant PocketLinkContentReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revealId != widget.revealId) {
      _started = false;
      _controller
        ..stop()
        ..value = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) => _startIfNeeded());
    }
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      PocketLinkContentReveal._revealed.add(widget.revealId);
    }
  }

  void _onSettingsChanged() {
    if (mounted && !AppSettings.instance.animationsEnabled) {
      _finishImmediately();
    }
  }

  void _finishImmediately() {
    _controller
      ..stop()
      ..value = 1;
    PocketLinkContentReveal._revealed.add(widget.revealId);
    _started = true;
  }

  void _startIfNeeded() {
    if (!mounted || _started) return;
    _started = true;
    if (!PocketLinkMotion.enabled(context) ||
        PocketLinkContentReveal._revealed.contains(widget.revealId)) {
      _finishImmediately();
      return;
    }
    _controller.forward();
  }

  @override
  void dispose() {
    AppSettings.instance.removeListener(_onSettingsChanged);
    _controller.removeStatusListener(_onAnimationStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _controller,
        child: RepaintBoundary(child: widget.child),
        builder: (context, child) {
          final progress = PocketLinkMotion.enabled(context)
              ? _controller.value
              : 1.0;
          return Opacity(
            opacity: progress,
            child: Transform.translate(
              offset: Offset(0, widget.distance * (1 - progress)),
              child: child,
            ),
          );
        },
      );
}
