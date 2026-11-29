import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Small, real Flutter previews driven by the same values as PocketLink settings.
class MochyCoverRadiusPreview extends StatelessWidget {
  const MochyCoverRadiusPreview({required this.radius, super.key});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final value = radius.clamp(0.0, 45.0).toDouble();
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
    final sigma = enabled ? strength.clamp(0.0, 32.0).toDouble() / 3.2 : 0.0;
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
                imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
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


class MochyLyricsStyleCarousel extends StatefulWidget {
  const MochyLyricsStyleCarousel({required this.selected, required this.onSelected, super.key});

  final String selected;
  final ValueChanged<String> onSelected;

  @override
  State<MochyLyricsStyleCarousel> createState() => _MochyLyricsStyleCarouselState();
}

class _MochyLyricsStyleCarouselState extends State<MochyLyricsStyleCarousel> {
  static const _styles = ['motion', 'legacy', 'plain', 'boring'];
  late final PageController _pages = PageController(
    initialPage: _styles.indexOf(widget.selected).clamp(0, _styles.length - 1).toInt(),
    viewportFraction: 0.88,
  );

  @override
  void didUpdateWidget(covariant MochyLyricsStyleCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      final index = _styles.indexOf(widget.selected);
      if (index >= 0 && _pages.hasClients && (_pages.page?.round() != index)) {
        _pages.animateToPage(index, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
      }
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 4, top: 10, bottom: 8),
            child: Text('Lyrics animation style', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          SizedBox(
            height: 178,
            child: PageView.builder(
              controller: _pages,
              itemCount: _styles.length,
              onPageChanged: (index) => widget.onSelected(_styles[index]),
              itemBuilder: (context, index) {
                final style = _styles[index];
                final selected = style == widget.selected;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161618),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: selected ? Colors.white : const Color(0xFF343438), width: selected ? 1.5 : 1),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(_styleTitle(style), style: const TextStyle(fontWeight: FontWeight.w700))),
                          if (selected) const Icon(Icons.check_circle_rounded, size: 18, color: Colors.white),
                        ],
                      ),
                      const Spacer(),
                      Text('I keep the lights on', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white.withValues(alpha: style == 'plain' ? 0.85 : 1))),
                      const SizedBox(height: 7),
                      Text('until you find your way home', style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: style == 'boring' ? 0.5 : 0.68))),
                      const SizedBox(height: 12),
                      Text('Swipe to preview · tap or swipe to select', style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: 0.48))),
                    ],
                  ),
                );
              },
            ),
          ),
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final style in _styles)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: widget.selected == style ? 18 : 5,
                    height: 5,
                    decoration: BoxDecoration(color: widget.selected == style ? Colors.white : Colors.white30, borderRadius: BorderRadius.circular(5)),
                  ),
              ],
            ),
          ),
        ],
      );

  String _styleTitle(String style) => switch (style) {
        'motion' => 'Motion',
        'legacy' => 'Legacy',
        'plain' => 'Plain',
        _ => 'Boring',
      };
}

class MochyPlayerStyleCarousel extends StatefulWidget {
  const MochyPlayerStyleCarousel({required this.selected, required this.onSelected, super.key});

  final String selected;
  final ValueChanged<String> onSelected;

  @override
  State<MochyPlayerStyleCarousel> createState() => _MochyPlayerStyleCarouselState();
}

class _MochyPlayerStyleCarouselState extends State<MochyPlayerStyleCarousel> {
  static const _styles = ['pocketlink', 'poster', 'lyrics'];
  late final PageController _pages = PageController(
    initialPage: _styles.indexOf(widget.selected).clamp(0, _styles.length - 1),
    viewportFraction: 0.88,
  );

  @override
  void didUpdateWidget(covariant MochyPlayerStyleCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      final index = _styles.indexOf(widget.selected);
      if (index >= 0 && _pages.hasClients && (_pages.page?.round() != index)) {
        _pages.animateToPage(index, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
      }
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 4, top: 8, bottom: 8),
            child: Text('Swipe to preview player styles', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          SizedBox(
            height: 194,
            child: PageView.builder(
              controller: _pages,
              itemCount: _styles.length,
              onPageChanged: (index) => widget.onSelected(_styles[index]),
              itemBuilder: (context, index) {
                final style = _styles[index];
                final selected = style == widget.selected;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  margin: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161618),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: selected ? Colors.white : const Color(0xFF343438), width: selected ? 1.5 : 1),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(_playerTitle(style), style: const TextStyle(fontWeight: FontWeight.w700))),
                          if (selected) const Icon(Icons.check_circle_rounded, size: 18, color: Colors.white),
                        ],
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Container(
                            width: style == 'poster' ? 88 : 58,
                            height: style == 'poster' ? 88 : 58,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(colors: [Color(0xFFB56B9B), Color(0xFF5B78B8)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                              shape: style == 'poster' ? BoxShape.circle : BoxShape.rectangle,
                              borderRadius: style == 'poster' ? null : BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 28),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('PocketLink preview', style: TextStyle(fontWeight: FontWeight.w700, fontSize: style == 'poster' ? 16 : 14)),
                                const SizedBox(height: 5),
                                const Text('Now Playing', style: TextStyle(color: Colors.white60, fontSize: 12)),
                                const SizedBox(height: 10),
                                ClipRRect(borderRadius: BorderRadius.circular(4), child: const LinearProgressIndicator(value: 0.62, minHeight: 3)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Text('Selects the existing PocketLink player layout', style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: 0.48))),
                    ],
                  ),
                );
              },
            ),
          ),
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final style in _styles)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: widget.selected == style ? 18 : 5,
                    height: 5,
                    decoration: BoxDecoration(color: widget.selected == style ? Colors.white : Colors.white30, borderRadius: BorderRadius.circular(5)),
                  ),
              ],
            ),
          ),
        ],
      );

  String _playerTitle(String style) => switch (style) {
        'poster' => 'Poster',
        'lyrics' => 'Lyrics',
        _ => 'PocketLink',
      };
}


class MochyGesturePreview extends StatefulWidget {
  const MochyGesturePreview({required this.leftAction, required this.rightAction, super.key});

  final String leftAction;
  final String rightAction;

  @override
  State<MochyGesturePreview> createState() => _MochyGesturePreviewState();
}

class _MochyGesturePreviewState extends State<MochyGesturePreview> {
  double _drag = 0;

  String _label(String value) => switch (value) {
        'next' => 'Next track',
        'previous' => 'Previous track',
        _ => 'No action',
      };

  @override
  Widget build(BuildContext context) => _PreviewWell(
        title: 'Swipe gesture preview',
        subtitle: 'Drag the track row to reveal your configured action',
        child: GestureDetector(
          onHorizontalDragUpdate: (details) => setState(() => _drag = (_drag + details.delta.dx).clamp(-100.0, 100.0).toDouble()),
          onHorizontalDragEnd: (_) => setState(() => _drag = 0),
          onHorizontalDragCancel: () => setState(() => _drag = 0),
          child: SizedBox(
            height: 62,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned(
                  left: 0,
                  child: Text(_label(widget.leftAction), style: const TextStyle(color: Color(0xFFB68CFF), fontSize: 11, fontWeight: FontWeight.w700)),
                ),
                Positioned(
                  right: 0,
                  child: Text(_label(widget.rightAction), style: const TextStyle(color: Color(0xFF70D7A1), fontSize: 11, fontWeight: FontWeight.w700)),
                ),
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 100),
                  curve: Curves.easeOut,
                  left: 38 + _drag,
                  right: 38 - _drag,
                  child: Container(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(color: const Color(0xFF303036), borderRadius: BorderRadius.circular(14)),
                    child: Row(
                      children: [
                        const Icon(Icons.music_note_rounded, color: Colors.white70, size: 20),
                        const SizedBox(width: 9),
                        const Expanded(child: Text('PocketLink track', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600))),
                        Icon(Icons.drag_handle_rounded, color: Colors.white.withValues(alpha: 0.55)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}


class MochyElementBlurPreview extends StatefulWidget {
  const MochyElementBlurPreview({required this.strength, super.key});

  final double strength;

  @override
  State<MochyElementBlurPreview> createState() => _MochyElementBlurPreviewState();
}

class _MochyElementBlurPreviewState extends State<MochyElementBlurPreview> with SingleTickerProviderStateMixin {
  late final AnimationController _focus;

  @override
  void initState() {
    super.initState();
    _focus = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))..repeat(reverse: true);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PreviewWell(
        title: 'Element blur preview',
        subtitle: 'A moving element shifts between focused and softened states',
        child: AnimatedBuilder(
          animation: _focus,
          builder: (context, _) {
            final sigma = widget.strength.clamp(0.0, 4.0).toDouble() * (1 - _focus.value);
            return SizedBox(
              height: 54,
              child: Center(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: sigma * 2, sigmaY: sigma * 2),
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                  ),
                ),
              ),
            );
          },
        ),
      );
}
