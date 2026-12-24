import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../core/theme/pocketlink_design_tokens.dart';
import '../home/navigation_dock.dart';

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
          SizedBox(
            height: 148,
            child: PageView.builder(
              controller: _pages,
              itemCount: _styles.length,
              onPageChanged: (index) => widget.onSelected(_styles[index]),
              itemBuilder: (context, index) {
                final style = _styles[index];
                final selected = style == widget.selected;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    widget.onSelected(style);
                    _pages.animateToPage(index, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                    padding: const EdgeInsets.all(13),
                    decoration: BoxDecoration(
                      color: PocketLinkDesignTokens.settingsIsland,
                      borderRadius: BorderRadius.circular(PocketLinkDesignTokens.settingsIslandRadius),
                      border: Border.all(
                        color: selected ? Colors.white : PocketLinkDesignTokens.settingsInactiveBorder,
                        width: selected ? PocketLinkDesignTokens.settingsActiveBorderWidth : 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Text('Lyrics animation', style: TextStyle(fontSize: 11, color: Colors.white60)),
                              const SizedBox(height: 7),
                              Text(_styleTitle(style), style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: Colors.white)),
                              const SizedBox(height: 8),
                              Text(selected ? 'Selected style' : 'Tap to use', style: const TextStyle(fontSize: 10, color: Colors.white54)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 6,
                          child: Container(
                            height: 112,
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 10),
                            decoration: BoxDecoration(
                              color: PocketLinkDesignTokens.settingsPreviewWell,
                              borderRadius: BorderRadius.circular(PocketLinkDesignTokens.settingsPreviewRadius),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('I keep the lights on', maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white.withValues(alpha: style == 'plain' ? 0.8 : 1))),
                                const SizedBox(height: 7),
                                Text('until you find your way', maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: style == 'boring' ? 0.42 : 0.7))),
                                const SizedBox(height: 7),
                                Text('home again', style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: style == 'legacy' ? 0.45 : 0.28))),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 5, left: 4),
            child: Text('Swipe, then tap one to use it', style: TextStyle(fontSize: 10, color: Colors.white54)),
          ),
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final style in _styles)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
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
    initialPage: _styles.indexOf(widget.selected).clamp(0, _styles.length - 1).toInt(),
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
            height: 158,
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


class MochyGesturePreview extends StatelessWidget {
  const MochyGesturePreview({
    required this.leftAction,
    required this.rightAction,
    this.enabled = true,
    super.key,
  });

  final String leftAction;
  final String rightAction;
  final bool enabled;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: Align(
          alignment: Alignment.center,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Container(
              width: double.infinity,
              height: 84,
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E22),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white.withValues(alpha: .07)),
              ),
              clipBehavior: Clip.hardEdge,
              child: _MochyVisibleTicker(
                duration: const Duration(milliseconds: 2400),
                active: enabled,
                builder: (context, controller) {
                  final offset = _gesturePreviewOffset(controller.value);
                  final showingNext = offset < -5;
                  final showingPrevious = offset > 5;
                  return Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.hardEdge,
                    children: [
                      if (showingPrevious && rightAction != 'none')
                        Positioned(
                          left: 2,
                          child: _GestureActionPill(
                            label: rightAction == 'next' ? 'Next' : 'Previous',
                            color: rightAction == 'next'
                                ? const Color(0xFFB68CFF)
                                : const Color(0xFF70D7A1),
                          ),
                        ),
                      if (showingNext && leftAction != 'none')
                        Positioned(
                          right: 2,
                          child: _GestureActionPill(
                            label: leftAction == 'next' ? 'Next' : 'Previous',
                            color: leftAction == 'next'
                                ? const Color(0xFFB68CFF)
                                : const Color(0xFF70D7A1),
                          ),
                        ),
                      Transform.translate(
                        offset: Offset(offset, 0),
                        child: SizedBox(
                          width: 72,
                          height: 80,
                          child: FloatingNavigationDock(
                            order: const ['browse'],
                            visibleItems: const {'browse'},
                            selectedIndex: -1,
                            onSelect: (_) {},
                            onBrowsePressed: () {},
                            preview: true,
                            showNavigationTabs: false,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );

  static double _gesturePreviewOffset(double phase) {
    double segment(double start, double end, double from, double to) {
      final t = ((phase - start) / (end - start)).clamp(0.0, 1.0).toDouble();
      return from + (to - from) * Curves.easeInOutCubic.transform(t);
    }

    if (phase < .18) return 0;
    if (phase < .38) return segment(.18, .38, 0, -46);
    if (phase < .52) return -46;
    if (phase < .72) return segment(.52, .72, -46, 46);
    if (phase < .86) return 46;
    return segment(.86, 1, 46, 0);
  }
}

class _GestureActionPill extends StatelessWidget {
  const _GestureActionPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: color.withValues(alpha: .18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: .65)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          child: Text(
            label,
            style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w700),
          ),
        ),
      );
}

typedef _VisiblePreviewBuilder = Widget Function(BuildContext context, AnimationController controller);

/// Runs looping preview motion only while its own render box intersects the
/// nearest scroll viewport and the app is in the foreground.
class _MochyVisibleTicker extends StatefulWidget {
  const _MochyVisibleTicker({
    required this.duration,
    required this.builder,
    this.active = true,
    this.reverse = false,
  });

  final Duration duration;
  final _VisiblePreviewBuilder builder;
  final bool active;
  final bool reverse;

  @override
  State<_MochyVisibleTicker> createState() => _MochyVisibleTickerState();
}

class _MochyVisibleTickerState extends State<_MochyVisibleTicker>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(vsync: this, duration: widget.duration);
  final GlobalKey _previewKey = GlobalKey();
  ScrollPosition? _scrollPosition;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  bool _visible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _attachAndCheck());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachAndCheck();
  }

  @override
  void didUpdateWidget(covariant _MochyVisibleTicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) _controller.duration = widget.duration;
    if (oldWidget.active != widget.active || oldWidget.reverse != widget.reverse) _updateTicker();
  }

  void _attachAndCheck() {
    if (!mounted) return;
    final nextPosition = Scrollable.maybeOf(context)?.position;
    if (nextPosition != _scrollPosition) {
      _scrollPosition?.removeListener(_scheduleCheck);
      _scrollPosition = nextPosition;
      _scrollPosition?.addListener(_scheduleCheck);
    }
    _checkVisibility();
  }

  void _scheduleCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkVisibility());
  }

  void _checkVisibility() {
    if (!mounted) return;
    final preview = _previewKey.currentContext?.findRenderObject();
    final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (preview is RenderBox && viewport is RenderBox) {
      final previewRect = preview.localToGlobal(Offset.zero) & preview.size;
      final viewportRect = viewport.localToGlobal(Offset.zero) & viewport.size;
      _visible = previewRect.overlaps(viewportRect);
    } else {
      _visible = true;
    }
    _updateTicker();
  }

  void _updateTicker() {
    if (!mounted) return;
    final shouldRun = widget.active &&
        _visible &&
        _lifecycleState == AppLifecycleState.resumed &&
        TickerMode.of(context);
    if (shouldRun && !_controller.isAnimating) {
      _controller.repeat(reverse: widget.reverse);
    } else if (!shouldRun && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    _updateTicker();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollPosition?.removeListener(_scheduleCheck);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        key: _previewKey,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => widget.builder(context, _controller),
        ),
      );
}

class MochyElementBlurDot extends StatelessWidget {
  const MochyElementBlurDot({required this.strength, super.key});
  final double strength;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: PocketLinkDesignTokens.settingsPreviewWell,
          borderRadius: BorderRadius.circular(PocketLinkDesignTokens.settingsPreviewRadius),
        ),
        child: RepaintBoundary(
          child: _MochyVisibleTicker(
            duration: const Duration(milliseconds: 1600),
            active: strength > 0,
            reverse: true,
            builder: (context, controller) {
              final blur = strength.clamp(0.0, 4.0) * (1 - controller.value) * 2;
              return Center(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                  child: Container(width: 24, height: 24, decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
                ),
              );
            },
          ),
        ),
      );
}

class MochyAnimationRail extends StatelessWidget {
  const MochyAnimationRail({required this.speed, required this.enabled, super.key});
  final double speed;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: PocketLinkDesignTokens.settingsPreviewWell,
          borderRadius: BorderRadius.circular(PocketLinkDesignTokens.settingsPreviewRadius),
        ),
        child: RepaintBoundary(
          child: _MochyVisibleTicker(
            duration: Duration(milliseconds: (1500 / speed.clamp(0.5, 2.0)).round()),
            active: enabled,
            reverse: true,
            builder: (context, controller) => LayoutBuilder(
              builder: (context, constraints) {
                final progress = enabled ? Curves.easeInOut.transform(controller.value) : 0.5;
                return Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    Positioned(left: 12, right: 12, child: Container(height: 1, color: Colors.white24)),
                    Positioned(
                      left: 12 + (constraints.maxWidth - 36).clamp(0.0, double.infinity).toDouble() * progress,
                      child: Container(width: 13, height: 13, decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
}


/// Shared live-preview surface used by the visual Settings customisation cards.
class MochyCustomisationIsland extends StatelessWidget {
  const MochyCustomisationIsland({
    required this.title,
    this.subtitle,
    this.readout,
    this.height = 148,
    required this.preview,
    this.controls,
    this.onReset,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? readout;
  final double height;
  final Widget preview;
  final Widget? controls;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF1E2025),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.white)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 3),
                        Text(subtitle!, style: const TextStyle(fontSize: 11, color: Colors.white60)),
                      ],
                    ],
                  ),
                ),
                if (readout != null)
                  Text(readout!, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white70)),
                if (onReset != null)
                  IconButton(
                    tooltip: 'Reset',
                    visualDensity: VisualDensity.compact,
                    onPressed: onReset,
                    icon: const Icon(Icons.refresh_rounded, size: 18, color: Colors.white60),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(height: height, width: double.infinity, child: ClipRRect(borderRadius: BorderRadius.circular(14), child: preview)),
            if (controls != null) ...[
              const SizedBox(height: 10),
              controls!,
            ],
          ],
        ),
      );
}

/// Compact paired value/slider control for Settings previews.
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
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF1E2025),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white))),
              Text(valueLabel, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white70)),
            ],
          ),
          Slider(
            value: safeValue,
            min: min,
            max: max,
            divisions: divisions > 0 ? divisions : null,
            onChanged: enabled ? onChanged : null,
            onChangeEnd: enabled ? onChangeEnd : null,
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(startLabel, style: const TextStyle(fontSize: 10, color: Colors.white54)),
              Text(endLabel, style: const TextStyle(fontSize: 10, color: Colors.white54)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Preview of the actual corner-radius setting, without a duplicate slider.
class MochyCoverCornerGuide extends StatelessWidget {
  const MochyCoverCornerGuide({required this.radius, super.key});
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
        color: const Color(0xFF111216),
        alignment: Alignment.center,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 86,
              height: 86,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFB56B9B), Color(0xFF5B78B8), Color(0xFFDBA46C)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(radius.clamp(0.0, 45.0).toDouble()),
              ),
              child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 32),
            ),
            const SizedBox(width: 18),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Album artwork', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                const SizedBox(height: 5),
                Text('${radius.round()} dp corner radius', style: const TextStyle(color: Colors.white60, fontSize: 11)),
              ],
            ),
          ],
        ),
      );
}

/// Live surface preview driven by the current blur and glass settings.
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
    final blur = blurEnabled ? blurStrength.clamp(0.0, 32.0).toDouble() : 0.0;
    final glass = glassEnabled ? glassStrength.clamp(0.0, 32.0).toDouble() : 0.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF263B55), Color(0xFF674A70), Color(0xFFB47B68)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
        ),
        Positioned(
          left: 18,
          top: 18,
          child: Container(width: 54, height: 54, decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle)),
        ),
        Positioned(
          right: 22,
          bottom: 16,
          child: Container(width: 82, height: 82, decoration: const BoxDecoration(color: Colors.white24, shape: BoxShape.circle)),
        ),
        Center(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: Container(
              width: 220,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: glassEnabled ? 0.12 + (glass / 32 * 0.22) : 0.12),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white.withValues(alpha: 0.24)),
              ),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('PocketLink', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  SizedBox(height: 5),
                  Text('Preview surface', style: TextStyle(color: Colors.white70, fontSize: 11)),
                  SizedBox(height: 12),
                  LinearProgressIndicator(value: 0.62, minHeight: 3),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
