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
    final progressiveSigma = blurEnabled
        ? blurStrength.clamp(0.0, 50.0).toDouble()
        : 0.0;
    final glassSigma = glassEnabled
        ? glassStrength.clamp(0.0, 50.0).toDouble()
        : 0.0;
    final rimStrength = (glassSigma / 50).clamp(0.0, 1.0);
    final playerSurface = Container(
      margin: const EdgeInsets.all(12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: glassEnabled ? 0.38 : 0.78),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.12 + rimStrength * 0.22),
          width: 0.8 + rimStrength * 0.5,
        ),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.08 + rimStrength * 0.08),
            Colors.white.withValues(alpha: 0.015),
          ],
        ),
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
    );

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
          // High-frequency shapes make the difference between clear and
          // frosted material visible; a smooth gradient alone hides blur.
          Positioned(
            left: -18,
            top: -28,
            child: Container(
              width: 112,
              height: 112,
              decoration: const BoxDecoration(
                color: Color(0xFFFFD166),
                shape: BoxShape.circle,
              ),
            ),
          ),
          Positioned(
            right: -12,
            top: 8,
            child: Container(
              width: 94,
              height: 72,
              decoration: BoxDecoration(
                color: const Color(0xFF16D6C5),
                borderRadius: BorderRadius.circular(22),
              ),
            ),
          ),
          Positioned(
            left: 34,
            bottom: -24,
            child: Transform.rotate(
              angle: -0.24,
              child: Container(
                width: 128,
                height: 84,
                decoration: BoxDecoration(
                  color: const Color(0xFFEF476F),
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
            ),
          ),
          Positioned(
            right: 24,
            bottom: 8,
            child: Container(
              width: 54,
              height: 54,
              decoration: const BoxDecoration(
                color: Color(0xFF073B4C),
                shape: BoxShape.circle,
              ),
            ),
          ),
          if (progressiveSigma > 0)
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: progressiveSigma,
                  sigmaY: progressiveSigma,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: glassSigma > 0
                  ? BackdropFilter(
                      filter: ImageFilter.blur(
                        sigmaX: glassSigma,
                        sigmaY: glassSigma,
                      ),
                      child: playerSurface,
                    )
                  : playerSurface,
            ),
          ),
          Positioned(
            right: 8,
            bottom: 6,
            child: Text(
              'Blur ${progressiveSigma.round()} · Glass ${glassSigma.round()}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
