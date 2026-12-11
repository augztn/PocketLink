import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Shared smoked-glass geometry and material values for the application.
@immutable
class GlassTheme extends ThemeExtension<GlassTheme> {
  const GlassTheme({
    this.cornerRadiusScale = 1,
    this.subtleRadius = 16,
    this.standardRadius = 20,
    this.elevatedRadius = 28,
    this.activeRadius = 20,
    this.subtleFill = const Color(0xB3101115),
    this.standardFill = const Color(0xD916171C),
    this.elevatedFill = const Color(0xE61C1E24),
    this.activeFill = const Color(0xD92D3450),
    this.rim = const Color(0x20FFFFFF),
    this.topHighlight = const Color(0x18FFFFFF),
    this.blurSigma = 20,
    this.blurEnabled = false,
  });

  final double cornerRadiusScale;
  final double subtleRadius;
  final double standardRadius;
  final double elevatedRadius;
  final double activeRadius;
  final Color subtleFill;
  final Color standardFill;
  final Color elevatedFill;
  final Color activeFill;
  final Color rim;
  final Color topHighlight;
  final double blurSigma;
  final bool blurEnabled;

  static GlassTheme fromSettings({
    required double cornerRadiusScale,
    required double blurSigma,
    required bool blurEnabled,
  }) => GlassTheme(
    cornerRadiusScale: cornerRadiusScale,
    blurSigma: blurSigma,
    blurEnabled: blurEnabled,
  );

  static GlassTheme of(BuildContext context) =>
      Theme.of(context).extension<GlassTheme>() ?? const GlassTheme();

  @override
  GlassTheme copyWith({
    double? cornerRadiusScale,
    double? subtleRadius,
    double? standardRadius,
    double? elevatedRadius,
    double? activeRadius,
    Color? subtleFill,
    Color? standardFill,
    Color? elevatedFill,
    Color? activeFill,
    Color? rim,
    Color? topHighlight,
    double? blurSigma,
    bool? blurEnabled,
  }) => GlassTheme(
    cornerRadiusScale: cornerRadiusScale ?? this.cornerRadiusScale,
    subtleRadius: subtleRadius ?? this.subtleRadius,
    standardRadius: standardRadius ?? this.standardRadius,
    elevatedRadius: elevatedRadius ?? this.elevatedRadius,
    activeRadius: activeRadius ?? this.activeRadius,
    subtleFill: subtleFill ?? this.subtleFill,
    standardFill: standardFill ?? this.standardFill,
    elevatedFill: elevatedFill ?? this.elevatedFill,
    activeFill: activeFill ?? this.activeFill,
    rim: rim ?? this.rim,
    topHighlight: topHighlight ?? this.topHighlight,
    blurSigma: blurSigma ?? this.blurSigma,
    blurEnabled: blurEnabled ?? this.blurEnabled,
  );

  @override
  GlassTheme lerp(ThemeExtension<GlassTheme>? other, double t) {
    if (other is! GlassTheme) return this;
    return GlassTheme(
      cornerRadiusScale: lerpDouble(cornerRadiusScale, other.cornerRadiusScale, t)!,
      subtleRadius: lerpDouble(subtleRadius, other.subtleRadius, t)!,
      standardRadius: lerpDouble(standardRadius, other.standardRadius, t)!,
      elevatedRadius: lerpDouble(elevatedRadius, other.elevatedRadius, t)!,
      activeRadius: lerpDouble(activeRadius, other.activeRadius, t)!,
      subtleFill: Color.lerp(subtleFill, other.subtleFill, t)!,
      standardFill: Color.lerp(standardFill, other.standardFill, t)!,
      elevatedFill: Color.lerp(elevatedFill, other.elevatedFill, t)!,
      activeFill: Color.lerp(activeFill, other.activeFill, t)!,
      rim: Color.lerp(rim, other.rim, t)!,
      topHighlight: Color.lerp(topHighlight, other.topHighlight, t)!,
      blurSigma: lerpDouble(blurSigma, other.blurSigma, t)!,
      blurEnabled: t < 0.5 ? blurEnabled : other.blurEnabled,
    );
  }
}
