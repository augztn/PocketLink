import 'package:material_ui/material_ui.dart';

abstract final class PocketLinkRouteNames {
  static const dashboard = '/pocketlink-dashboard';
  static const nowPlaying = '/pocketlink-now-playing';
  static const fullScreenMedia = '/pocketlink-fullscreen-media';
  static const fullScreenPhotoViewer = '/pocketlink-fullscreen-photo-viewer';
  static const standaloneDiscover = '/pocketlink-standalone-discover';
  static const settings = '/pocketlink-settings';
  static const diagnostics = '/pocketlink-diagnostics';
  static const hostSetup = '/pocketlink-host-setup';
  static const applicationHosting = '/pocketlink-application-hosting';
  static const connection = '/pocketlink-connection';
  static const discoverPlaylists = '/pocketlink-discover-playlists';

  static String settingsCategory(String id) => '$settings/$id';
}

/// Tracks the root navigator stack so app-level UI can react to route changes.
class PocketLinkNavigationObserver extends NavigatorObserver {
  final List<Route<dynamic>> _routes = <Route<dynamic>>[];

  final ValueNotifier<List<Route<dynamic>>> routeStack =
      ValueNotifier<List<Route<dynamic>>>(const <Route<dynamic>>[]);

  Route<dynamic>? get currentPageRoute {
    for (final route in _routes.reversed) {
      if (route is PageRoute<dynamic>) return route;
    }
    return null;
  }

  bool get isDashboardVisible =>
      currentPageRoute?.settings.name == PocketLinkRouteNames.dashboard;

  bool get isNowPlayingVisible =>
      currentPageRoute?.settings.name == PocketLinkRouteNames.nowPlaying;

  bool get hasDashboardInStack => _routes.any(
        (route) => route.settings.name == PocketLinkRouteNames.dashboard,
      );

  /// Immersive media routes suppress persistent app chrome for their lifetime,
  /// including when a secondary route is pushed above them.
  bool get hasImmersiveRouteInStack => _routes.any((route) {
        final name = route.settings.name;
        return name == PocketLinkRouteNames.nowPlaying ||
            name == PocketLinkRouteNames.fullScreenMedia ||
            name == PocketLinkRouteNames.fullScreenPhotoViewer;
      });

  bool get shouldShowPersistentChrome =>
      hasDashboardInStack &&
      !hasImmersiveRouteInStack &&
      !isModalRouteOnTop;

  bool get isStandaloneDiscoverFlow {
    final discoverIndex = _routes.lastIndexWhere(
      (route) => route.settings.name == PocketLinkRouteNames.standaloneDiscover,
    );
    if (discoverIndex < 0) return false;
    return !_routes.skip(discoverIndex + 1).any(
      (route) => route.settings.name == PocketLinkRouteNames.dashboard,
    );
  }

  bool get isModalRouteOnTop =>
      _routes.isNotEmpty && _routes.last is PopupRoute<dynamic>;

  void _publish() {
    routeStack.value = List<Route<dynamic>>.unmodifiable(_routes);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _routes.add(route);
    _publish();
    super.didPush(route, previousRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    if (previousRoute != null && !_routes.contains(previousRoute)) {
      _routes.add(previousRoute);
    }
    _publish();
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    if (previousRoute != null && !_routes.contains(previousRoute)) {
      _routes.add(previousRoute);
    }
    _publish();
    super.didRemove(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (index >= 0) {
      _routes.removeAt(index);
      if (newRoute != null) _routes.insert(index, newRoute);
    } else if (newRoute != null) {
      _routes.add(newRoute);
    }
    _publish();
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }
}

abstract final class PocketLinkNavigation {
  static final navigatorKey = GlobalKey<NavigatorState>();
  static final musicButtonKey = GlobalKey();
  static final miniPlayerAnchorKey = GlobalKey();
  static final miniPlayerKey = miniPlayerAnchorKey;
  static final nowPlayingDockButtonKey = GlobalKey();
  static final miniArtworkKey = GlobalKey();
  static final miniPlayerTitleKey = GlobalKey();
  static final miniPlayerArtistKey = GlobalKey();
  static final miniPlayerPreviousKey = GlobalKey();
  static final miniPlayerPlayKey = GlobalKey();
  static final miniPlayerNextKey = GlobalKey();
  static final nowPlayingArtworkKey = GlobalKey();
  static final nowPlayingTitleKey = GlobalKey();
  static final nowPlayingArtistKey = GlobalKey();
  static final nowPlayingTrackTitleKey = GlobalKey();
  static final nowPlayingPreviousKey = GlobalKey();
  static final nowPlayingPlayKey = GlobalKey();
  static final nowPlayingNextKey = GlobalKey();
  static final mediaOverlayKey = GlobalKey();
  static final drawerOpen = ValueNotifier<bool>(false);
  static final quickShortcutsOpen = ValueNotifier<bool>(false);
  static final discoverSearchVisible = ValueNotifier<bool>(false);
  static final dashboardSelectedTab = ValueNotifier<int>(0);
  static final dashboardDockSuppressed = ValueNotifier<bool>(false);
  static final miniPlayerSuppressed = ValueNotifier<bool>(false);
  static final dashboardMusicShortcutsExpanded = ValueNotifier<bool>(false);

  static ValueChanged<int>? onDashboardTabSelected;
  static VoidCallback? onDashboardMusicPressed;
  static VoidCallback? onDashboardMusicLongPress;
  static VoidCallback? onDashboardMusicShortcutDismissed;
  static ValueChanged<String>? onDashboardShortcutSelected;
  static ValueChanged<bool>? onDashboardMusicSwipe;
  static VoidCallback? onDashboardBackRequested;
  static bool Function()? onHostBackRequested;
  static bool Function()? onNowPlayingBackRequested;
  static final observer = PocketLinkNavigationObserver();

  /// Lets the active Now Playing surface consume lyrics/player back state.
  static bool dispatchNowPlayingBack() =>
      onNowPlayingBackRequested?.call() ?? false;

  /// Dispatches Back to the active Host navigation state, if one is registered.
  static bool dispatchHostBack() => onHostBackRequested?.call() ?? false;

  /// Requests one back step from the active dashboard context.
  /// The shell resolves overlays, tab routes and local tab state in priority order.
  static bool requestDashboardBack() {
    final handler = onDashboardBackRequested;
    if (handler == null) return false;
    handler();
    return true;
  }

  /// Uses the dashboard's one-step dispatcher when a screen is embedded in
  /// the shell; standalone routes fall back to their owning Navigator.
  static Future<void> requestDashboardBackOrPop(BuildContext context) async {
    if (requestDashboardBack()) return;
    await Navigator.of(context).maybePop();
  }

  static final Map<GlobalKey, Rect> _lastResolvedMediaRects = {};

  /// Resolves an element in the coordinate space shared by the media overlay.
  ///
  /// A target can be attached before its first layout, and an ancestor
  /// RenderTransform can also be temporarily unlaid-out during the player
  /// sheet handoff. Keep the last valid geometry until the next layout pass.
  static Rect? resolveMediaRect(GlobalKey key) {
    final target = key.currentContext?.findRenderObject();
    final overlay = mediaOverlayKey.currentContext?.findRenderObject();
    if (target is! RenderBox || overlay is! RenderBox) {
      _lastResolvedMediaRects.remove(key);
      return null;
    }
    if (!target.attached || !overlay.attached) {
      return _lastResolvedMediaRects[key];
    }

    RenderObject? ancestor = target;
    while (ancestor != null && ancestor != overlay) {
      if (!ancestor.attached ||
          (ancestor is RenderBox && !ancestor.hasSize)) {
        return _lastResolvedMediaRects[key];
      }
      ancestor = ancestor.parent;
    }
    if (ancestor != overlay) {
      _lastResolvedMediaRects.remove(key);
      return null;
    }
    if (!target.hasSize || !overlay.hasSize) {
      return _lastResolvedMediaRects[key];
    }

    try {
      final rect =
          target.localToGlobal(Offset.zero, ancestor: overlay) & target.size;
      if (rect.left.isFinite &&
          rect.top.isFinite &&
          rect.width.isFinite &&
          rect.height.isFinite) {
        _lastResolvedMediaRects[key] = rect;
        return rect;
      }
    } on FlutterError {
      // A transform can become unavailable between the size check and matrix
      // resolution when a route is being inserted or removed.
    } on AssertionError {
      // Keep morph geometry stable rather than failing the entire frame.
    } on StateError {
      // Render-tree changes can invalidate a transform between the checks.
    }
    return _lastResolvedMediaRects[key];
  }

  /// Applies a vertical drag to the shared expand controller in 1:1 screen-space.
  static double updateMorphProgress({
    required double current,
    required double dragDelta,
    required double extent,
  }) {
    if (!extent.isFinite || extent <= 0) {
      return current.clamp(0.0, 1.0).toDouble();
    }
    return (current - dragDelta / extent).clamp(0.0, 1.0).toDouble();
  }

  static bool shouldCollapseNowPlaying({
    required double progress,
    required double downwardVelocity,
  }) =>
      progress < 0.78 || downwardVelocity > 220;

  static bool shouldExpandFromMiniPlayer({
    required double progress,
    required double upwardVelocity,
  }) =>
      progress > 0.2 || upwardVelocity < -250;

  /// A nested tab navigator may consume Back only while its tab is visible.
  static bool shouldHandleNestedBack({
    required bool isActive,
    required bool canPop,
  }) =>
      isActive && canPop;

  /// Dispatch a nested Back only while its tab is active and Now Playing is
  /// fully collapsed; disabled PopScope callbacks can still be invoked.
  static bool shouldDispatchNestedBack({
    required bool isActive,
    required double nowPlayingProgress,
  }) =>
      isActive && nowPlayingProgress <= 0.001;

  /// An open Audio output panel must consume Back before Now Playing closes.
  static bool shouldCloseAudioOutputPanelOnBack({
    required bool nowPlayingExpanded,
    required bool audioOutputPanelOpen,
  }) =>
      nowPlayingExpanded && audioOutputPanelOpen;

  /// Back collapses Now Playing only after it has crossed the expanded midpoint.
  static bool shouldCollapseNowPlayingOnBack({
    required double progress,
  }) =>
      progress > 0.5;

  /// Captures the visible source surface for the Now Playing container transform.
  static Rect? resolveMediaOriginRect({required bool preferMiniPlayer}) {
    final keys = preferMiniPlayer
        ? <GlobalKey>[miniPlayerKey, musicButtonKey]
        : <GlobalKey>[musicButtonKey, miniPlayerKey];
    for (final key in keys) {
      final renderObject = key.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) continue;
      final rect = renderObject.localToGlobal(Offset.zero) & renderObject.size;
      if (rect.width > 0 && rect.height > 0) return rect;
    }
    return null;
  }

  /// Expands a full-screen media route from the mini-player or Music dock pill.
  static Widget mediaContainerTransformTransition({
    required BuildContext context,
    required Animation<double> animation,
    required Widget child,
    required Rect? originRect,
  }) {
    final media = MediaQuery.of(context);
    if (media.disableAnimations) return child;
    final size = media.size;
    final destination = Offset.zero & size;
    final origin = originRect ?? Rect.fromLTWH(
      size.width - 72,
      size.height - media.padding.bottom - 76,
      56,
      56,
    );

    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, animatedChild) {
        final progress = animation.status == AnimationStatus.reverse
            ? Curves.easeInCubic.transform(animation.value)
            : Curves.easeOutCubic.transform(animation.value);
        final rect = Rect.lerp(origin, destination, progress)!;
        final sourceRadius = (origin.width - origin.height).abs() < 2
            ? origin.shortestSide / 2
            : 22.0;
        final radius = sourceRadius * (1 - progress);
        final scaleX = rect.width / size.width;
        final scaleY = rect.height / size.height;
        final contentOpacity = ((progress - 0.12) / 0.38)
            .clamp(0.0, 1.0)
            .toDouble();

        // Keep a solid route backdrop underneath the moving clip. The page is
        // painted at its real full-screen size and transformed only at paint
        // time; FittedBox(BoxFit.fill) re-laid it out and produced the blue band.
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFF0A0B0E)),
            ClipPath(
              clipper: _MediaMorphClipper(rect: rect, radius: radius),
              child: Transform(
                alignment: Alignment.topLeft,
                transform: Matrix4.identity()
                  ..translate(rect.left, rect.top)
                  ..scale(scaleX, scaleY),
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: Opacity(
                    opacity: contentOpacity,
                    child: animatedChild,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}


class _MediaMorphClipper extends CustomClipper<Path> {
  const _MediaMorphClipper({required this.rect, required this.radius});

  final Rect rect;
  final double radius;

  @override
  Path getClip(Size size) => Path()
    ..addRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(radius)),
    );

  @override
  bool shouldReclip(_MediaMorphClipper oldClipper) =>
      oldClipper.rect != rect || oldClipper.radius != radius;
}
