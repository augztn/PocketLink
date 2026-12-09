import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/physics.dart';
import 'package:flutter/foundation.dart' show ValueListenable;

import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/navigation/pocketlink_navigation.dart';
import '../../core/network/server_api.dart';
import '../../core/settings/app_settings.dart';
import '../../core/widgets/pocketlink_scaffold.dart';
import '../home/navigation_dock.dart';
import '../home/music_shortcut_menu.dart';
import 'global_mini_player_bar.dart';
import 'now_playing_screen.dart';
import 'now_playing_artwork_palette.dart';
import 'track_artwork_view.dart';
import 'media_metadata.dart';
import 'persistent_audio_player.dart';
import 'now_playing_overlay_controller.dart';

class GlobalMediaOverlay extends StatefulWidget {
  const GlobalMediaOverlay({required this.child, super.key});

  final Widget child;

  @override
  State<GlobalMediaOverlay> createState() => _GlobalMediaOverlayState();
}

class _GlobalMediaOverlayState extends State<GlobalMediaOverlay>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const double _miniPlayerHeight = 68;
  static const double _homeDockHeight = 82;

  bool _openingNowPlaying = false;
  bool _nowPlayingOpen = false;
  bool _closingNowPlaying = false;
  Rect? _nowPlayingOriginRect;
  Rect? _miniArtworkOriginRect;
  Map<String, Rect> _miniElementOrigins = const <String, Rect>{};
  double _nowPlayingOriginRadius = 20;
  bool _nowPlayingUsesMiniAnchor = true;
  final ValueNotifier<Uint8List?> _sharedArtwork = ValueNotifier(null);
  final GlobalKey<_NowPlayingMorphOverlayState> _nowPlayingMorphKey =
      GlobalKey<_NowPlayingMorphOverlayState>();
  late final AnimationController _nowPlayingController;
  MediaQueueItem? _lastTrack;
  late bool _lastPlayerActive;
  late bool _lastPlayerIsMusic;
  late bool _lastHasCurrentItem;
  late int _lastQueueSession;

  PersistentAudioPlayer get _player => PersistentAudioPlayer.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lastTrack = _player.currentItem;
    _lastPlayerActive = _player.isActive;
    _lastPlayerIsMusic = _player.isMusic;
    _lastHasCurrentItem = _player.currentItem != null;
    _lastQueueSession = _player.queueSession;
    unawaited(AppLogger.info('Global media overlay initialized', fields: {
      'instanceId': identityHashCode(this),
      'playerActive': _lastPlayerActive,
      'playerIsMusic': _lastPlayerIsMusic,
      'hasCurrentItem': _lastHasCurrentItem,
      'queueLength': _player.queue.length,
      'queueSession': _lastQueueSession,
    }));
    _nowPlayingController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
      reverseDuration: const Duration(milliseconds: 300),
    );
    NowPlayingOverlayController.register(
      _openNowPlaying,
      progress: _nowPlayingController,
      collapseHandler: _closeNowPlaying,
    );
    _player.addListener(_onPlayerChanged);
  }

  @override
  void dispose() {
    unawaited(AppLogger.info('Global media overlay disposed', fields: {
      'instanceId': identityHashCode(this),
      'playerActive': _player.isActive,
      'playerIsMusic': _player.isMusic,
      'hasCurrentItem': _player.currentItem != null,
      'queueLength': _player.queue.length,
      'queueSession': _player.queueSession,
      'nowPlayingOpen': _nowPlayingOpen,
      'openingNowPlaying': _openingNowPlaying,
      'closingNowPlaying': _closingNowPlaying,
    }));
    WidgetsBinding.instance.removeObserver(this);
    _player.removeListener(_onPlayerChanged);
    NowPlayingOverlayController.unregister();
    _nowPlayingController.stop();
    _sharedArtwork.dispose();
    _nowPlayingController.dispose();
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async {
    // Modal routes own their own first dismissal. Otherwise the global
    // Now Playing surface must close before a route beneath it can pop.
    if (PocketLinkNavigation.observer.isModalRouteOnTop) return false;
    return PocketLinkNavigation.dispatchNowPlayingBack();
  }

  void _publishSharedArtwork(Uint8List? bytes) {
    if (mounted) _sharedArtwork.value = bytes;
  }

  void _onPlayerChanged() {
    final current = _player.currentItem;
    final changed = current?.stableTrackId != _lastTrack?.stableTrackId;
    _lastTrack = current;

    final playerActive = _player.isActive;
    final playerIsMusic = _player.isMusic;
    final hasCurrentItem = current != null;
    final queueSession = _player.queueSession;
    if (playerActive != _lastPlayerActive ||
        playerIsMusic != _lastPlayerIsMusic ||
        hasCurrentItem != _lastHasCurrentItem ||
        queueSession != _lastQueueSession) {
      unawaited(AppLogger.info('Global media player lifecycle changed', fields: {
        'instanceId': identityHashCode(this),
        'previousPlayerActive': _lastPlayerActive,
        'playerActive': playerActive,
        'previousPlayerIsMusic': _lastPlayerIsMusic,
        'playerIsMusic': playerIsMusic,
        'previousHasCurrentItem': _lastHasCurrentItem,
        'hasCurrentItem': hasCurrentItem,
        'previousQueueSession': _lastQueueSession,
        'queueSession': queueSession,
        'queueLength': _player.queue.length,
        'nowPlayingOpen': _nowPlayingOpen,
        'openingNowPlaying': _openingNowPlaying,
        'closingNowPlaying': _closingNowPlaying,
      }));
      _lastPlayerActive = playerActive;
      _lastPlayerIsMusic = playerIsMusic;
      _lastHasCurrentItem = hasCurrentItem;
      _lastQueueSession = queueSession;
    }
    if (changed) _sharedArtwork.value = null;
  }

  bool _shouldShowMiniPlayer() {
    final player = _player;
    final standaloneDiscover =
        PocketLinkNavigation.observer.isStandaloneDiscoverFlow;
    return player.shouldShowMiniPlayer &&
        (standaloneDiscover || AppSettings.instance.showMiniPlayer);
  }

  void _onMiniPlayerDragStart() {
    if (!mounted) return;
    _prepareNowPlaying(fromMiniPlayer: true);
  }

  void _captureNowPlayingOrigin({
    required bool preferMiniPlayer,
    bool compensateDockTranslation = false,
  }) {
    final overlayObject = PocketLinkNavigation.mediaOverlayKey.currentContext
        ?.findRenderObject();
    final overlaySize = overlayObject is RenderBox && overlayObject.hasSize
        ? overlayObject.size
        : MediaQuery.sizeOf(context);
    final useMini = preferMiniPlayer && _shouldShowMiniPlayer();
    final anchorKey = useMini
        ? PocketLinkNavigation.miniPlayerAnchorKey
        : PocketLinkNavigation.nowPlayingDockButtonKey;
    final measured = PocketLinkNavigation.resolveMediaRect(anchorKey);
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final fallback = useMini
        ? Rect.fromLTWH(
            16,
            overlaySize.height - safeBottom - _homeDockHeight - 8 - _miniPlayerHeight,
            math.max(1.0, overlaySize.width - 32).toDouble(),
            _miniPlayerHeight,
          )
        : Rect.fromLTWH(
            math.max(0.0, overlaySize.width - 14 - 64).toDouble(),
            math.max(0.0, overlaySize.height - safeBottom - 10 - 64),
            64,
            64,
          );
    final dockProgress = (_nowPlayingController.value / 0.42)
        .clamp(0.0, 1.0)
        .toDouble();
    _nowPlayingOriginRect = measured == null
        ? fallback
        : (!useMini && compensateDockTranslation
            ? measured.shift(Offset(0, -(82.0 + safeBottom) * dockProgress))
            : measured);
    _nowPlayingUsesMiniAnchor = useMini;
    _miniArtworkOriginRect = useMini
        ? PocketLinkNavigation.resolveMediaRect(PocketLinkNavigation.miniArtworkKey)
        : null;
    final miniTitleRect = useMini
        ? PocketLinkNavigation.resolveMediaRect(PocketLinkNavigation.miniPlayerTitleKey)
        : null;
    final miniArtistRect = useMini
        ? PocketLinkNavigation.resolveMediaRect(PocketLinkNavigation.miniPlayerArtistKey)
        : null;
    final miniPlayRect = useMini
        ? PocketLinkNavigation.resolveMediaRect(PocketLinkNavigation.miniPlayerPlayKey)
        : null;
    final miniNextRect = useMini
        ? PocketLinkNavigation.resolveMediaRect(PocketLinkNavigation.miniPlayerNextKey)
        : null;
    _miniElementOrigins = <String, Rect>{
      if (miniTitleRect != null) 'title': miniTitleRect,
      if (miniArtistRect != null) 'artist': miniArtistRect,
      if (miniPlayRect != null) 'play': miniPlayRect,
      if (miniNextRect != null) 'next': miniNextRect,
    };
    _nowPlayingOriginRadius =
        useMini ? 20 : _nowPlayingOriginRect!.shortestSide / 2;
  }

  void _prepareNowPlaying({bool fromMiniPlayer = false}) {
    if (_nowPlayingOpen ||
        _openingNowPlaying ||
        _closingNowPlaying ||
        _nowPlayingController.value > 0.001) return;
    final player = _player;
    if (!player.isMusic || !player.isActive || player.currentItem == null) {
      return;
    }

    _captureNowPlayingOrigin(
      preferMiniPlayer: fromMiniPlayer || _shouldShowMiniPlayer(),
    );
    _openingNowPlaying = true;
    _nowPlayingController.value = 0;
    setState(() => _nowPlayingOpen = true);
  }

  Future<void> _openNowPlaying() async {
    if (_openingNowPlaying || _nowPlayingOpen || _closingNowPlaying ||
        _nowPlayingController.value > 0.001) return;
    _prepareNowPlaying();
    if (!_nowPlayingOpen) return;
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_nowPlayingOpen) return;
      if (MediaQuery.of(context).disableAnimations) {
        _nowPlayingController.value = 1;
      } else {
        await _animateNowPlayingTo(1);
      }
    } on TickerCanceled {
      // A close gesture can interrupt the opening animation.
    } finally {
      _openingNowPlaying = false;
    }
  }

  Future<void> _animateNowPlayingTo(
    double target, {
    double velocity = 0,
  }) async {
    if (MediaQuery.of(context).disableAnimations) {
      _nowPlayingController.value = target;
      return;
    }
    final spring = SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: 520,
      ratio: 0.90,
    );
    if (velocity.abs() < 0.01) {
      await _nowPlayingController.animateTo(
        target,
        duration: Duration(milliseconds: target > _nowPlayingController.value ? 360 : 300),
        curve: target > _nowPlayingController.value
            ? Curves.easeOutCubic
            : Curves.easeInOutCubicEmphasized,
      );
      return;
    }
    await _nowPlayingController.animateWith(
      SpringSimulation(
        spring,
        _nowPlayingController.value,
        target,
        velocity,
      ),
    );
  }

  Future<void> _closeNowPlaying({double velocity = 0}) async {
    if (!_nowPlayingOpen || _closingNowPlaying) return;
    _captureNowPlayingOrigin(
      preferMiniPlayer: _nowPlayingUsesMiniAnchor,
      compensateDockTranslation: true,
    );
    _closingNowPlaying = true;
    try {
      await _animateNowPlayingTo(0, velocity: velocity);
    } on TickerCanceled {
      // A close gesture can interrupt the opening animation.
    }

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _nowPlayingController.value = 0;
    _openingNowPlaying = false;
    _closingNowPlaying = false;
    _nowPlayingOriginRect = null;
    _miniArtworkOriginRect = null;
    _miniElementOrigins = const <String, Rect>{};
    setState(() => _nowPlayingOpen = false);
  }

  void _updateMiniPlayerDrag(double delta) {
    if (!_nowPlayingOpen && delta < 0) _prepareNowPlaying(fromMiniPlayer: true);
    if (!_nowPlayingOpen) return;
    _applyMiniPlayerDrag(delta);
  }

  double _morphTravelExtent({required double fallback}) =>
      math.max(1.0, fallback).toDouble();

  void _applyMiniPlayerDrag(double delta) {
    if (!_nowPlayingOpen) return;
    _openingNowPlaying = false;
    if (MediaQuery.of(context).disableAnimations) {
      _nowPlayingController.value = 1;
      return;
    }
    final height = MediaQuery.sizeOf(context).height;
    final travelDistance = _morphTravelExtent(
      fallback: height,
    );
    _nowPlayingController.value = PocketLinkNavigation.updateMorphProgress(
      current: _nowPlayingController.value,
      dragDelta: delta,
      extent: travelDistance,
    );
  }

  void _endMiniPlayerDrag(double velocity) {
    if (!_nowPlayingOpen) {
      if (!_player.player.state.playback.playWhenReady && velocity > 300) {
        _player.dismissMiniPlayer();
      }
      return;
    }
    _finishMiniPlayerDrag(velocity);
  }

  void _finishMiniPlayerDrag(double velocity) {
    if (!_nowPlayingOpen) return;
    _openingNowPlaying = false;
    final extent = _morphTravelExtent(
      fallback: math.max(1.0, MediaQuery.sizeOf(context).height),
    );
    final expand = PocketLinkNavigation.shouldExpandFromMiniPlayer(
      progress: _nowPlayingController.value,
      upwardVelocity: velocity,
    );
    if (expand) {
      unawaited(_animateNowPlayingTo(1, velocity: -velocity / extent));
    } else {
      unawaited(_closeNowPlaying(velocity: -velocity / extent));
    }
  }

  void _onNowPlayingDragStart() {
    if (!_nowPlayingOpen) return;
    _captureNowPlayingOrigin(
      preferMiniPlayer: _nowPlayingUsesMiniAnchor,
      compensateDockTranslation: true,
    );
  }

  void _updateNowPlayingDrag(double delta) {
    if (!_nowPlayingOpen) return;
    if (MediaQuery.of(context).disableAnimations) {
      _nowPlayingController.value = delta > 0 ? 0 : 1;
      return;
    }
    final height = MediaQuery.sizeOf(context).height;
    _nowPlayingController.value =
        PocketLinkNavigation.updateMorphProgress(
      current: _nowPlayingController.value,
      dragDelta: delta,
      extent: _morphTravelExtent(fallback: height),
    );
  }

  void _endNowPlayingDrag(double velocity) {
    // Clear the gesture state even if another close path removed the route
    // before the recognizer delivered its end/cancel callback.
    if (!_nowPlayingOpen) return;
    final extent = _morphTravelExtent(
      fallback: math.max(1.0, MediaQuery.sizeOf(context).height),
    );
    final collapse = PocketLinkNavigation.shouldCollapseNowPlaying(
      progress: _nowPlayingController.value,
      downwardVelocity: velocity,
    );
    if (collapse) {
      unawaited(_closeNowPlaying(velocity: -velocity / extent));
    } else {
      unawaited(_animateNowPlayingTo(
        1,
        velocity: -velocity / extent,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    final settings = AppSettings.instance;
    final observer = PocketLinkNavigation.observer;

    // NowPlayingScreen owns the expanded-player and lyrics back states.
    // A second PopScope here would dismiss the sheet while lyrics are open.
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        player,
        settings,
        PocketLinkNavigation.drawerOpen,
        PocketLinkNavigation.quickShortcutsOpen,
        PocketLinkNavigation.discoverSearchVisible,
        PocketLinkNavigation.dashboardSelectedTab,
        PocketLinkNavigation.dashboardDockSuppressed,
        PocketLinkNavigation.dashboardMusicShortcutsExpanded,
      ]),
      builder: (context, _) => ValueListenableBuilder<List<Route<dynamic>>>(
        valueListenable: observer.routeStack,
        builder: (context, routes, __) {
          final drawerOpen = PocketLinkNavigation.drawerOpen.value;
          final standaloneDiscover = observer.isStandaloneDiscoverFlow;
          final miniPlayerAvailable = _shouldShowMiniPlayer() &&
              !drawerOpen &&
              !PocketLinkNavigation.quickShortcutsOpen.value;
          final shouldRenderMiniPlayer = miniPlayerAvailable &&
              (observer.hasDashboardInStack || standaloneDiscover) &&
              !observer.hasImmersiveRouteInStack &&
              !observer.isModalRouteOnTop;
          final showPersistentDock =
              observer.shouldShowPersistentChrome &&
              !PocketLinkNavigation.dashboardDockSuppressed.value;
          final shortcutsExpanded =
              PocketLinkNavigation.dashboardMusicShortcutsExpanded.value;
          final onDashboard = showPersistentDock;
          final compactDiscoverControls =
              PocketLinkNavigation.discoverSearchVisible.value && onDashboard;
          final media = MediaQuery.of(context);
          final reduceMotion = media.disableAnimations;
          final bottomInset = media.padding.bottom;

          // Keep the navigator at full height. Every route reads the same
          // measured header and mounted-overlay geometry from this scope.
          final navigatorContent = PocketLinkScaffold(
            routeIdentity: observer.currentPageRoute,
            activeRouteIdentities: routes
                .whereType<PageRoute<dynamic>>()
                .cast<Object>()
                .toList(growable: false),
            hasFloatingNavBar: onDashboard,
            hasActiveMiniPlayer: shouldRenderMiniPlayer,
            child: widget.child,
          );

          return Stack(
            key: PocketLinkNavigation.mediaOverlayKey,
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: navigatorContent),
              if (player.storagePlaybackIssue != null)
                Positioned(
                  top: media.padding.top + 12,
                  left: 16,
                  right: 16,
                  child: Material(
                    color: const Color(0xEE24262C),
                    borderRadius: BorderRadius.circular(16),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => unawaited(player.refreshStoragePlayback()),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.usb_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                player.storagePlaybackIssue!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Icon(
                              Icons.refresh_rounded,
                              color: Colors.white,
                              size: 19,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (showPersistentDock && shortcutsExpanded)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: false,
                    child: AnimatedOpacity(
                      opacity: 0.36,
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () =>
                            PocketLinkNavigation.onDashboardMusicShortcutDismissed?.call(),
                        child: const ColoredBox(color: Colors.black),
                      ),
                    ),
                  ),
                ),
              if (showPersistentDock)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 190,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.58),
                            Colors.black.withValues(alpha: 0.82),
                          ],
                          stops: const [0, 0.58, 1],
                        ),
                      ),
                    ),
                  ),
                ),
              if (showPersistentDock && shortcutsExpanded)
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: bottomInset +
                      82 +
                      (shouldRenderMiniPlayer ? _miniPlayerHeight + 24 : 0) +
                      8,
                  child: MusicShortcutMenu(
                    shortcuts: settings.musicButtonShortcuts,
                    expanded: true,
                    onSelect: (id) =>
                        PocketLinkNavigation.onDashboardShortcutSelected?.call(id),
                  ),
                ),
              if (showPersistentDock)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: FloatingNavigationDock(
                    order: settings.navigationOrder,
                    visibleItems: settings.visibleNavigationItems,
                    selectedIndex:
                        PocketLinkNavigation.dashboardSelectedTab.value,
                    isPlaying: player.isMusic && player.isPlaying,
                    hasMedia: player.isActive && player.currentItem != null,
                    isVideo: player.isActive && !player.isMusic,
                    musicShortcutsExpanded: shortcutsExpanded,
                    onSelect: (index) =>
                        PocketLinkNavigation.onDashboardTabSelected?.call(index),
                    onMusicShortcutDismissed: () =>
                        PocketLinkNavigation.onDashboardMusicShortcutDismissed?.call(),
                    onMusicShortcutLongPress: () =>
                        PocketLinkNavigation.onDashboardMusicLongPress?.call(),
                    onBrowseSwipeLeft: () =>
                        PocketLinkNavigation.onDashboardMusicSwipe?.call(true),
                    onBrowseSwipeRight: () =>
                        PocketLinkNavigation.onDashboardMusicSwipe?.call(false),
                    onBrowsePressed: () =>
                        PocketLinkNavigation.onDashboardMusicPressed?.call(),
                  ),
                ),
              if (shouldRenderMiniPlayer)
                Positioned(
                  left: compactDiscoverControls ? 14 : 0,
                  right: compactDiscoverControls ? 88 : 0,
                  bottom: bottomInset +
                      (onDashboard && !compactDiscoverControls ? _homeDockHeight + 8 : 10),
                  child: AnimatedBuilder(
                    animation: _nowPlayingController,
                    builder: (context, _) {
                      final morphProgress = _nowPlayingController.value
                          .clamp(0.0, 1.0)
                          .toDouble();
                      final miniPlayerOpacity =
                          (1.0 - morphProgress / 0.18).clamp(0.0, 1.0).toDouble();
                      final visible = !observer.isModalRouteOnTop &&
                          miniPlayerOpacity > 0.01;
                      return IgnorePointer(
                        ignoring: morphProgress > 0.05 || !visible,
                        child: AnimatedSlide(
                          offset: visible ? Offset.zero : const Offset(0, 0.12),
                          duration: reduceMotion || drawerOpen
                              ? Duration.zero
                              : const Duration(milliseconds: 280),
                          curve: Curves.easeOutCubic,
                          child: _GlobalMiniPlayerBar(
                            compact: compactDiscoverControls,
                            visible: visible,
                            hasFloatingNavBar: onDashboard,
                            reduceMotion: reduceMotion || _nowPlayingOpen,
                            player: player,
                            artworkBytes: _sharedArtwork,
                            surfaceIntensity: miniPlayerOpacity,
                            opacity: visible ? miniPlayerOpacity : 0.0,
                            onOpen: _openNowPlaying,
                            onDismiss: player.dismissMiniPlayer,
                            onExpandDragStart: _onMiniPlayerDragStart,
                            onExpandDragUpdate: _updateMiniPlayerDrag,
                            onExpandDragEnd: _endMiniPlayerDrag,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              // Keep the expanded player mounted for the entire active music
              // queue. currentItem can briefly be null while the native
              // playlist publishes a seek/track transition.
              if (player.isMusic && player.isActive && player.queue.isNotEmpty)
                Positioned.fill(
                  key: const ValueKey<String>('global-now-playing-overlay'),
                  child: AnimatedBuilder(
                    animation: _nowPlayingController,
                    child: RepaintBoundary(
                      child: _NowPlayingMorphOverlay(
                        key: _nowPlayingMorphKey,
                        animation: _nowPlayingController,
                        media: media,
                        onArtworkChanged: _publishSharedArtwork,
                        player: player,
                        api: player.api,
                        onDismiss: () => _closeNowPlaying(),
                        originRect: _nowPlayingOriginRect,
                        originRadius: _nowPlayingOriginRadius,
                        miniArtworkRect: _miniArtworkOriginRect,
                        miniElementOrigins: _miniElementOrigins,
                        sharedArtwork: _sharedArtwork,
                        onDragStart: _onNowPlayingDragStart,
                        onDragUpdate: _updateNowPlayingDrag,
                        onDragEnd: _endNowPlayingDrag,
                      ),
                    ),
                    builder: (context, child) => Offstage(
                      offstage: !_nowPlayingOpen,
                      child: TickerMode(
                        enabled: _nowPlayingOpen && _nowPlayingController.value > 0.01,
                        child: child!,
                      ),
                    ),
                  ),
                ),

            ],
          );
        },
      ),
    );
  }
}

class _NowPlayingMorphOverlay extends StatefulWidget {
  const _NowPlayingMorphOverlay({
    super.key,
    required this.animation,
    required this.media,
    required this.onArtworkChanged,
    required this.player,
    required this.api,
    required this.onDismiss,
    required this.originRect,
    required this.originRadius,
    required this.miniArtworkRect,
    required this.miniElementOrigins,
    required this.sharedArtwork,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final Animation<double> animation;
  final MediaQueryData media;
  final ValueChanged<Uint8List?> onArtworkChanged;
  final PersistentAudioPlayer player;
  final ServerApi? api;
  final VoidCallback onDismiss;
  final Rect? originRect;
  final double originRadius;
  final Rect? miniArtworkRect;
  final Map<String, Rect> miniElementOrigins;
  final ValueListenable<Uint8List?> sharedArtwork;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragUpdate;
  final ValueChanged<double> onDragEnd;

  @override
  State<_NowPlayingMorphOverlay> createState() =>
      _NowPlayingMorphOverlayState();
}

class _NowPlayingMorphOverlayState extends State<_NowPlayingMorphOverlay> {
  final GlobalKey<State<NowPlayingScreen>> _screenKey =
      GlobalKey<State<NowPlayingScreen>>();
  Rect? _heroArtworkRect;
  int _measurementGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(AppLogger.info('Now Playing morph overlay initialized', fields: {
      'instanceId': identityHashCode(this),
      'playerQueueLength': widget.player.queue.length,
      'queueSession': widget.player.queueSession,
    }));
    widget.animation.addListener(_onMorphAnimationChanged);
    _scheduleArtworkTargetMeasurement();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleArtworkTargetMeasurement();
  }

  @override
  void didUpdateWidget(covariant _NowPlayingMorphOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_onMorphAnimationChanged);
      widget.animation.addListener(_onMorphAnimationChanged);
      _scheduleArtworkTargetMeasurement();
    }
    if (oldWidget.media.size != widget.media.size) {
      _scheduleArtworkTargetMeasurement();
    }
  }

  void _onMorphAnimationChanged() {
    _scheduleArtworkTargetMeasurement();
  }

  void _scheduleArtworkTargetMeasurement() {
    final generation = ++_measurementGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _measurementGeneration) return;
      final rect = PocketLinkNavigation.resolveMediaRect(
        PocketLinkNavigation.nowPlayingArtworkKey,
      );
      if (rect != null && rect != _heroArtworkRect) {
        setState(() => _heroArtworkRect = rect);
      }
    });
  }

  @override
  void dispose() {
    unawaited(AppLogger.info('Now Playing morph overlay disposed', fields: {
      'instanceId': identityHashCode(this),
      'playerQueueLength': widget.player.queue.length,
      'queueSession': widget.player.queueSession,
    }));
    _measurementGeneration++;
    widget.animation.removeListener(_onMorphAnimationChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animation = widget.animation;
    final media = widget.media;
    final onArtworkChanged = widget.onArtworkChanged;
    final player = widget.player;
    final api = widget.api;
    final onDismiss = widget.onDismiss;
    final originRect = widget.originRect;
    final originRadius = widget.originRadius;
    final miniArtworkRect = widget.miniArtworkRect;
    final miniElementOrigins = widget.miniElementOrigins;
    final sharedArtwork = widget.sharedArtwork;
    final onDragStart = widget.onDragStart;
    final onDragUpdate = widget.onDragUpdate;
    final onDragEnd = widget.onDragEnd;
    final screenHeight = media.size.height;
    return MediaQuery(
      data: media,
      child: AnimatedBuilder(
        animation: animation,
        child: RepaintBoundary(
          child: NowPlayingScreen(
            key: _screenKey,
            api: api,
            queue: player.queue,
            initialIndex: player.currentIndex,
            resumeExisting: true,
            morphAnimation: animation,
            useSharedArtwork: miniArtworkRect != null,
            artworkTargetKey: PocketLinkNavigation.nowPlayingArtworkKey,
            onArtworkChanged: onArtworkChanged,
            onDismiss: onDismiss,
            onDismissDragStart: onDragStart,
            onDismissDragUpdate: onDragUpdate,
            onDismissDragEnd: onDragEnd,
          ),
        ),
        builder: (context, screen) {
          final t = animation.value.clamp(0.0, 1.0).toDouble();
          // The controller is eased for programmatic motion; pointer drags set
          // its value directly, keeping geometry 1:1 with the finger.
          final curvedT = t;
          final fullScreen = Offset.zero & media.size;
          final source = originRect ?? Rect.fromLTWH(
            media.size.width - 78,
            media.size.height - media.padding.bottom - 74,
            56,
            56,
          );
          final rect = Rect.lerp(source, fullScreen, curvedT)!;
          final radius = originRadius * (1.0 - curvedT);
          // Keep the player subtree visible throughout the morph. Fading it
          // from zero exposed the empty sheet surface during opening/closing.
          const foregroundOpacity = 1.0;
          final track = player.currentItem;
          final folderName = track == null || !track.path.contains('/')
              ? 'Internal storage'
              : track.path.substring(0, track.path.lastIndexOf('/')).split('/').last;
          final palette = track == null
              ? const <Color>[Color(0xFF252832), Color(0xFF17181B)]
              : NowPlayingArtworkPalette.fallback(
                  title: track.title,
                  folderName: folderName,
                  path: track.path,
                );
          // Keep the morph sheet neutral until the artwork-backed player
          // background is fully visible. A generated fallback palette here
          // caused a bright color flash during the mini-player expansion.
          const surfaceColor = Color(0xFF17181B);

          final heroArtworkRect = _heroArtworkRect ?? Rect.fromLTWH(
                0,
                0,
                media.size.width,
                media.size.height * 0.56,
              );
          final movingArtworkRect = miniArtworkRect == null
              ? null
              : _morphArtworkRect(
                  miniArtworkRect,
                  heroArtworkRect,
                  curvedT,
                );
          final posterStyle =
              AppSettings.instance.nowPlayingPlayerStyle == 'poster';
          final rawCoverGrowth =
              ((curvedT - 0.7) / 0.3).clamp(0.0, 1.0).toDouble();
          final coverGrowth =
              rawCoverGrowth * rawCoverGrowth * (3 - 2 * rawCoverGrowth);
          final movingArtworkRadius = posterStyle
              ? 14 + (heroArtworkRect.shortestSide / 2 - 14) * coverGrowth
              : AppSettings.instance.thumbnailCornerRadius * (1 - curvedT);

          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.45 * curvedT),
                  ),
                ),
              ),
              if (movingArtworkRect != null && t < 1)
                ValueListenableBuilder<Uint8List?>(
                  valueListenable: sharedArtwork,
                  builder: (context, bytes, _) => Positioned.fromRect(
                    rect: movingArtworkRect,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: (1.0 - ((t - 0.75) / 0.25))
                            .clamp(0.0, 1.0)
                            .toDouble(),
                        child: TrackArtworkView(
                          bytes: bytes,
                          artworkUrl: track?.artworkUrl,
                          fallbackColors: palette,
                          fallbackIconSize: 92,
                          fit: BoxFit.cover,
                          borderRadius: BorderRadius.circular(
                            movingArtworkRadius,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned.fromRect(
                rect: rect,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: surfaceColor),
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: media.size.width,
                      maxWidth: media.size.width,
                      minHeight: screenHeight,
                      maxHeight: screenHeight,
                      child: IgnorePointer(
                        ignoring: t < 0.38,
                        child: Opacity(
                          opacity: foregroundOpacity,
                          child: Transform.scale(
                            alignment: Alignment.topLeft,
                            scaleX: (rect.width / media.size.width)
                                .clamp(0.01, 1.0)
                                .toDouble(),
                            scaleY: (rect.height / screenHeight)
                                .clamp(0.01, 1.0)
                                .toDouble(),
                            child: RepaintBoundary(child: screen!),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (miniElementOrigins.isNotEmpty && t < 1)
                Positioned.fill(
                  child: _MorphingMiniPlayerElements(
                    progress: t,
                    sourceRects: miniElementOrigins,
                    item: track,
                    isPlaying: player.player.state.playback.playWhenReady,
                    posterStyle: AppSettings.instance.nowPlayingPlayerStyle == 'poster',
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

Rect _morphArtworkRect(Rect source, Rect target, double progress) {
  // Mochy's cover travels toward its destination before it grows, avoiding a
  // thumbnail that balloons while it is still crossing the screen.
  final travel = 1 - math.pow(1 - progress, 2).toDouble();
  final rawGrowth = ((progress - 0.7) / 0.3).clamp(0.0, 1.0).toDouble();
  final growth = rawGrowth * rawGrowth * (3 - 2 * rawGrowth);
  final center = Offset.lerp(source.center, target.center, travel)!;
  final width = source.width + (target.width - source.width) * growth;
  final height = source.height + (target.height - source.height) * growth;
  return Rect.fromCenter(center: center, width: width, height: height);
}

/// Moves the mini-player's text and transport controls into their expanded
/// counterparts, following the same measured-element morph used by Mochy.
class _MorphingMiniPlayerElements extends StatefulWidget {
  const _MorphingMiniPlayerElements({
    required this.progress,
    required this.sourceRects,
    required this.item,
    required this.isPlaying,
    required this.posterStyle,
  });

  final double progress;
  final Map<String, Rect> sourceRects;
  final MediaQueueItem? item;
  final bool isPlaying;
  final bool posterStyle;

  @override
  State<_MorphingMiniPlayerElements> createState() =>
      _MorphingMiniPlayerElementsState();
}

class _MorphingMiniPlayerElementsState
    extends State<_MorphingMiniPlayerElements> {
  Map<String, Rect> _targetRects = const {};
  int _measurementGeneration = 0;

  double get progress => widget.progress;
  Map<String, Rect> get sourceRects => widget.sourceRects;
  MediaQueueItem? get item => widget.item;
  bool get isPlaying => widget.isPlaying;
  bool get posterStyle => widget.posterStyle;

  @override
  void initState() {
    super.initState();
    _scheduleTargetMeasurement();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleTargetMeasurement();
  }

  @override
  void didUpdateWidget(covariant _MorphingMiniPlayerElements oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress ||
        oldWidget.posterStyle != widget.posterStyle) {
      _scheduleTargetMeasurement();
    }
  }

  void _scheduleTargetMeasurement() {
    final generation = ++_measurementGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _measurementGeneration) return;
      final measured = <String, Rect>{};
      void measure(String id, GlobalKey key) {
        final rect = PocketLinkNavigation.resolveMediaRect(key);
        if (rect != null) measured[id] = rect;
      }

      measure('title', PocketLinkNavigation.nowPlayingTitleKey);
      measure('artist', PocketLinkNavigation.nowPlayingArtistKey);
      measure('posterTitle', PocketLinkNavigation.nowPlayingTrackTitleKey);
      measure('previous', PocketLinkNavigation.nowPlayingPreviousKey);
      measure('play', PocketLinkNavigation.nowPlayingPlayKey);
      measure('next', PocketLinkNavigation.nowPlayingNextKey);

      if (_sameTargetRects(_targetRects, measured)) return;
      setState(() => _targetRects = measured);
    });
  }

  bool _sameTargetRects(Map<String, Rect> a, Map<String, Rect> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _measurementGeneration++;
    super.dispose();
  }

  double get _opacity {
    final arrival = (progress / 0.18).clamp(0.0, 1.0).toDouble();
    final handoff = const Interval(
      0.22,
      0.62,
      curve: Curves.easeOutCubic,
    ).transform(progress.clamp(0.0, 1.0));
    return arrival * (1 - handoff);
  }

  Rect? _textSource() {
    final title = sourceRects['title'];
    final artist = sourceRects['artist'];
    if (title == null) return artist;
    return artist == null ? title : title.expandToInclude(artist);
  }

  Widget _movingPosterCredit({
    required String sourceId,
    required String targetId,
    required String text,
    required double sourceFontSize,
    required double targetFontSize,
    required Color color,
    required FontWeight weight,
  }) {
    final source = sourceRects[sourceId];
    final target = _targetRects[targetId];
    if (source == null || target == null || text.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    final rect = Rect.lerp(source, target, progress)!;
    final fontSize = sourceFontSize +
        (targetFontSize - sourceFontSize) * progress;
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: Opacity(
          opacity: _opacity,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: fontSize,
                fontWeight: weight,
                height: 1.05,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _movingPosterCredits(MediaQueueItem current) {
    final artist = resolveMediaArtist(
      artist: current.artist,
      title: current.title,
      path: current.path,
      fallback: current.sourceLabel,
    );
    final rawTitle = current.title.trim().isNotEmpty
        ? current.title
        : current.path.split('/').last;
    final dot = rawTitle.lastIndexOf('.');
    final title = (dot > 0 ? rawTitle.substring(0, dot) : rawTitle)
        .replaceAll('_', ' ')
        .trim();
    return Stack(
      clipBehavior: Clip.none,
      children: [
        _movingPosterCredit(
          sourceId: 'artist',
          targetId: 'artist',
          text: artist,
          sourceFontSize: 8,
          targetFontSize: 13,
          color: Colors.white70,
          weight: FontWeight.w600,
        ),
        _movingPosterCredit(
          sourceId: 'title',
          targetId: 'posterTitle',
          text: title,
          sourceFontSize: 13,
          targetFontSize: 19,
          color: Colors.white,
          weight: FontWeight.w800,
        ),
      ],
    );
  }

  Widget _movingText(BuildContext context) {
    final current = item;
    if (posterStyle && current != null) {
      return _movingPosterCredits(current);
    }
    final source = _textSource();
    final target = _targetRects['title'];
    if (source == null || target == null || current == null) {
      return const SizedBox.shrink();
    }
    final rect = Rect.lerp(source, target, progress)!;
    final titleSize = 13 + 5 * progress;
    final artistSize = 8 + 4 * progress;
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: Opacity(
          opacity: _opacity,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                current.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: titleSize,
                  fontWeight: FontWeight.w800,
                  height: 1.05,
                ),
              ),
              Text(
                resolveMediaArtist(
                  artist: current.artist,
                  title: current.title,
                  path: current.path,
                  fallback: current.sourceLabel,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: artistSize,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _movingControl({
    required String sourceId,
    required IconData icon,
    required double targetIconSize,
  }) {
    final source = sourceRects[sourceId];
    final target = _targetRects[sourceId];
    if (source == null || target == null) return const SizedBox.shrink();
    final rect = Rect.lerp(source, target, progress)!;
    final iconSize = 20 + (targetIconSize - 20) * progress;
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: Opacity(
          opacity: _opacity,
          child: Center(
            child: Icon(icon, color: Colors.white, size: iconSize),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = item;
    if (current == null || progress >= 1) return const SizedBox.shrink();
    final posterStyle =
        AppSettings.instance.nowPlayingPlayerStyle == 'poster';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        _movingText(context),
        _movingControl(
          sourceId: 'play',
          icon: isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          targetIconSize: posterStyle ? 24 : 45,
        ),
        _movingControl(
          sourceId: 'next',
          icon: posterStyle
              ? Icons.skip_next_rounded
              : Icons.fast_forward_rounded,
          targetIconSize: posterStyle ? 24 : 42,
        ),
      ],
    );
  }
}

class _GlobalMiniPlayerBar extends StatelessWidget {
  const _GlobalMiniPlayerBar({
    required this.compact,
    required this.visible,
    required this.hasFloatingNavBar,
    required this.reduceMotion,
    required this.player,
    required this.artworkBytes,
    required this.surfaceIntensity,
    required this.opacity,
    required this.onOpen,
    required this.onDismiss,
    required this.onExpandDragStart,
    required this.onExpandDragUpdate,
    required this.onExpandDragEnd,
  });

  final bool compact;
  final bool visible;
  final bool hasFloatingNavBar;
  final bool reduceMotion;
  final PersistentAudioPlayer player;
  final ValueListenable<Uint8List?> artworkBytes;
  final double surfaceIntensity;
  final double opacity;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;
  final VoidCallback onExpandDragStart;
  final ValueChanged<double> onExpandDragUpdate;
  final ValueChanged<double> onExpandDragEnd;

  @override
  Widget build(BuildContext context) {
    final item = player.currentItem;
    if (item == null) return const SizedBox.shrink();

    return ValueListenableBuilder<Uint8List?>(
      valueListenable: artworkBytes,
      builder: (context, artwork, _) => StreamBuilder<bool>(
        stream: player.player.stream.playWhenReady,
        initialData: player.player.state.playback.playWhenReady,
        builder: (context, playingSnapshot) => StreamBuilder<Duration>(
          stream: player.player.stream.duration,
            initialData: player.player.state.playback.duration,
            builder: (context, durationSnapshot) => GlobalMiniPlayerBar(
              item: item,
              visible: visible,
              opacity: opacity,
              reduceMotion: reduceMotion,
              isPlaying: playingSnapshot.data ?? false,
              isLoading: player.isSelectionLoading ||
                  player.player.state.network.buffering ||
                  (durationSnapshot.data ?? Duration.zero) <= Duration.zero,
              canSkipPrevious: player.queue.length > 1,
              canSkipNext: player.queue.length > 1,
              onOpen: onOpen,
              onDismiss: onDismiss,
              onTogglePlayback: player.togglePlayback,
              onSkipPrevious: player.skipToPrevious,
              onSkipNext: player.skipToNext,
              surfaceKey: PocketLinkNavigation.miniPlayerKey,
              hasFloatingNavBar: hasFloatingNavBar,
              compact: compact,
              surfaceIntensity: surfaceIntensity,
              artworkBytes: artwork,
              artworkKey: PocketLinkNavigation.miniArtworkKey,
              titleKey: PocketLinkNavigation.miniPlayerTitleKey,
              artistKey: PocketLinkNavigation.miniPlayerArtistKey,
              playPauseKey: PocketLinkNavigation.miniPlayerPlayKey,
              nextKey: PocketLinkNavigation.miniPlayerNextKey,
              onExpandDragStart: onExpandDragStart,
              onExpandDragUpdate: onExpandDragUpdate,
              onExpandDragEnd: onExpandDragEnd,
            ),
          ),
      ),
    );
  }
}
