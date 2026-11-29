import 'dart:ui' show ImageFilter;\n\nimport 'package:flutter/material.dart';

/// Small, real Flutter previews driven by the same values as PocketLink settings.
class MochyCoverRadiusPreview extends StatelessWidget {
  const MochyCoverRadiusPreview({required this.radius, super.key});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final value = radius.clamp(0.0, 45.0);
    return _PreviewWell(
      title: 'Live corner preview',
      subtitle: 'The artwork corner updates with the slider',
      child: Row(
        children: [
          Container(
            width: 82,
            height: 82,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFB56B9B), Color(0xFF5B78B8), Color(0xFFDBA46C)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(value),
            ),
            child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 34),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${value.round()} dp', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Artwork shape', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white60)),
                const SizedBox(height: 9),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: value / 45,
                    minHeight: 4,
                    backgroundColor: Colors.white12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class MochyBlurPreview extends StatelessWidget {
  const MochyBlurPreview({required this.strength, required this.enabled, super.key});

  final double strength;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final sigma = enabled ? strength.clamp(0.0, 32.0) / 3.2 : 0.0;
    return _PreviewWell(
      title: 'Live blur preview',
      subtitle: 'Shows the selected blur strength',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          height: 104,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xFFCE779C), Color(0xFF657BC0), Color(0xFFDAA36B)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
              ),
              ImageFiltered(
                imageFilter: ColorFilter.mode(Colors.transparent, BlendMode.srcOver).toImageFilter(sigma),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Container(width: 54, height: 54, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(12))),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(height: 9, width: 112, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8))),
                            const SizedBox(height: 8),
                            Container(height: 6, width: 76, decoration: BoxDecoration(color: Colors.white70, borderRadius: BorderRadius.circular(8))),
                          ],
                        ),
                      ),
                      const Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 30),
                    ],
                  ),
                ),
              ),
              Positioned(
                right: 9,
                bottom: 8,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    child: Text(enabled ? '${strength.round()} blur' : 'Blur off', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MochyAnimationSpeedPreview extends StatefulWidget {
  const MochyAnimationSpeedPreview({required this.speed, required this.enabled, super.key});

  final double speed;
  final bool enabled;

  @override
  State<MochyAnimationSpeedPreview> createState() => _MochyAnimationSpeedPreviewState();
}

class _MochyAnimationSpeedPreviewState extends State<MochyAnimationSpeedPreview> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _duration)..repeat(reverse: true);
  }

  Duration get _duration => Duration(milliseconds: (1500 / widget.speed.clamp(0.5, 2.0)).round());

  @override
  void didUpdateWidget(covariant MochyAnimationSpeedPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speed != widget.speed || oldWidget.enabled != widget.enabled) {
      _controller.duration = _duration;
      if (widget.enabled) {
        if (!_controller.isAnimating) _controller.repeat(reverse: true);
      } else {
        _controller.stop();
        _controller.value = 0.5;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PreviewWell(
        title: 'Animation speed preview',
        subtitle: widget.enabled ? 'Motion follows your selected speed' : 'Animations are disabled',
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final progress = widget.enabled ? Curves.easeInOut.transform(_controller.value) : 0.5;
            return SizedBox(
              height: 44,
              child: LayoutBuilder(
                builder: (context, constraints) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    Container(height: 2, width: constraints.maxWidth, color: Colors.white24),
                    Positioned(
                      left: (constraints.maxWidth - 18) * progress,
                      child: Container(width: 18, height: 18, decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: Text(widget.enabled ? '${widget.speed.toStringAsFixed(1)}×' : 'Off', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
}

class _PreviewWell extends StatelessWidget {
  const _PreviewWell({required this.title, required this.subtitle, required this.child});

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF1E1E22),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 3),
            Text(subtitle, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white60)),
            const SizedBox(height: 13),
            child,
          ],
        ),
      );
}

extension on ColorFilter {
  ImageFilter toImageFilter(double sigma) => ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
}
