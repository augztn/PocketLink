import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../core/widgets/glass_primitives.dart';

/// Settings preview card shared by the Appearance and Customisation pages.
class MochyCustomisationIsland extends StatelessWidget {
  const MochyCustomisationIsland({
    required this.title,
    required this.preview,
    this.subtitle,
    this.readout,
    this.height,
    this.controls,
    this.onReset,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? readout;
  final double? height;
  final Widget preview;
  final Widget? controls;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassSurface(
        tier: GlassTier.standard,
        enableBlur: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                        if (subtitle != null) ...[
                          const SizedBox(height: 3),
                          Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: Colors.white60)),
                        ],
                      ],
                    ),
                  ),
                  if (readout != null)
                    Text(readout!, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
                  if (onReset != null)
                    IconButton(
                      tooltip: 'Reset $title',
                      visualDensity: VisualDensity.compact,
                      onPressed: onReset,
                      icon: const Icon(Icons.restart_alt_rounded, size: 19),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(height: height, width: double.infinity, child: preview),
              if (controls != null) ...[
                const SizedBox(height: 10),
                controls!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact paired slider card with live value and endpoint labels.
class MochyPairedSliderCard extends StatelessWidget {
  const MochyPairedSliderCard({
    required this.title,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.startLabel,
    required this.endLabel,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
    super.key,
  });

  final String title;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String startLabel;
  final String endLabel;
  final bool enabled;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final safeValue = value.clamp(min, max).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700))),
              Text(valueLabel, style: TextStyle(color: enabled ? null : Theme.of(context).disabledColor)),
            ],
          ),
          Slider(
            value: safeValue,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: enabled ? onChanged : null,
            onChangeEnd: enabled ? onChangeEnd : null,
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(startLabel, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.white60)),
              Text(endLabel, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.white60)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Artwork tile that demonstrates the selected cover corner radius.
class MochyCoverCornerGuide extends StatelessWidget {
  const MochyCoverCornerGuide({required this.radius, super.key});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final corner = radius.clamp(0.0, 45.0).toDouble();
    return Center(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFB56B9B), Color(0xFF5B78B8), Color(0xFFDBA46C)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(corner),
            ),
            child: const Icon(Icons.album_rounded, color: Colors.white, size: 34),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('${corner.round()} dp', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
              const Text('Album artwork', style: TextStyle(color: Colors.white60)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Mini player sample that previews blur and glass strength without changing
/// the actual player surface until the user saves the setting.
class MochyMiniScreenBlurPreview extends StatelessWidget {
  const MochyMiniScreenBlurPreview({
    required this.blurStrength,
    required this.glassStrength,
    required this.blurEnabled,
    required this.glassEnabled,
    super.key,
  });

  final double blurStrength;
  final double glassStrength;
  final bool blurEnabled;
  final bool glassEnabled;

  @override
  Widget build(BuildContext context) {
    final blur = blurEnabled ? blurStrength.clamp(0.0, 32.0).toDouble() / 3.2 : 0.0;
    final glass = glassEnabled ? glassStrength.clamp(0.0, 32.0).toDouble() / 4 : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFFB56B9B), Color(0xFF5B78B8), Color(0xFFDBA46C)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
          ),
          if (blur > 0)
            BackdropFilter(
              filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
              child: const SizedBox.expand(),
            ),
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: glass > 0
                  ? BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: glass, sigmaY: glass),
                      child: Container(
                  margin: const EdgeInsets.all(12),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: glassEnabled ? 0.34 : 0.68),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.music_note_rounded, color: Colors.white, size: 30),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('PocketLink preview', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                            SizedBox(height: 3),
                            Text('Now Playing', style: TextStyle(color: Colors.white70, fontSize: 12)),
                          ],
                        ),
                      ),
                      Icon(Icons.play_arrow_rounded, color: Colors.white),
                    ],
                      ),
                    )
                  : Container(
                      margin: const EdgeInsets.all(12),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.68),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.music_note_rounded, color: Colors.white, size: 30),
                          SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('PocketLink preview', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                                SizedBox(height: 3),
                                Text('Now Playing', style: TextStyle(color: Colors.white70, fontSize: 12)),
                              ],
                            ),
                          ),
                          Icon(Icons.play_arrow_rounded, color: Colors.white),
                        ],
                      ),
                    ),
            ),
          ),
          Positioned(
            right: 8,
            bottom: 6,
            child: Text(
              'Blur ${blurStrength.round()} · Glass ${glassStrength.round()}',
              style: const TextStyle(color: Colors.white, fontSize: 10, shadows: [Shadow(color: Colors.black87, blurRadius: 4)]),
            ),
          ),
        ],
      ),
    );
  }
}
