import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/motion/pocketlink_motion.dart';
import '../../core/settings/app_settings.dart';

/// Original Flutter runtime shader for Mochy-inspired liquid artwork motion.
///
/// It distorts the already-blurred artwork layer only; the actual cover art,
/// text and transport controls remain pixel-stable and independently rendered.
class MochyCoverWarp extends StatefulWidget {
  const MochyCoverWarp({
    required this.child,
    this.strength = 0.016,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final double strength;
  final bool enabled;

  @override
  State<MochyCoverWarp> createState() => _MochyCoverWarpState();
}

class _MochyCoverWarpState extends State<MochyCoverWarp>
    with SingleTickerProviderStateMixin {
  static Future<ui.FragmentProgram>? _programFuture;

  late final AnimationController _clock;
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    );
    AppSettings.instance.addListener(_syncMotion);
    unawaited(_loadShader());
  }

  Future<void> _loadShader() async {
    try {
      final program = await (_programFuture ??=
          ui.FragmentProgram.fromAsset('shaders/mochy_cover_warp.frag'));
      final shader = program.fragmentShader();
      if (!mounted) {
        shader.dispose();
        return;
      }
      setState(() => _shader = shader);
      _syncMotion();
    } catch (_) {
      // Shader compilation/loading is optional; the existing blurred artwork
      // remains the supported fallback on devices without runtime effects.
    }
  }

  void _syncMotion() {
    if (!mounted) return;
    final shouldAnimate = widget.enabled &&
        PocketLinkMotion.enabled(context) &&
        TickerMode.of(context);
    if (shouldAnimate && !_clock.isAnimating) {
      _clock.repeat();
    } else if (!shouldAnimate && _clock.isAnimating) {
      _clock
        ..stop()
        ..value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant MochyCoverWarp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.strength != widget.strength) {
      _syncMotion();
    }
  }

  @override
  void dispose() {
    AppSettings.instance.removeListener(_syncMotion);
    _clock.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader == null ||
        !widget.enabled ||
        !PocketLinkMotion.enabled(context)) {
      return widget.child;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (!size.width.isFinite ||
            !size.height.isFinite ||
            size.isEmpty) {
          return widget.child;
        }

        return AnimatedBuilder(
          animation: _clock,
          child: widget.child,
          builder: (context, child) {
            shader.setFloat(0, size.width);
            shader.setFloat(1, size.height);
            shader.setFloat(2, _clock.value * 2 * math.pi);
            shader.setFloat(3, widget.strength.clamp(0.0, 0.04).toDouble());
            return ImageFiltered(
              imageFilter: ui.ImageFilter.shader(shader),
              child: child!,
            );
          },
        );
      },
    );
  }
}
