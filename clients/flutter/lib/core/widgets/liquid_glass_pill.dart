import 'package:material_ui/material_ui.dart';

import 'glass_primitives.dart';

/// Backwards-compatible facade for existing floating surfaces. New UI should
/// use GlassSurface directly so tier and geometry remain centralized.
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    required this.child,
    required this.radius,
    this.refractive = false,
    this.lightRefractive = false,
    this.intensity = 1.0,
    this.fillOpacity = 0.66,
    this.enableBlur = true,
    this.expandProgress = 1.0,
    super.key,
  });

  final Widget child;
  final BorderRadius radius;
  final bool refractive;
  final bool lightRefractive;
  final double intensity;
  final double fillOpacity;
  final bool enableBlur;
  final double expandProgress;

  @override
  Widget build(BuildContext context) => GlassSurface(
    tier: GlassTier.standard,
    radius: radius,
    intensity: intensity,
    fillOpacity: fillOpacity,
    enableBlur: enableBlur,
    expandProgress: expandProgress,
    child: child,
  );
}

/// Legacy alias retained while existing mini-player and overlay call sites
/// migrate to GlassSurface.
class SmokedGlassSurface extends StatelessWidget {
  const SmokedGlassSurface({
    required this.child,
    required this.radius,
    this.refractive = false,
    this.intensity = 1.0,
    this.fillOpacity = 0.66,
    this.enableBlur = true,
    this.expandProgress = 1.0,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final BorderRadius radius;
  final bool refractive;
  final double intensity;
  final double fillOpacity;
  final bool enableBlur;
  final double expandProgress;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return LiquidGlassSurface(
      child: child,
      radius: radius,
      refractive: refractive,
      intensity: intensity,
      fillOpacity: fillOpacity,
      enableBlur: enableBlur,
      expandProgress: expandProgress,
    );
  }
}

/// Backwards-compatible name retained for existing call sites.
class LiquidGlassPill extends StatelessWidget {
  const LiquidGlassPill({
    required this.child,
    required this.radius,
    this.refractive = false,
    this.intensity = 1.0,
    this.fillOpacity = 0.66,
    this.expandProgress = 1.0,
    super.key,
  });

  final Widget child;
  final BorderRadius radius;
  final bool refractive;
  final double intensity;
  final double fillOpacity;
  final double expandProgress;

  @override
  Widget build(BuildContext context) => LiquidGlassSurface(
    radius: radius,
    refractive: refractive,
    intensity: intensity,
    fillOpacity: fillOpacity,
    expandProgress: expandProgress,
    child: child,
  );
}
