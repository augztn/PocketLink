import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'discover_models.dart';
import 'discover_thumbnail_cache.dart';

enum DiscoverHeroSlideKind { speedDial, gacha, editorial, artist, nowPlaying }

class DiscoverHeroSlideData {
  const DiscoverHeroSlideData({
    required this.kind,
    this.track,
    this.queue = const [],
    this.label = '',
    this.title = '',
    this.ctaLabel = 'Play',
    this.artistItem,
    this.artistItems = const [],
  });

  final DiscoverHeroSlideKind kind;
  final DiscoverTrack? track;
  final List<DiscoverTrack> queue;
  final String label;
  final String title;
  final String ctaLabel;
  final DiscoverHomeItem? artistItem;
  final List<DiscoverHomeItem> artistItems;
}

Widget _heroArtwork(DiscoverTrack track, {double radius = 16, BoxFit fit = BoxFit.cover}) {
  final url = track.thumbnailUrl.trim();
  return ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: url.isEmpty
        ? const ColoredBox(
            color: Color(0xFF25262B),
            child: Center(child: Icon(Icons.music_note_rounded, color: Colors.white54)),
          )
        : DiscoverThumbnail(
            url: DiscoverThumbnailCache.urlForSize(url, 640),
            cacheWidth: 640,
            fit: fit,
            fallback: const ColoredBox(color: Color(0xFF25262B)),
            errorFallback: const ColoredBox(
              color: Color(0xFF25262B),
              child: Center(child: Icon(Icons.music_note_rounded, color: Colors.white54)),
            ),
          ),
  );
}

class DiscoverHeroEditorialSlide extends StatelessWidget {
  const DiscoverHeroEditorialSlide({
    required this.track,
    required this.label,
    required this.title,
    required this.ctaLabel,
    required this.onTap,
    super.key,
  });

  final DiscoverTrack track;
  final String label;
  final String title;
  final String ctaLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF000000),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _heroArtwork(track, radius: 0),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xA6000000),
                  Color(0x12000000),
                  Color(0x26000000),
                  Color(0xFF000000),
                ],
                stops: [0, .28, .58, 1],
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 42,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: Colors.white.withValues(alpha: .72),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.05,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontSize: 24,
                    height: 1.04,
                    letterSpacing: -.55,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 14),
                _HeroPill(label: ctaLabel, icon: ctaLabel.toLowerCase().contains('pause')
                    ? Icons.pause_rounded
                    : ctaLabel.toLowerCase().contains('view')
                        ? Icons.arrow_forward_rounded
                        : Icons.play_arrow_rounded, onTap: onTap),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class DiscoverHeroSpeedDialSlide extends StatelessWidget {
  const DiscoverHeroSpeedDialSlide({
    required this.tracks,
    required this.onSummon,
    super.key,
  });

  final List<DiscoverTrack> tracks;
  final VoidCallback onSummon;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF08090C),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRect(
            child: RepaintBoundary(
              child: Transform.scale(
                scale: 1.28,
                child: Transform.rotate(
                  angle: -.24,
                  child: GridView.builder(
                padding: const EdgeInsets.all(8),
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 9,
                  mainAxisSpacing: 9,
                ),
                itemCount: math.max(15, tracks.length * 3).toInt(),
                itemBuilder: (context, index) {
                  final track = tracks[index % tracks.length];
                  return _heroArtwork(track, radius: 16);
                  },
                  ),
                ),
              ),
            ),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.topRight,
                radius: 1.2,
                colors: [Color(0x30000000), Color(0xB8000000), Color(0xFF000000)],
                stops: [0, .58, 1],
              ),
            ),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x45000000), Color(0x18000000), Color(0xFF000000)],
                stops: [0, .38, 1],
              ),
            ),
          ),
          Positioned(
            right: 16,
            top: 185,
            child: IgnorePointer(
              child: Text(
                '››',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: .28),
                  fontSize: 28,
                  fontWeight: FontWeight.w300,
                  letterSpacing: -5,
                ),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 42,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'YOUR MUSIC, ONE TAP AWAY',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: Colors.white.withValues(alpha: .72),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.05,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Summon speed dial',
                  maxLines: 2,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontSize: 26,
                    height: 1.04,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -.6,
                  ),
                ),
                const SizedBox(height: 14),
                _HeroPill(label: 'Summon', icon: Icons.arrow_forward_rounded, onTap: onSummon),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class DiscoverHeroGachaSlide extends StatefulWidget {
  const DiscoverHeroGachaSlide({
    required this.tracks,
    required this.onPlay,
    required this.onRollingChanged,
    super.key,
  });

  final List<DiscoverTrack> tracks;
  final Future<void> Function(DiscoverTrack track) onPlay;
  final ValueChanged<bool> onRollingChanged;

  @override
  State<DiscoverHeroGachaSlide> createState() => _DiscoverHeroGachaSlideState();
}

class _DiscoverHeroGachaSlideState extends State<DiscoverHeroGachaSlide> {
  late final FixedExtentScrollController _wheelController;
  final math.Random _random = math.Random();
  int _wheelIndex = 0;
  bool _rolling = false;
  DiscoverTrack? _landed;
  List<DiscoverTrack> _rollingCandidates = const <DiscoverTrack>[];
  int _precacheGeneration = 0;
  int _rollGeneration = 0;

  List<DiscoverTrack> get _reelTracks {
    if (_rolling && _rollingCandidates.isNotEmpty) return _rollingCandidates;
    final source = widget.tracks;
    final candidates = source.length <= 8
        ? source.toList()
        : List<DiscoverTrack>.generate(
            8,
            (index) => source[(index * source.length) ~/ 8],
          );
    final landed = _landed;
    if (landed != null &&
        !candidates.any((track) => track.videoId == landed.videoId)) {
      if (candidates.length == 8) {
        candidates[7] = landed;
      } else {
        candidates.insert(0, landed);
      }
    }
    return candidates;
  }

  Future<void> _precacheReelArtwork({List<DiscoverTrack>? tracks}) async {
    const artworkDecodeSize = 640;
    final generation = ++_precacheGeneration;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || generation != _precacheGeneration) return;
    for (final track in tracks ?? _reelTracks) {
      final rawUrl = track.thumbnailUrl.trim();
      if (rawUrl.isEmpty) continue;
      final url = DiscoverThumbnailCache.urlForSize(rawUrl, artworkDecodeSize);
      final bytes = await DiscoverThumbnailCache.load(url);
      if (!mounted || generation != _precacheGeneration) return;
      if (bytes == null || bytes.isEmpty) continue;
      try {
        await precacheImage(
          ResizeImage.resizeIfNeeded(
            artworkDecodeSize,
            artworkDecodeSize,
            MemoryImage(bytes),
          ),
          context,
        );
      } catch (_) {
        // A failed decode keeps the dark artwork fallback; it must not strand
        // the Gacha roll before its animation can start.
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _wheelController = FixedExtentScrollController();
    unawaited(_precacheReelArtwork());
  }

  @override
  void didUpdateWidget(covariant DiscoverHeroGachaSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldTrackIds = oldWidget.tracks
        .map((track) => track.videoId)
        .join('|');
    final nextTrackIds = widget.tracks.map((track) => track.videoId).join('|');
    if (oldTrackIds != nextTrackIds) {
      _rollGeneration++;
      if (_rolling) {
        _rolling = false;
        _rollingCandidates = const <DiscoverTrack>[];
        widget.onRollingChanged(false);
      }
      final landedId = _landed?.videoId;
      final nextIndex = _reelTracks.indexWhere(
        (track) => track.videoId == landedId,
      );
      _landed = nextIndex < 0 ? null : _reelTracks[nextIndex];
      _wheelIndex = nextIndex < 0 ? 0 : nextIndex;
      unawaited(_precacheReelArtwork());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _wheelController.hasClients) {
          _wheelController.jumpToItem(_wheelIndex);
        }
      });
    }
  }

  @override
  void dispose() {
    _precacheGeneration++;
    _rollGeneration++;
    if (_rolling) widget.onRollingChanged(false);
    _wheelController.dispose();
    super.dispose();
  }


  Future<void> _roll() async {
    if (_rolling || widget.tracks.isEmpty) return;
    final rollGeneration = ++_rollGeneration;
    final shuffled = List<DiscoverTrack>.of(widget.tracks)..shuffle(_random);
    final candidates = shuffled.take(8).toList(growable: false);
    setState(() {
      _rolling = true;
      _landed = null;
    });
    widget.onRollingChanged(true);
    await _precacheReelArtwork(tracks: candidates);
    if (!mounted || rollGeneration != _rollGeneration) return;
    setState(() => _rollingCandidates = candidates);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || rollGeneration != _rollGeneration) return;
    final current = _wheelController.hasClients
        ? _wheelController.selectedItem
        : _wheelIndex;
    final target = current + 12 + _random.nextInt(5);
    final selected = candidates[target % candidates.length];
    try {
      await _wheelController.animateToItem(
        target,
        duration: const Duration(milliseconds: 2200),
        curve: Curves.easeOutCubic,
      );
    } catch (_) {
      if (mounted && rollGeneration == _rollGeneration) {
        setState(() {
          _rolling = false;
          _rollingCandidates = const <DiscoverTrack>[];
        });
        widget.onRollingChanged(false);
      }
      return;
    }
    if (!mounted || rollGeneration != _rollGeneration) return;
    // Reconcile the controller and the displayed landing item explicitly.
    // onSelectedItemChanged can arrive during the settle animation; the final
    // selected track must remain the exact item passed to playback.
    setState(() {
      _rolling = false;
      _landed = selected;
      _rollingCandidates = const <DiscoverTrack>[];
      _wheelIndex = _reelTracks.indexWhere(
        (track) => track.videoId == selected.videoId,
      );
      if (_wheelIndex < 0) _wheelIndex = 0;
    });
    _wheelController.jumpToItem(_wheelIndex);
    widget.onRollingChanged(false);
    await widget.onPlay(selected);
  }

  @override
  Widget build(BuildContext context) {
    final tracks = _reelTracks;
    if (tracks.isEmpty) return const SizedBox.shrink();
    final active = _landed ?? tracks[_wheelIndex % tracks.length];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final coverSize = screenWidth * .56;

    return Material(
      type: MaterialType.transparency,
      color: Colors.transparent,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: AnimatedContainer(
              key: const ValueKey('discover-gacha-background'),
              duration: const Duration(milliseconds: 420),
              decoration: BoxDecoration(
                gradient: const RadialGradient(
                  center: Alignment(-.35, -.15),
                  radius: 1.18,
                  colors: [
                    Color(0xFFFF493D),
                    Color(0xFFE5222D),
                    Color(0xFF8E101B),
                  ],
                  stops: [0, .62, 1],
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: -28,
            width: coverSize,
            child: RepaintBoundary(
              key: const ValueKey('discover-gacha-reel'),
              child: ListWheelScrollView.useDelegate(
                    clipBehavior: Clip.none,
                    controller: _wheelController,
                    itemExtent: coverSize + 16,
                    perspective: .0022,
                    diameterRatio: 1.9,
                    offAxisFraction: 0,
                    squeeze: 1,
                    physics: const NeverScrollableScrollPhysics(),
                    onSelectedItemChanged: (index) {
                      // Ignore late wheel notifications after the final snap.
                      // The settled target is authoritative once rolling ends.
                      if (_rolling) _wheelIndex = index;
                    },
                    childDelegate: ListWheelChildBuilderDelegate(
                      builder: (context, index) {
                        final track = tracks[index % tracks.length];
                        final selected = index == _wheelIndex;
                        return Center(
                          child: AnimatedContainer(
                            key: selected
                                ? ValueKey<String>('discover-gacha-selected-${track.videoId}')
                                : null,
                            duration: const Duration(milliseconds: 180),
                            width: coverSize,
                            height: coverSize,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              border: selected
                                  ? Border.all(color: Colors.white.withValues(alpha: .9), width: 2)
                                  : null,
                              boxShadow: selected
                                  ? const [
                                      BoxShadow(
                                        color: Colors.black54,
                                        blurRadius: 28,
                                        offset: Offset(0, 9),
                                      ),
                                    ]
                                  : const [],
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: _heroArtwork(track, radius: 0),
                          ),
                        );
                      },
                      childCount: null,
                    ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('discover-gacha-bottom-scrim'),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.transparent,
                      Colors.black,
                    ],
                    stops: [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 56,
            top: 0,
            bottom: 0,
            child: IgnorePointer(
              child: Center(
                child: SizedBox(
                  key: const ValueKey('discover-gacha-play-pointer'),
                  width: 68,
                  height: 68,
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    size: 68,
                    color: Color(0xFFF28B82),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: screenWidth * .50,
            bottom: 42,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _landed == null ? 'Gacha here!' : 'NOW PLAYING',
                  key: const ValueKey('discover-gacha-heading'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: Colors.white.withValues(alpha: .70),
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _rolling || _landed == null ? 'Random plays' : active.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontSize: 24,
                    height: 1.04,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                _HeroPill(
                  key: const ValueKey('discover-gacha-roll-pill'),
                  label: _rolling ? 'rolling!!' : 'roll!!',
                  icon: Icons.casino_rounded,
                  onTap: _roll,
                  enabled: !_rolling,
                  backgroundColor: const Color(0xFFCFCFD4),
                  foregroundColor: const Color(0xFF25252A),
                  height: 38,
                  horizontalPadding: 16,
                ),
              ],
            ),
          ),
          if (_landed != null && !_rolling)
            Positioned(
              top: 18,
              left: 20,
              child: Text(
                active.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70),
              ),
            ),
        ],
      ),
    );
  }
}

class DiscoverSpeedDialSheet extends StatefulWidget {
  const DiscoverSpeedDialSheet({
    required this.tracks,
    required this.onPlay,
    required this.onRemove,
    super.key,
  });

  final List<DiscoverTrack> tracks;
  final Future<void> Function(DiscoverTrack track) onPlay;
  final ValueChanged<DiscoverTrack> onRemove;

  @override
  State<DiscoverSpeedDialSheet> createState() => _DiscoverSpeedDialSheetState();
}

class _DiscoverSpeedDialSheetState extends State<DiscoverSpeedDialSheet> {
  final PageController _pageController = PageController();
  final math.Random _random = math.Random();
  int? _highlighted;
  bool _picking = false;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _pickRandom() async {
    if (_picking || widget.tracks.isEmpty) return;
    setState(() => _picking = true);
    final selected = _random.nextInt(widget.tracks.length);
    for (var step = 0; step < 7; step++) {
      if (!mounted) return;
      final index = step == 6 ? selected : _random.nextInt(widget.tracks.length);
      setState(() => _highlighted = index);
      final page = index ~/ 9;
      if (_pageController.hasClients) {
        await _pageController.animateToPage(
          page,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
        );
      }
      await Future<void>.delayed(Duration(milliseconds: 75 + step * 22));
    }
    if (!mounted) return;
    await widget.onPlay(widget.tracks[selected]);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final pageCount = (widget.tracks.length / 9).ceil();
    return Column(
      children: [
        Container(
          width: 36,
          height: 4,
          margin: const EdgeInsets.only(top: 12, bottom: 16),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: .3),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 16, 12),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Your Speed Dial',
                  style: TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                widget.tracks.length.toString() + ' saved',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        ),
        Expanded(
          child: PageView.builder(
            controller: _pageController,
            itemCount: pageCount,
            itemBuilder: (context, page) {
              final start = page * 9;
              final end = math.min(start + 9, widget.tracks.length).toInt();
              final pageTracks = widget.tracks.sublist(start, end);
              return GridView.builder(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 14,
                  childAspectRatio: .78,
                ),
                itemCount: pageTracks.length,
                itemBuilder: (context, cell) {
                  final index = start + cell;
                  final track = pageTracks[cell];
                  final highlighted = _highlighted == index;
                  return AnimatedOpacity(
                    duration: const Duration(milliseconds: 100),
                    opacity: _highlighted == null || highlighted ? 1 : .28,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: _picking ? null : () async {
                        await widget.onPlay(track);
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _heroArtwork(track, radius: 14),
                                if (highlighted)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(color: Colors.white, width: 2),
                                    ),
                                  ),
                                Positioned(
                                  right: 3,
                                  top: 3,
                                  child: Material(
                                    color: Colors.black54,
                                    shape: const CircleBorder(),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: _picking ? null : () {
                                        widget.onRemove(track);
                                        Navigator.of(context).pop();
                                      },
                                      child: const Padding(
                                        padding: EdgeInsets.all(5),
                                        child: Icon(Icons.remove_rounded, size: 15, color: Colors.white),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                          Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white60, fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (pageCount > 1)
                Row(
                  children: List.generate(pageCount, (index) => Container(
                    width: 5,
                    height: 5,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .5),
                      shape: BoxShape.circle,
                    ),
                  )),
                ),
              if (pageCount > 1) const SizedBox(width: 14),
              FilledButton.icon(
                onPressed: _picking ? null : _pickRandom,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF17171A),
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                ),
                icon: const Icon(Icons.casino_rounded, size: 18),
                label: Text(_picking ? 'Picking...' : 'Random', style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HeroPill extends StatelessWidget {
  const _HeroPill({
    required this.label,
    required this.icon,
    required this.onTap,
    this.enabled = true,
    this.backgroundColor,
    this.foregroundColor = const Color(0xFF19191C),
    this.height = 36,
    this.horizontalPadding = 18,
    super.key,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool enabled;
  final Color? backgroundColor;
  final Color foregroundColor;
  final double height;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final contentColor = foregroundColor;
    return Material(
      color: backgroundColor ?? Colors.white.withValues(alpha: .86),
      borderRadius: BorderRadius.circular(30),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(30),
        child: SizedBox(
          height: height,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: contentColor),
                const SizedBox(width: 7),
                Text(
                  label,
                  style: TextStyle(color: contentColor, fontWeight: FontWeight.w800, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
