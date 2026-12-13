import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../settings/app_settings.dart';
import '../theme/glass_theme.dart';

enum GlassTier { subtle, standard, elevated, active }

/// Shared policy for every live smoked-glass backdrop.
/// Keep feature-specific image/lyrics blur separate from this surface policy.
bool shouldUseGlassBlur(
  BuildContext context, {
  GlassTier tier = GlassTier.standard,
  bool enableBlur = true,
  double expandProgress = 1.0,
}) {
  final settings = AppSettings.instance;
  final glass = GlassTheme.of(context);
  final qualityAllowsTier =
      settings.glassBlurQuality == 'high' || tier != GlassTier.subtle;
  return enableBlur &&
      settings.useLiquidGlass &&
      settings.glassElementBlurEnabled &&
      qualityAllowsTier &&
      glass.blurEnabled &&
      settings.glassBlurStrength > 0 &&
      glass.blurSigma > 0 &&
      expandProgress.isFinite &&
      !(expandProgress > 0 && expandProgress < 1);
}

/// The shared smoked-glass surface. Blur is opt-in per surface and is always
/// removed when disabled or set to zero in Appearance settings.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    required this.child,
    this.tier = GlassTier.standard,
    this.radius,
    this.enableBlur = true,
    this.intensity = 1.0,
    this.fillOpacity,
    this.expandProgress = 1.0,
    this.clipBehavior = Clip.antiAlias,
    super.key,
  });

  final Widget child;
  final GlassTier tier;
  final BorderRadius? radius;
  final bool enableBlur;
  final double intensity;
  final double? fillOpacity;
  final double expandProgress;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: AppSettings.instance,
      builder: (context, _) {
        final glass = GlassTheme.of(context);
        final settings = AppSettings.instance;
        final scale = glass.cornerRadiusScale.clamp(0.75, 1.25);
        final baseRadius = switch (tier) {
          GlassTier.subtle => glass.subtleRadius,
          GlassTier.standard => glass.standardRadius,
          GlassTier.elevated => glass.elevatedRadius,
          GlassTier.active => glass.activeRadius,
        };
        final suppliedRadius = radius?.resolve(Directionality.of(context));
        final effectiveRadius = suppliedRadius == null
            ? BorderRadius.circular(baseRadius * scale)
            : BorderRadius.only(
                topLeft: suppliedRadius.topLeft * scale,
                topRight: suppliedRadius.topRight * scale,
                bottomLeft: suppliedRadius.bottomLeft * scale,
                bottomRight: suppliedRadius.bottomRight * scale,
              );
        final fill = switch (tier) {
          GlassTier.subtle => glass.subtleFill,
          GlassTier.standard => glass.standardFill,
          GlassTier.elevated => glass.elevatedFill,
          GlassTier.active => glass.activeFill,
        };
        final useBlur = shouldUseGlassBlur(
          context,
          tier: tier,
          enableBlur: enableBlur,
          expandProgress: expandProgress,
        );
        final effectiveAlpha = (fillOpacity ?? fill.a) * intensity.clamp(0.0, 1.0);
        final content = DecoratedBox(
          decoration: BoxDecoration(
            color: fill.withValues(alpha: effectiveAlpha),
            borderRadius: effectiveRadius,
            border: Border.all(color: glass.rim, width: 0.8),
          ),
          child: child,
        );
        final filtered = useBlur
            ? BackdropFilter(
                filter: ui.ImageFilter.blur(
                  sigmaX: settings.glassBlurStrength,
                  sigmaY: settings.glassBlurStrength,
                  tileMode: ui.TileMode.clamp,
                ),
                child: content,
              )
            : content;
        return ClipRRect(
          borderRadius: effectiveRadius,
          clipBehavior: clipBehavior,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              filtered,
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: effectiveRadius,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0, 0.12, 0.5],
                        colors: [
                          glass.topHighlight,
                          Colors.transparent,
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Standard bottom-sheet content surface. Set enableBlur=false when nested
/// over another live blurred surface to avoid stacking BackdropFilters.
class GlassSheet extends StatelessWidget {
  const GlassSheet({
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.enableBlur = true,
    this.fillOpacity,
    this.centered = false,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool enableBlur;
  final double? fillOpacity;
  final bool centered;

  @override
  Widget build(BuildContext context) => GlassSurface(
    tier: GlassTier.elevated,
    enableBlur: enableBlur,
    fillOpacity: fillOpacity,
    radius: centered
        ? BorderRadius.circular(28)
        : const BorderRadius.vertical(top: Radius.circular(28)),
    child: Padding(padding: padding, child: child),
  );
}

/// Dialog surface using the same material and geometry as sheets.
class GlassDialog extends StatelessWidget {
  const GlassDialog({
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.fillOpacity,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double? fillOpacity;

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
    child: GlassSurface(
      tier: GlassTier.elevated,
      fillOpacity: fillOpacity,
      child: Padding(padding: padding, child: child),
    ),
  );
}

/// Compact pill primitive for metadata and action labels.
class GlassPill extends StatelessWidget {
  const GlassPill({
    required this.child,
    this.active = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    super.key,
  });

  final Widget child;
  final bool active;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => GlassSurface(
    tier: active ? GlassTier.active : GlassTier.subtle,
    enableBlur: false,
    radius: BorderRadius.circular(999),
    child: Padding(padding: padding, child: child),
  );
}

/// Header material. Content imagery should remain outside this surface.
class GlassHeader extends StatelessWidget {
  const GlassHeader({
    required this.child,
    this.height,
    this.enableBlur = true,
    super.key,
  });

  final Widget child;
  final double? height;
  final bool enableBlur;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: GlassSurface(
      tier: GlassTier.standard,
      enableBlur: enableBlur,
      radius: BorderRadius.zero,
      child: child,
    ),
  );
}
