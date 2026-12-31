import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/network/server_api.dart';
import '../../../core/logging/app_logger.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/motion/pocketlink_motion.dart';
import '../../../core/widgets/pocketlink_app_bar.dart';
import '../../../core/widgets/pocketlink_scaffold.dart';
import '../../../core/widgets/smoked_glass_popover_menu.dart';
import '../../../core/widgets/pocketlink_section_header.dart';
import '../data/media_library_repository.dart';
import '../media_library_catalog.dart';
import '../../../core/navigation/pocketlink_navigation.dart';
import '../now_playing_overlay_controller.dart';
import '../music_library_screen.dart';
import 'imported_playlist_manager_screen.dart';
import '../playlist_import_service.dart';
import '../persistent_audio_player.dart';
import '../../../core/widgets/glass_primitives.dart';
import 'discover_models.dart';
import 'discover_page_motion.dart';
import 'discover_service.dart';
import 'discover_cache.dart';
import 'discover_thumbnail_cache.dart';
import 'discover_recently_played_store.dart';
import 'discover_speed_dial_store.dart';
import 'discover_home_feed_store.dart';
import 'discover_moods_screen.dart';
import 'discover_hero_widgets.dart';
import 'discover_reveal_widgets.dart';
import 'discover_home_skeleton.dart';

class _DiscoverShelf {
  const _DiscoverShelf(this.title, this.tracks, {this.items = const []});
  final String title;
  final List<DiscoverTrack> tracks;
  final List<DiscoverHomeItem> items;
}

class _DiscoverFeedSnapshot {
  const _DiscoverFeedSnapshot(this.shelves, this.sectionTitle, this.continuation);

  final List<_DiscoverShelf> shelves;
  final String sectionTitle;
  final String continuation;
}

int _countPlayableDiscoverTracks(
  Iterable<_DiscoverShelf> shelves, {
  List<DiscoverTrack> fallback = const [],
}) {
  final ids = <String>{
    for (final track in fallback)
      if (track.videoId.isNotEmpty) track.videoId,
  };
  for (final shelf in shelves) {
    ids.addAll(
      shelf.tracks.map((track) => track.videoId).where((id) => id.isNotEmpty),
    );
    ids.addAll(shelf.items
        .where((item) => item.isPlayableTrack)
        .map((item) => item.videoId));
  }
  return ids.length;
}

int _countPlayableDiscoverItems(Iterable<_DiscoverShelf> shelves) =>
    shelves.fold<int>(
      0,
      (sum, shelf) =>
          sum + shelf.items.where((item) => item.isPlayableTrack).length,
    );

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({this.api, this.embedded = false, super.key});

  final ServerApi? api;
  final bool embedded;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver,
        AutomaticKeepAliveClientMixin<DiscoverScreen> {
  final Set<String> _revealedShelfKeys = <String>{};
  final Set<String> _revealedCardKeys = <String>{};
  DateTime? _shelfRevealBurstStartedAt;
  int _shelfRevealBurstCount = 0;
  static final Map<String, List<IndexedFile>> _localLibraryCache = {};
  static final Map<String, DateTime> _localLibraryCacheUpdated = {};
  static final Map<String, Future<void>> _sharedHomeRequests = {};
  final DiscoverService _service = DiscoverService();
  late final AnimationController _shimmerController;
  List<DiscoverTrack> _tracks = const [];
  List<DiscoverTrack> _recentlyPlayed = const [];
  List<DiscoverTrack> _speedDial = const [];
  int _speedDialGeneration = 0;
  List<DiscoverTrack> _listeningPicks = const [];
  String _listeningPicksSeed = '';
  int _listeningPicksGeneration = 0;
  int _recentlyPlayedGeneration = 0;
  List<DiscoverTrack> _discoverQueueTracks = const [];
  int _discoverQueueCursor = 0;
  int _discoverQueueSession = 0;
  bool _discoverQueueCanRadio = false;
  bool _discoverQueueFilling = false;
  List<_DiscoverShelf> _homeShelves = const [];
  List<DiscoverTrack> _spotlightFallbackTracks = const [];
  int _spotlightHydrationGeneration = 0;
  final Set<String> _spotlightHydrationAttempts = <String>{};
  List<IndexedFile> _localLibrary = const [];
  bool _loading = false;
  bool _showSkeletonOverlay = false;
  bool _skeletonOverlayFading = false;
  Timer? _skeletonRevealTimer;
  bool _localLibraryLoading = false;
  Future<void>? _localLibraryRequest;
  bool _startingPlayback = false;
  bool _resolvingImportedPlaylist = false;
  String? _error;
  String _sectionTitle = 'Top charts in India';
  int _requestGeneration = 0;
  int _playRequestGeneration = 0;
  int _resolverGeneration = 0;
  bool _appResumed = true;
  String _homeContinuation = '';
  bool _loadingMore = false;
  Future<void>? _homeRequest;
  final ScrollController _scrollController = ScrollController();
  static const int _spotlightInitialPage = 10080;
  final PageController _spotlightPageController = PageController(
    viewportFraction: 1,
    initialPage: _spotlightInitialPage,
  );
  Timer? _spotlightAutoAdvanceTimer;
  Animation<double>? _observedNowPlayingProgress;
  bool _spotlightPausedForNowPlaying = false;
  int _spotlightPage = _spotlightInitialPage;
  bool _spotlightUserDragging = false;
  late String _lastRegion;
  late bool _lastLocalLossless;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appResumed = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    AppLogger.event('screen.opened', category: 'screen', component: 'discover');
    _shimmerController = AnimationController(
      vsync: this,
      duration: PocketLinkMotion.shimmerCycle,
    )..repeat();
    _lastRegion = AppSettings.instance.discoverRegion;
    _lastLocalLossless = AppSettings.instance.discoverLocalLossless;
    _scrollController.addListener(_onDiscoverScroll);
    AppSettings.instance.addListener(_onSettingsChanged);
    PersistentAudioPlayer.instance.addListener(_onPersistentPlayerChanged);
    _observedNowPlayingProgress = NowPlayingOverlayController.expandProgress;
    _observedNowPlayingProgress?.addListener(_onNowPlayingProgressChanged);
    _spotlightPausedForNowPlaying =
        (_observedNowPlayingProgress?.value ?? 0.0) > 0.05;
    _loadHome();
    _startSpotlightAutoAdvance();
    unawaited(_loadRecentlyPlayed());
    unawaited(_loadSpeedDial());
  }

  void _onPersistentPlayerChanged() {
    if (mounted) setState(() {});
    unawaited(_maybeExtendDiscoverQueue());
  }

  void _onNowPlayingProgressChanged() {
    final paused = (_observedNowPlayingProgress?.value ?? 0.0) > 0.05;
    if (paused == _spotlightPausedForNowPlaying) return;
    _spotlightPausedForNowPlaying = paused;
    if (paused) {
      _spotlightAutoAdvanceTimer?.cancel();
      _spotlightAutoAdvanceTimer = null;
      // Stop an in-flight hero page animation while the player covers it.
      if (_spotlightPageController.hasClients) {
        _spotlightPageController.jumpToPage(_spotlightPage);
      }
    } else {
      _startSpotlightAutoAdvance();
    }
  }

  void _syncShimmerMotion() {
    final shouldAnimate = _appResumed &&
        PocketLinkMotion.enabled(context) &&
        AppSettings.instance.discoverMotion &&
        !AppSettings.instance.batterySaverEnabled;
    if (shouldAnimate && !_shimmerController.isAnimating) {
      _shimmerController.repeat();
    } else if (!shouldAnimate && _shimmerController.isAnimating) {
      _shimmerController.stop();
      _shimmerController.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncShimmerMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_appResumed == resumed) return;
    _appResumed = resumed;
    if (!resumed) {
      _syncShimmerMotion();
      _spotlightAutoAdvanceTimer?.cancel();
      _spotlightAutoAdvanceTimer = null;
      _spotlightUserDragging = false;
      // MethodChannel resolution already in flight cannot be interrupted, but
      // its batch is invalidated so no further tracks are resolved or queued.
      _resolverGeneration++;
      AppLogger.event(
        'discover_resolver.prefetch_paused',
        category: 'media',
        component: 'discover_resolver',
        fields: {'lifecycle_state': state.name},
      );
    } else {
      _syncShimmerMotion();
      _startSpotlightAutoAdvance();
      unawaited(_maybeExtendDiscoverQueue());
    }
  }

  bool _canContinueQueueResolution(
    int generation,
    int session,
    PersistentAudioPlayer player,
  ) =>
      mounted &&
      _appResumed &&
      generation == _resolverGeneration &&
      session == player.queueSession;

  void _precacheSpotlightArtwork(int page) {
    final slides = _spotlightSlides;
    final pageCount = slides.length + (_speedDial.isEmpty ? 0 : 1);
    if (pageCount == 0) return;
    final seen = <String>{};
    for (var offset = -1; offset <= 1; offset++) {
      final pageIndex = ((page + offset - _spotlightInitialPage) % pageCount +
              pageCount) %
          pageCount;
      final track = pageIndex == slides.length
          ? (_speedDial.isEmpty ? null : _speedDial.first)
          : slides[pageIndex].track;
      if (track == null || track.thumbnailUrl.isEmpty) continue;
      final url = DiscoverThumbnailCache.urlForSize(track.thumbnailUrl, 320);
      if (!seen.add(url)) continue;
      unawaited(DiscoverThumbnailCache.load(url).then((bytes) {
        if (!mounted || bytes == null || bytes.isEmpty) return;
        unawaited(precacheImage(
          ResizeImage(MemoryImage(bytes), width: 320, height: 320),
          context,
        ));
      }));
    }
  }

  Future<void> _loadSpeedDial() async {
    final generation = ++_speedDialGeneration;
    try {
      final tracks = await DiscoverSpeedDialStore.read();
      if (!mounted || generation != _speedDialGeneration) return;
      setState(() => _speedDial = tracks);
      _precacheSpotlightArtwork(_spotlightPage);
    } catch (error) {
      AppLogger.warning(
        'Discover Speed Dial could not be restored',
        category: 'discover',
        component: 'discover_screen',
        fields: {'failure_type': error.runtimeType.toString()},
      );
    }
  }

  bool _isSpeedDialPinned(DiscoverTrack track) =>
      _speedDial.any((item) => item.videoId == track.videoId);

  Future<void> _toggleSpeedDial(DiscoverTrack track) async {
    ++_speedDialGeneration;
    final wasPinned = _isSpeedDialPinned(track);
    try {
      final updated = wasPinned
          ? await DiscoverSpeedDialStore.remove(track.videoId)
          : await DiscoverSpeedDialStore.pin(track);
      if (!mounted) return;
      setState(() => _speedDial = updated);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(wasPinned
              ? 'Removed from Speed Dial'
              : 'Added to Speed Dial'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (error) {
      AppLogger.warning(
        'Discover Speed Dial update failed',
        category: 'discover',
        component: 'discover_screen',
        fields: {'failure_type': error.runtimeType.toString()},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not update Speed Dial.')),
      );
    }
  }

  Future<void> _loadRecentlyPlayed() async {
    final generation = _recentlyPlayedGeneration;
    final recent = await DiscoverRecentlyPlayedStore.read();
    if (!mounted || generation != _recentlyPlayedGeneration) return;
    setState(() => _recentlyPlayed = recent);
    if (recent.isNotEmpty) {
      unawaited(_loadListeningPicks(recent.first));
    } else if (_homeShelves.isNotEmpty) {
      _hydrateSpotlightFromShelves(_homeShelves);
    }
  }

  Future<void> _openMood(DiscoverMood mood) async {
    final generation = ++_requestGeneration;
    setState(() {
      _loading = true;
      _error = null;
      _sectionTitle = mood.title;
      _homeShelves = const [];
      _homeContinuation = '';
    });
    try {
      final tracks = await _service.browseMood(mood, limit: 50);
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _tracks = tracks;
        if (tracks.isEmpty) _error = 'No tracks found for this mood.';
      });
    } on PlatformException catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _error = error.message ?? 'Could not open this mood.');
    } catch (_) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _error = 'Could not load this mood right now.');
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  void _ensureListeningPicks(List<_DiscoverShelf> shelves) {
    if (_recentlyPlayed.isNotEmpty ||
        _listeningPicks.isNotEmpty ||
        _listeningPicksSeed.isNotEmpty) {
      return;
    }
    for (final shelf in shelves) {
      if (shelf.tracks.isNotEmpty) {
        unawaited(_loadListeningPicks(shelf.tracks.first));
        return;
      }
    }
  }

  void _hydrateSpotlightFromShelves(List<_DiscoverShelf> shelves) {
    if (!mounted || _spotlightTracks.isNotEmpty || shelves.isEmpty) return;
    final generation = ++_spotlightHydrationGeneration;
    unawaited(() async {
      for (final shelf in shelves) {
        for (final item in shelf.items) {
          if (item.browseId.isEmpty ||
              item.type == DiscoverHomeItemType.artist ||
              !_spotlightHydrationAttempts.add(item.browseId)) {
            continue;
          }
          try {
            // Cached home shelves can contain valid album/playlist collections
            // but no directly playable track records. Resolve one collection
            // through Discover's browse API; never depend on video metadata.
            final tracks = await _service.browseMood(
              DiscoverMood(
                title: item.title,
                browseId: item.browseId,
                params: item.params,
              ),
              limit: 8,
            );
            if (!mounted || generation != _spotlightHydrationGeneration) return;
            if (tracks.isEmpty) continue;
            setState(() {
              _spotlightFallbackTracks = tracks.take(5).toList(growable: false);
            });
            _precacheSpotlightArtwork(_spotlightPage);
            AppLogger.event(
              'discover.spotlight_fallback_hydrated',
              category: 'discover',
              component: 'discover_screen',
              fields: {
                'track_count': tracks.length,
                'source': item.type.name,
              },
            );
            return;
          } catch (error) {
            AppLogger.warning(
              'Discover spotlight collection hydration failed',
              category: 'discover',
              component: 'discover_screen',
              fields: {'failure_type': error.runtimeType.toString()},
            );
          }
        }
      }
    }());
  }

  Future<void> _loadListeningPicks(DiscoverTrack seed) async {
    if (_listeningPicksSeed == seed.videoId) return;
    final generation = ++_listeningPicksGeneration;
    _listeningPicksSeed = seed.videoId;
    final seeds = <DiscoverTrack>[];
    final seenSeeds = <String>{};
    for (final candidate in [seed, ..._recentlyPlayed.take(4)]) {
      if (candidate.videoId.isNotEmpty && seenSeeds.add(candidate.videoId)) {
        seeds.add(candidate);
      }
      if (seeds.length == 4) break;
    }
    try {
      final batches = await Future.wait(
        seeds.map((candidate) => _service.radio(candidate, limit: 20)),
      );
      if (!mounted || generation != _listeningPicksGeneration) return;
      final excluded = {...seenSeeds};
      final positions = List<int>.filled(batches.length, 0);
      final picks = <DiscoverTrack>[];
      final seen = <String>{};
      // Interleave related tracks from several listening seeds instead of
      // letting one song dominate the entire recommendation shelf.
      var added = true;
      while (picks.length < 40 && added) {
        added = false;
        for (var batch = 0; batch < batches.length && picks.length < 40; batch++) {
          while (positions[batch] < batches[batch].length) {
            final candidate = batches[batch][positions[batch]++];
            if (excluded.contains(candidate.videoId) ||
                !seen.add(candidate.videoId)) continue;
            picks.add(candidate);
            added = true;
            break;
          }
        }
      }
      setState(() => _listeningPicks = List.unmodifiable(picks));
    } catch (_) {
      if (mounted && generation == _listeningPicksGeneration) {
        setState(() => _listeningPicks = const []);
      }
    }
  }

  void _recordRecentlyPlayed(DiscoverTrack track) {
    unawaited(DiscoverRecentlyPlayedStore.record(track).catchError((Object _) {}));
    if (!mounted) return;
    _recentlyPlayedGeneration++;
    final recent = [
      track,
      ..._recentlyPlayed.where((item) => item.videoId != track.videoId),
    ].take(20).toList(growable: false);
    setState(() => _recentlyPlayed = recent);
    unawaited(_loadListeningPicks(track));
  }

  void _onSettingsChanged() {
    final settings = AppSettings.instance;
    final region = settings.discoverRegion;
    final localLossless = settings.discoverLocalLossless;
    if (localLossless != _lastLocalLossless) {
      _lastLocalLossless = localLossless;
      if (localLossless && _homeShelves.isNotEmpty) {
        unawaited(_loadLocalLibrary());
      }
    }
    if (!mounted) return;
    _syncShimmerMotion();
    if (!settings.discoverMotion && _showSkeletonOverlay) {
      _skeletonRevealTimer?.cancel();
      _showSkeletonOverlay = false;
      _skeletonOverlayFading = false;
    }
    setState(() {});
    _startSpotlightAutoAdvance();
    if (region == _lastRegion) return;
    _lastRegion = region;
    _requestGeneration++;
    _spotlightHydrationGeneration++;
    _spotlightHydrationAttempts.clear();
    _spotlightFallbackTracks = const [];
    _listeningPicksSeed = '';
    final pendingHome = _homeRequest;
    if (pendingHome == null) {
      unawaited(_loadHome(forceRefresh: true));
    } else {
      unawaited(_reloadHomeAfterPending(region, pendingHome));
    }
    if (_recentlyPlayed.isNotEmpty) {
      unawaited(_loadListeningPicks(_recentlyPlayed.first));
    }
  }

  Future<void> _reloadHomeAfterPending(
    String region,
    Future<void> pending,
  ) async {
    try {
      await pending;
    } catch (_) {}
    if (!mounted || region != AppSettings.instance.discoverRegion) return;
    if (identical(_homeRequest, pending)) _homeRequest = null;
    await _loadHome(forceRefresh: true);
  }

  String get _regionName =>
      AppSettings.discoverRegions[AppSettings.instance.discoverRegion] ?? 'India';

  @override
  void dispose() {
    AppLogger.event('screen.closed', category: 'screen', component: 'discover',
      fields: {
        'loading': _loading,
        'track_count': _countPlayableDiscoverTracks(
          _homeShelves,
          fallback: _tracks,
        ),
        'playable_item_count': _countPlayableDiscoverItems(_homeShelves),
        'item_count': _homeShelves.fold<int>(
          0,
          (sum, shelf) => sum + shelf.items.length,
        ),
        'shelf_count': _homeShelves.length,
      });
    WidgetsBinding.instance.removeObserver(this);
    _resolverGeneration++;
    AppSettings.instance.removeListener(_onSettingsChanged);
    PersistentAudioPlayer.instance.removeListener(_onPersistentPlayerChanged);
    _observedNowPlayingProgress?.removeListener(_onNowPlayingProgressChanged);
    _scrollController.removeListener(_onDiscoverScroll);
    _scrollController.dispose();
    _spotlightAutoAdvanceTimer?.cancel();
    _spotlightPageController.dispose();
    _skeletonRevealTimer?.cancel();
    _shimmerController.dispose();
    super.dispose();
  }


  Future<void> _openMoodsAndMoments() async {
    PocketLinkNavigation.discoverSearchVisible.value = true;
    try {
      await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DiscoverMoodsScreen(
          service: _service,
          shimmerController: _shimmerController,
          onOpenTracks: (title, tracks) {
            if (!mounted) return;
            setState(() {
              _tracks = tracks;
              _homeShelves = const [];
              _homeContinuation = '';
              _sectionTitle = title;
              _error = tracks.isEmpty ? 'No tracks found for this mood.' : null;
              _loading = false;
            });
          },
          onPlay: (track, queue) => _play(track, queueOverride: queue),
        ),
      ),
      );
    } finally {
      PocketLinkNavigation.discoverSearchVisible.value = false;
    }
  }

  Future<void> _loadLocalLibrary({bool forceRefresh = false}) async {
    if (!AppSettings.instance.discoverLocalLossless) return;
    final api = widget.api;
    if (api == null) return;
    final cacheKey = api.baseUrl;

    // A cached media index can outlive a USB mount. Resolve local matches only
    // against the volume IDs confirmed by the host's current volume snapshot.
    Set<String>? availableVolumeIds;
    try {
      final volumes = await api.listStorageVolumes();
      availableVolumeIds = volumes
          .where((volume) => volume.available)
          .map((volume) => volume.id)
          .toSet();
    } catch (_) {
      // If volume discovery is unavailable, keep internal matches but do not
      // issue requests against unverified removable-volume IDs.
    }
    if (!mounted) return;

    List<IndexedFile> usableItems(Iterable<IndexedFile> items) =>
        MediaLibraryRepository.filterAvailableVolumes(
          items,
          availableVolumeIds,
        );

    final cached = _localLibraryCache[cacheKey];
    if (cached != null) {
      _localLibrary = usableItems(cached);
      final updated = _localLibraryCacheUpdated[cacheKey];
      if (!forceRefresh &&
          updated != null &&
          DateTime.now().difference(updated) < const Duration(minutes: 2)) {
        return;
      }
    }

    final pending = _localLibraryRequest;
    if (pending != null) {
      // Re-apply this caller's volume snapshot after the shared request ends;
      // the request may have started before a removable volume was detached.
      await pending;
      if (!mounted) return;
      final latest = _localLibraryCache[cacheKey];
      if (latest != null) setState(() => _localLibrary = usableItems(latest));
      return;
    }

    if (mounted && !_localLibraryLoading) {
      setState(() => _localLibraryLoading = true);
    } else {
      _localLibraryLoading = true;
    }
    final request = () async {
      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia();
        final indexedItems = result.items.map((item) => IndexedFile(
          volume: item.volume ?? 'internal',
          path: item.path,
          name: item.entry.name,
          type: item.entry.type,
          size: item.entry.size,
          modified: item.entry.modified,
          mime: '',
          category: 'music',
          title: item.title,
          artist: item.artist,
          album: item.album,
          durationMs: item.durationMs,
        )).toList(growable: false);
        if (availableVolumeIds != null) {
          // Keep the full snapshot in memory so a quickly re-mounted volume
          // can be reused, but never offer its entries while it is absent.
          _localLibraryCache[cacheKey] = indexedItems;
          _localLibraryCacheUpdated[cacheKey] = DateTime.now();
        }
        _localLibrary = usableItems(indexedItems);
      } catch (_) {
        // Keep a previously indexed snapshot usable during temporary outages.
      } finally {
        if (mounted) {
          setState(() => _localLibraryLoading = false);
        } else {
          _localLibraryLoading = false;
        }
      }
    }();
    _localLibraryRequest = request;
    try {
      await request;
    } finally {
      if (identical(_localLibraryRequest, request)) {
        _localLibraryRequest = null;
      }
    }
  }

  Future<void> _loadHome({bool forceRefresh = false}) async {
    final region = AppSettings.instance.discoverRegion;
    final cacheKey = 'home:$region';
    var cached = DiscoverCache.instance.read<_DiscoverFeedSnapshot>(cacheKey);
    var persistedStale = false;

    // Restore the last successful feed after process restart before making a
    // network request. A stale snapshot remains visible while it refreshes.
    if (cached == null) {
      final persisted = await DiscoverHomeFeedStore.read(region);
      if (!mounted || region != AppSettings.instance.discoverRegion) return;
      if (persisted != null) {
        final snapshot = _DiscoverFeedSnapshot(
          List.unmodifiable(persisted.feed.shelves.map(
            (shelf) => _DiscoverShelf(shelf.title, shelf.tracks, items: shelf.items),
          )),
          'Discover in ${AppSettings.discoverRegions[region] ?? region}',
          persisted.feed.continuation,
        );
        DiscoverCache.instance.write(cacheKey, snapshot);
        cached = DiscoverCache.instance.read<_DiscoverFeedSnapshot>(cacheKey);
        persistedStale = persisted.isStale;
      }
    }

    final cacheEntry = cached;
    if (cacheEntry != null) {
      void restore() {
        _homeShelves = cacheEntry.value.shelves;
        _tracks = cacheEntry.value.shelves.isEmpty
            ? const []
            : cacheEntry.value.shelves.first.tracks;
        _sectionTitle = cacheEntry.value.sectionTitle;
        _homeContinuation = cacheEntry.value.continuation;
        _error = null;
        _loading = false;
      }

      if (mounted) {
        setState(restore);
      } else {
        restore();
      }
      _ensureListeningPicks(cacheEntry.value.shelves);
      _hydrateSpotlightFromShelves(cacheEntry.value.shelves);
      _precacheSpotlightArtwork(_spotlightPage);
      final stale = persistedStale || DiscoverCache.instance.isStale(cacheEntry);
      AppLogger.event('discover.home_cache_restored', category: 'discover',
        component: 'discover_screen',
        fields: {
          'screen_instance_id': identityHashCode(this),
          'region': region,
          'force_refresh': forceRefresh,
          'shelf_count': cacheEntry.value.shelves.length,
          'track_count': cacheEntry.value.shelves.fold<int>(
            0,
            (sum, shelf) => sum + shelf.tracks.length,
          ),
          'stale': stale,
          'persistent': true,
        });
      if (!forceRefresh && !stale) return;
      if (!forceRefresh) {
        unawaited(_fetchHome(cacheKey, showLoading: false));
        return;
      }
    } else if (_homeShelves.isNotEmpty && mounted) {
      setState(() {
        _homeShelves = const [];
        _tracks = const [];
      });
    }
    await _fetchHome(
      cacheKey,
      showLoading: true,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> _fetchHome(
    String cacheKey, {
    required bool showLoading,
    bool forceRefresh = false,
  }) {
    final pending = _homeRequest ?? _sharedHomeRequests[cacheKey];
    if (pending != null) {
      _homeRequest = pending;
      return pending.whenComplete(() {
        if (identical(_homeRequest, pending)) _homeRequest = null;
      });
    }
    final request = _performFetchHome(
      cacheKey,
      showLoading: showLoading,
      forceRefresh: forceRefresh,
    );
    _homeRequest = request;
    _sharedHomeRequests[cacheKey] = request;
    return request.whenComplete(() {
      if (identical(_homeRequest, request)) _homeRequest = null;
      if (identical(_sharedHomeRequests[cacheKey], request)) {
        _sharedHomeRequests.remove(cacheKey);
      }
    });
  }

  Future<void> _performFetchHome(
    String cacheKey, {
    required bool showLoading,
    required bool forceRefresh,
  }) async {
    final generation = ++_requestGeneration;
    AppLogger.event('discover.home_loading_started', category: 'discover',
      component: 'discover_screen',
      fields: {
        'screen_instance_id': identityHashCode(this),
        'region': AppSettings.instance.discoverRegion,
        'show_loading': showLoading,
        'force_refresh': forceRefresh,
        'generation': generation,
        'cache_hit': _homeShelves.isNotEmpty,
      });
    if (showLoading) {
      setState(() {
        _loading = true;
        _error = null;
        if (_homeShelves.isEmpty) _sectionTitle = 'Discover in $_regionName';
      });
    }
    final region = AppSettings.instance.discoverRegion;
    try {
      final feed = await _service.homeFeed(limit: 50, region: region);
      if (!mounted || generation != _requestGeneration ||
          region != AppSettings.instance.discoverRegion) return;
      final shelves = feed.shelves
          .map((shelf) => _DiscoverShelf(shelf.title, shelf.tracks, items: shelf.items))
          .where((shelf) => shelf.tracks.isNotEmpty || shelf.items.isNotEmpty)
          .toList(growable: false);
      if (shelves.isEmpty) {
        if (_homeShelves.isEmpty) {
          setState(() => _error = 'No music recommendations are available right now.');
        }
        return;
      }
      final snapshot = _DiscoverFeedSnapshot(
        List.unmodifiable(shelves),
        'Discover in $_regionName',
        feed.continuation,
      );
      DiscoverCache.instance.write(cacheKey, snapshot);
      unawaited(DiscoverHomeFeedStore.write(
        region,
        DiscoverHomeFeed(
          shelves: feed.shelves,
          continuation: feed.continuation,
        ),
      ).catchError((Object error) {
        AppLogger.warning('Discover feed cache persistence failed',
          category: 'discover', component: 'discover_screen',
          fields: {'failure_type': error.runtimeType.toString()});
      }));
      AppLogger.event('discover.home_loading_completed', category: 'discover',
        component: 'discover_screen',
        fields: {'generation': generation, 'shelf_count': snapshot.shelves.length,
          'track_count': _countPlayableDiscoverTracks(snapshot.shelves),
          'playable_item_count': _countPlayableDiscoverItems(snapshot.shelves),
          'has_continuation': snapshot.continuation.isNotEmpty});
      final shouldRevealLoadedFeed = _loading && _homeShelves.isEmpty &&
          AppSettings.instance.discoverMotion;
      if (shouldRevealLoadedFeed) {
        _skeletonRevealTimer?.cancel();
        setState(() {
          _showSkeletonOverlay = true;
          _skeletonOverlayFading = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_showSkeletonOverlay ||
              !AppSettings.instance.discoverMotion ||
            AppSettings.instance.batterySaverEnabled ||
        AppSettings.instance.batterySaverEnabled) {
            return;
          }
          setState(() => _skeletonOverlayFading = true);
          _skeletonRevealTimer = Timer(const Duration(milliseconds: 520), () {
            if (!mounted || !_showSkeletonOverlay) return;
            _skeletonRevealTimer = null;
            setState(() => _showSkeletonOverlay = false);
          });
        });
      }
      setState(() {
        _homeShelves = snapshot.shelves;
        _tracks = shelves.first.tracks;
        _homeContinuation = snapshot.continuation;
        _error = null;
      });
      _ensureListeningPicks(shelves);
      _hydrateSpotlightFromShelves(shelves);
      _precacheSpotlightArtwork(_spotlightPage);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onDiscoverScroll();
      });
    } on PlatformException catch (error) {
      AppLogger.warning('Discover home loading failed', category: 'discover',
        component: 'discover_screen',
        fields: {'generation': generation, 'failure_type': 'platform', 'error_code': error.code});
      if (!mounted || generation != _requestGeneration) return;
      if (_homeShelves.isEmpty) {
        setState(() => _error = error.message ?? 'YouTube Music home is unavailable.');
      }
    } catch (error) {
      AppLogger.warning('Discover home loading failed', category: 'discover',
        component: 'discover_screen',
        fields: {'generation': generation, 'failure_type': error.runtimeType.toString()});
      if (!mounted || generation != _requestGeneration) return;
      if (_homeShelves.isEmpty) {
        setState(() => _error = 'Could not load YouTube Music home. Check your connection and try again.');
      }
    } finally {
      if (mounted && generation == _requestGeneration && showLoading) {
        setState(() => _loading = false);
      }
    }
  }

  void _onDiscoverScroll() {
    if (!_scrollController.hasClients ||
        _loading ||
        _loadingMore ||
        _homeContinuation.isEmpty ||
        _homeShelves.isEmpty) {
      return;
    }
    if (_scrollController.position.extentAfter < 600) {
      unawaited(_loadMoreHome());
    }
  }

  Future<void> _loadMoreHome() async {
    final continuation = _homeContinuation;
    if (_loading || _loadingMore || continuation.isEmpty || _homeShelves.isEmpty) return;
    setState(() => _loadingMore = true);
    final generation = _requestGeneration;
    final region = AppSettings.instance.discoverRegion;
    try {
      final feed = await _service.moreHome(continuation, limit: 50, region: region);
      if (!mounted || generation != _requestGeneration ||
          region != AppSettings.instance.discoverRegion) return;
      final mergedFeed = mergeDiscoverHomeShelves(
        _homeShelves
            .map((shelf) => DiscoverHomeShelf(
                  title: shelf.title,
                  tracks: shelf.tracks,
                  items: shelf.items,
                ))
            .toList(growable: false),
        feed.shelves,
      );
      final merged = mergedFeed
          .map((shelf) => _DiscoverShelf(shelf.title, shelf.tracks, items: shelf.items))
          .toList(growable: false);
      if (merged.length == _homeShelves.length &&
          merged.every((shelf) => _homeShelves.any((old) =>
              old.title == shelf.title &&
              old.tracks.length == shelf.tracks.length &&
              old.items.length == shelf.items.length))) {
        final snapshot = _DiscoverFeedSnapshot(
          List.unmodifiable(_homeShelves),
          'Discover in $_regionName',
          '',
        );
        DiscoverCache.instance.write(
          'home:${AppSettings.instance.discoverRegion}',
          snapshot,
        );
        unawaited(DiscoverHomeFeedStore.write(
          region,
          DiscoverHomeFeed(
            shelves: _homeShelves.map((shelf) => DiscoverHomeShelf(
              title: shelf.title, tracks: shelf.tracks, items: shelf.items,
            )).toList(growable: false),
          ),
        ).catchError((Object error) {
          AppLogger.warning('Discover feed cache persistence failed',
            category: 'discover', component: 'discover_screen',
            fields: {'failure_type': error.runtimeType.toString()});
        }));
        setState(() => _homeContinuation = '');
        return;
      }
      final nextContinuation = feed.continuation == continuation
          ? ''
          : feed.continuation;
      final snapshot = _DiscoverFeedSnapshot(
        List.unmodifiable(merged),
        'Discover in $_regionName',
        nextContinuation,
      );
      DiscoverCache.instance.write('home:${AppSettings.instance.discoverRegion}', snapshot);
      unawaited(DiscoverHomeFeedStore.write(
        region,
        DiscoverHomeFeed(
          shelves: snapshot.shelves.map((shelf) => DiscoverHomeShelf(
            title: shelf.title, tracks: shelf.tracks, items: shelf.items,
          )).toList(growable: false),
          continuation: snapshot.continuation,
        ),
      ).catchError((Object error) {
        AppLogger.warning('Discover feed cache persistence failed',
          category: 'discover', component: 'discover_screen',
          fields: {'failure_type': error.runtimeType.toString()});
      }));
      setState(() {
        _homeShelves = snapshot.shelves;
        _homeContinuation = snapshot.continuation;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onDiscoverScroll();
      });
    } on PlatformException catch (error) {
      AppLogger.warning('Discover home continuation failed', category: 'discover',
        component: 'discover_screen', fields: {'error_code': error.code});
    } catch (error) {
      AppLogger.warning('Discover home continuation failed', category: 'discover',
        component: 'discover_screen', fields: {'failure_type': error.runtimeType.toString()});
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _loadRadio(DiscoverTrack track) async {
    final generation = ++_requestGeneration;
    setState(() {
      _loading = true;
      _error = null;
      _sectionTitle = 'Radio · ${track.title}';
      _homeShelves = const [];
      _homeContinuation = '';
    });
    try {
      final results = await _service.radio(track);
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _tracks = results;
        if (results.isEmpty) _error = 'No radio recommendations are available for this track.';
      });
    } on PlatformException catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _error = error.message ?? 'Radio is unavailable right now.');
    } catch (_) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _error = 'Could not load radio recommendations.');
    } finally {
      if (mounted && generation == _requestGeneration) setState(() => _loading = false);
    }
  }

  Future<void> _play(DiscoverTrack track, {List<DiscoverTrack>? queueOverride}) async {
    // Warm the cover independently; artwork decoding must never delay opening.
    unawaited(DiscoverThumbnailCache.load(
      DiscoverThumbnailCache.urlForSize(track.thumbnailUrl, 640),
    ).then((bytes) {
      if (mounted && bytes != null) {
        unawaited(precacheImage(
          ResizeImage(MemoryImage(bytes), width: 544),
          context,
        ));
      }
    }));

    final request = ++_playRequestGeneration;
    final playbackStopwatch = Stopwatch()..start();
    _startingPlayback = true;
    AppLogger.event(
      'discover.playback_selection_started',
      category: 'media',
      component: 'discover_screen',
      fields: {
        'video_id': track.videoId,
        'queue_override': queueOverride != null,
      },
    );
    final sourceTracks = queueOverride ??
        (_homeShelves.isNotEmpty
            ? _homeShelves.expand((shelf) => shelf.tracks).toList(growable: false)
            : _tracks);
    final results = <DiscoverTrack>[];
    final seenTrackIds = <String>{};
    for (final candidate in sourceTracks) {
      if (candidate.videoId.isNotEmpty && seenTrackIds.add(candidate.videoId)) {
        results.add(candidate);
      }
    }
    final selectedIndex = results.indexWhere((item) => item.videoId == track.videoId);
    final queueTracks = selectedIndex < 0 ? <DiscoverTrack>[track, ...results] : results;
    final startIndex = selectedIndex < 0 ? 0 : selectedIndex;
    final player = PersistentAudioPlayer.instance;
    // Publish lightweight presentation metadata immediately while keeping
    // the active engine queue intact until NewPipe returns a playable source.
    final pendingItem = MediaQueueItem(
      title: track.title,
      path: track.videoId,
      artist: track.artist,
      artworkUrl: track.thumbnailUrl,
      lyricsVideoId: track.videoId,
      durationText: track.durationText,
      isDiscover: true,
    );
    final session = player.beginQueueSelection(pendingItem: pendingItem);
    _discoverQueueTracks = List<DiscoverTrack>.of(queueTracks);
    _discoverQueueCursor = (startIndex + 2).clamp(0, queueTracks.length).toInt();
    _discoverQueueSession = session;
    _discoverQueueCanRadio = queueOverride == null;
    _discoverQueueFilling = false;
    // Open immediately for both warm and cold starts. The global overlay
    // renders the pending metadata while the resolver works; no unresolved
    // URL is passed to the playback engine.
    NowPlayingOverlayController.open();

    try {
      final item = await _queueItem(queueTracks[startIndex]);
      if (request != _playRequestGeneration ||
          session != player.queueSession) return;

      final queueOpenStopwatch = Stopwatch()..start();
      await player.openQueue(
        api: widget.api,
        queue: [item],
        initialIndex: 0,
        isMusic: true,
        expectedSession: session,
      );
      queueOpenStopwatch.stop();
      AppLogger.event(
        'discover.playback_queue_opened',
        category: 'media',
        component: 'discover_screen',
        fields: {
          'duration_ms': playbackStopwatch.elapsedMilliseconds,
          'queue_open_ms': queueOpenStopwatch.elapsedMilliseconds,
          'video_id': track.videoId,
        },
      );
      if (request != _playRequestGeneration ||
          session != player.queueSession) return;

      // Reveal the new metadata only after the engine has accepted the source.
      NowPlayingOverlayController.open();
      _recordRecentlyPlayed(track);
      unawaited(_populateQueue(
        queueTracks,
        startIndex,
        session,
        _resolverGeneration,
      ).catchError((Object _) {
        _discoverQueueFilling = false;
      }));
    } catch (error) {
      playbackStopwatch.stop();
      AppLogger.warning(
        'Discover playback selection failed',
        category: 'media',
        component: 'discover_screen',
        fields: {
          'duration_ms': playbackStopwatch.elapsedMilliseconds,
          'video_id': track.videoId,
          'failure_type': error.runtimeType.toString(),
        },
      );
      if (session == _discoverQueueSession) _discoverQueueFilling = false;
      if (session == player.queueSession && player.currentItem == null) {
        // A failed cold-start has no underlying player surface to reveal.
        // Finish the reverse morph before removing its pending presentation.
        await NowPlayingOverlayController.collapse();
      }
      player.failQueueSelection(session);
      if (!mounted || request != _playRequestGeneration) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error is PlatformException
            ? error.message ?? 'Could not resolve this track.'
            : 'Could not start playback. Try again later.')),
      );
    } finally {
      if (request == _playRequestGeneration) _startingPlayback = false;
    }
  }

  Future<void> _playImportedPlaylist(ImportedPlaylist playlist) async {
    if (_resolvingImportedPlaylist || _startingPlayback) return;
    _resolvingImportedPlaylist = true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Preparing ${playlist.name}…')),
      );
    }
    try {
      final resolved = List<DiscoverTrack?>.filled(playlist.tracks.length, null);
      var next = 0;
      Future<void> worker() async {
        while (true) {
          final index = next++;
          if (index >= playlist.tracks.length) return;
          final source = playlist.tracks[index];
          if (source.videoId != null && source.videoId!.isNotEmpty &&
              source.title.trim().isNotEmpty && source.title != 'YouTube track') {
            resolved[index] = DiscoverTrack(
              videoId: source.videoId!,
              title: source.title,
              artist: source.artist.isEmpty ? 'YouTube' : source.artist,
            );
            continue;
          }
          try {
            final query = '${source.title} ${source.artist}'.trim();
            final candidates = await _service.search(query, limit: 10);
            for (final candidate in candidates) {
              if (PlaylistImportService.isSameTrack(
                source,
                ImportedTrack(title: candidate.title, artist: candidate.artist),
              )) {
                resolved[index] = candidate;
                break;
              }
            }
          } catch (_) {
            // Preserve playlist order and skip tracks that cannot be resolved.
          }
        }
      }
      await Future.wait(List.generate(3, (_) => worker()));
      final queue = resolved.whereType<DiscoverTrack>().toList(growable: false);
      if (queue.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No tracks from this playlist could be matched in YouTube Music.')),
          );
        }
        return;
      }
      await _play(queue.first, queueOverride: queue);
    } finally {
      _resolvingImportedPlaylist = false;
    }
  }

  Future<MediaQueueItem> _queueItem(DiscoverTrack track) async {
    // Never block playback on a library refresh. Compare the best indexed
    // server copy with the provider stream only when a verified serverFile match
    // is already available.
    final serverFile = AppSettings.instance.discoverLocalLossless
        ? DiscoverService.findServerLosslessMatch(track, _localLibrary)
        : null;
    if (serverFile == null) return _remoteQueueItem(track);

    final serverItem = MediaQueueItem(
      title: track.title,
      path: serverFile.path,
      volume: serverFile.volume == 'internal' ? null : serverFile.volume,
      size: serverFile.size,
      isDiscover: true,
      artist: track.artist,
      artworkUrl: track.thumbnailUrl,
      lyricsVideoId: track.videoId,
      durationText: track.durationText,
    );
    final estimatedServerBitrate = DiscoverService.estimateServerBitrateBps(
      serverFile,
      track.durationText,
    );

    try {
      // Resolve provider and Host technical metadata concurrently. The Host
      // metadata endpoint reports the source codec/bitrate when available;
      // indexed file size remains a fallback estimate, not a measured codec
      // bitrate.
      final metadataFuture = widget.api?.audioTrackMetadata(
        serverFile.path,
        volume: serverFile.volume == 'internal' ? null : serverFile.volume,
      ).then<AudioTrackMetadata?>(
        (metadata) => metadata,
        onError: (Object _) => null,
      );
      final results = await Future.wait<Object?>([
        _remoteQueueItem(track),
        if (metadataFuture != null) metadataFuture,
      ]);
      final providerItem = results.first as MediaQueueItem;
      final serverMetadata = results.length > 1
          ? results[1] as AudioTrackMetadata?
          : null;
      final serverBitrate = (serverMetadata?.bitrateBps ?? 0) > 0
          ? serverMetadata!.bitrateBps!
          : estimatedServerBitrate;
      final serverCodec = serverMetadata?.codec ??
          serverMetadata?.codecMime ??
          serverFile.mime;
      final providerBitrate = providerItem.streamBitrateBps ?? 0;
      final useServer = DiscoverService.preferServerLossless(
        serverFileName: serverFile.name,
        serverBitrateBps: serverBitrate,
        providerCodec: providerItem.streamCodec ?? '',
        providerBitrateBps: providerBitrate,
      );
      AppLogger.event(
        'discover.source_quality_compared',
        category: 'media',
        component: 'discover_screen',
        fields: {
          'video_id': track.videoId,
          'server_bitrate_bps': serverBitrate,
          'server_bitrate_source': serverMetadata?.bitrateBps != null &&
                  serverMetadata!.bitrateBps! > 0
              ? 'host_audio_metadata'
              : 'indexed_size_estimate',
          'server_codec': serverCodec,
          'server_bit_depth': serverMetadata?.bitDepth ?? 0,
          'server_sample_rate_hz': serverMetadata?.sampleRateHz ?? 0,
          'provider_bitrate_bps': providerBitrate,
          'selected_source': useServer ? 'pocketlink_host' : 'provider',
          'provider_codec': providerItem.streamCodec ?? 'unknown',
          'reason': useServer
              ? 'host_lossless_higher_or_equal_or_unrankable'
              : 'provider_higher_known_bitrate_or_host_bitrate_unknown',
        },
      );
      return useServer ? serverItem : providerItem;
    } catch (error) {
      AppLogger.warning(
        'Provider resolution failed; using the matched PocketLink Host lossless file',
        category: 'media',
        component: 'discover_screen',
        fields: {
          'video_id': track.videoId,
          'server_bitrate_bps': estimatedServerBitrate,
          'failure_type': error.runtimeType.toString(),
        },
      );
      return serverItem;
    }
  }

  Future<void> _populateQueue(
    List<DiscoverTrack> tracks,
    int selectedIndex,
    int session,
    int resolverGeneration,
  ) async {
    final player = PersistentAudioPlayer.instance;
    Future<MediaQueueItem?> resolveAt(int index) async {
      if (!_canContinueQueueResolution(resolverGeneration, session, player)) {
        return null;
      }
      try {
        final item = await _queueItem(tracks[index]);
        return _canContinueQueueResolution(resolverGeneration, session, player)
            ? item
            : null;
      } catch (_) {
        return null;
      }
    }

    if (!_canContinueQueueResolution(resolverGeneration, session, player)) return;
    _discoverQueueFilling = true;

    // Resolve the immediate neighbours concurrently, then fill the rest
    // in a deterministic order without blocking initial playback.
    final order = DiscoverService.progressiveQueueOrder(tracks.length, selectedIndex);
    final immediateCount = (selectedIndex > 0 ? 1 : 0) +
        (selectedIndex + 1 < tracks.length ? 1 : 0);
    final immediate = order.take(immediateCount).toList(growable: false);
    final immediateItems = await Future.wait(immediate.map(resolveAt));
    if (!_canContinueQueueResolution(resolverGeneration, session, player)) {
      if (session == _discoverQueueSession) _discoverQueueFilling = false;
      return;
    }
    for (var offset = 0; offset < immediate.length; offset++) {
      final item = immediateItems[offset];
      if (item == null ||
          !_canContinueQueueResolution(resolverGeneration, session, player)) {
        continue;
      }
      await player.enqueue(
        item,
        insertAtStart: immediate[offset] < selectedIndex,
        expectedSession: session,
      );
    }
    if (!_canContinueQueueResolution(resolverGeneration, session, player)) {
      if (session == _discoverQueueSession) _discoverQueueFilling = false;
      return;
    }
    _discoverQueueCursor = (selectedIndex + 2).clamp(0, tracks.length).toInt();
    if (session == _discoverQueueSession) _discoverQueueFilling = false;
    await _maybeExtendDiscoverQueue();

    // Optional lossless matching must not compete with Discover's initial
    // feed or first stream resolution. Warm the local index only after the
    // selected track and immediate queue neighbours have been prepared.
    if (_canContinueQueueResolution(resolverGeneration, session, player) &&
        AppSettings.instance.discoverLocalLossless &&
        _localLibrary.isEmpty) {
      unawaited(_loadLocalLibrary());
    }
  }

  Future<void> _maybeExtendDiscoverQueue() async {
    final player = PersistentAudioPlayer.instance;
    final session = _discoverQueueSession;
    if (!mounted ||
        !_appResumed ||
        !AppSettings.instance.discoverAutoQueue ||
        _discoverQueueFilling ||
        _startingPlayback ||
        session == 0 ||
        session != player.queueSession ||
        _discoverQueueSession != player.queueSession ||
        !player.isActive ||
        !player.isMusic ||
        player.currentItem?.isDiscover != true ||
        player.queue.length - player.currentIndex - 1 > 2) {
      return;
    }

    _discoverQueueFilling = true;
    try {
      while (mounted &&
          _appResumed &&
          session == player.queueSession &&
          player.queue.length - player.currentIndex - 1 <= 2) {
        if (_discoverQueueCursor >= _discoverQueueTracks.length) {
          if (!_discoverQueueCanRadio || _discoverQueueTracks.isEmpty) return;
          final seed = _discoverQueueTracks.last;
          try {
            final related = await _service.radio(seed, limit: 30);
            if (!mounted || !_appResumed || session != player.queueSession) return;
            final fresh = DiscoverService.filterRadioBatch(
              related,
              existing: _discoverQueueTracks,
              seedArtist: seed.artist,
              limit: 30,
            );
            if (fresh.isEmpty) {
              _discoverQueueCanRadio = false;
              AppLogger.event('discover.queue_recommendations_exhausted',
                category: 'media', component: 'discover_screen',
                fields: {'queue_length': player.queue.length});
              return;
            }
            _discoverQueueTracks = [..._discoverQueueTracks, ...fresh];
            AppLogger.event('discover.queue_recommendations_loaded',
              category: 'media', component: 'discover_screen',
              fields: {'added_track_count': fresh.length,
                'available_track_count': _discoverQueueTracks.length});
          } catch (error) {
            AppLogger.warning('Discover queue recommendations failed',
              category: 'media', component: 'discover_screen',
              fields: {'failure_type': error.runtimeType.toString()});
            return;
          }
        }

        final track = _discoverQueueTracks[_discoverQueueCursor++];
        try {
          final item = await _queueItem(track);
          if (!mounted || !_appResumed || session != player.queueSession) return;
          await player.enqueue(item, expectedSession: session);
          AppLogger.event('discover.queue_track_appended',
            category: 'media', component: 'discover_screen',
            fields: {'queue_length': player.queue.length,
              'queue_index': player.currentIndex,
              'remaining_tracks': _discoverQueueTracks.length - _discoverQueueCursor});
        } catch (error) {
          AppLogger.warning('Discover queue track resolution failed',
            category: 'media', component: 'discover_screen',
            fields: {'failure_type': error.runtimeType.toString()});
        }
      }
    } finally {
      if (session == _discoverQueueSession) _discoverQueueFilling = false;
    }
  }

  Future<MediaQueueItem> _remoteQueueItem(DiscoverTrack track) async {
    final stream = await _service.resolve(track);
    return MediaQueueItem(
      title: track.title,
      path: track.videoId,
      streamUrl: stream.url,
      artist: track.artist,
      artworkUrl: track.thumbnailUrl,
      lyricsVideoId: track.videoId,
      durationText: track.durationText,
      isDiscover: true,
      streamCodec: stream.codec,
      streamResolver: stream.resolver,
      streamBitrateBps: stream.bitrateBps,
      httpHeaders: {
        ...stream.headers,
        if (!stream.headers.keys.any((key) => key.toLowerCase() == 'user-agent') &&
            stream.userAgent.isNotEmpty)
          'User-Agent': stream.userAgent,
        if (!stream.headers.keys.any((key) => key.toLowerCase() == 'accept'))
          'Accept': '*/*',
      },
    );
  }

  Future<DiscoverLyrics?> _readSidecarLyrics(IndexedFile audio) async {
    final api = widget.api;
    if (api == null) return null;
    try {
      final separator = audio.path.lastIndexOf('/');
      final parent = separator < 0 ? '' : audio.path.substring(0, separator);
      final baseName = audio.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      final listing = audio.volume == 'internal'
          ? await api.listDirectory(parent)
          : await api.listStorageDirectory(audio.volume, parent);
      FileEntry? sidecar;
      for (final item in listing.items) {
        final name = item.name.toLowerCase();
        if (!item.isDirectory &&
            (name == (baseName + '.lrc').toLowerCase() || name == 'lyrics.lrc')) {
          sidecar = item;
          break;
        }
      }
      if (sidecar == null || sidecar.size <= 0 || sidecar.size > 512 * 1024) {
        return null;
      }
      final sidecarPath = parent.isEmpty ? sidecar.name : parent + '/' + sidecar.name;
      final bytes = audio.volume == 'internal'
          ? await api.downloadFile(sidecarPath)
          : await api.downloadStorageFile(audio.volume, sidecarPath);
      final content = utf8.decode(bytes, allowMalformed: true).trim();
      if (content.isEmpty) return null;
      final syncedLines = DiscoverService.parseLrc(content);
      final lines = syncedLines.isNotEmpty
          ? syncedLines
          : content.split(RegExp(r'\r?\n'))
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .map((line) => DiscoverLyricsLine(timeMs: 0, text: line))
              .toList(growable: false);
      if (lines.isEmpty) return null;
      return DiscoverLyrics(
        lines: List.unmodifiable(lines),
        isSynced: syncedLines.isNotEmpty,
        source: 'Sidecar',
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _showLyrics(DiscoverTrack track, {IndexedFile? local}) async {
    if (!AppSettings.instance.discoverLyrics) return;
    try {
      final lyrics = (local == null ? null : await _readSidecarLyrics(local)) ??
          await _service.lyrics(track);
      if (!mounted) return;
      final currentItem = PersistentAudioPlayer.instance.currentItem;
      final showActiveLine = currentItem?.path == track.videoId ||
          (local != null && currentItem?.path == local.path);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (context) => SafeArea(
          child: GlassSheet(
            padding: EdgeInsets.zero,
            child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.72,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(track.title, style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(track.artist, style: Theme.of(context).textTheme.bodyMedium),
                      const SizedBox(height: 8),
                      Text(
                        lyrics == null
                            ? 'Lyrics not found'
                            : (lyrics.isSynced ? 'Synced lyrics' : 'Plain lyrics') + ' · ' + lyrics.source,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: lyrics == null
                      ? const Center(child: Text('No matching lyrics were found.'))
                      : StreamBuilder<Duration>(
                          stream: PersistentAudioPlayer.instance.player.stream.position,
                          initialData: PersistentAudioPlayer.instance.player.state.playback.position,
                          builder: (context, snapshot) {
                            final positionMs = snapshot.data?.inMilliseconds ?? 0;
                            var activeIndex = -1;
                            if (lyrics.isSynced && showActiveLine) {
                              for (var index = 0; index < lyrics.lines.length; index++) {
                                if (lyrics.lines[index].timeMs > positionMs) break;
                                activeIndex = index;
                              }
                            }
                            return ListView.builder(
                              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                              itemCount: lyrics.lines.length,
                              itemBuilder: (context, index) {
                                final active = index == activeIndex;
                                return AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
                                  decoration: BoxDecoration(
                                    color: active
                                        ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    lyrics.lines[index].text,
                                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                                      color: active ? Theme.of(context).colorScheme.primary : null,
                                      fontWeight: active ? FontWeight.w700 : FontWeight.normal,
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not retrieve lyrics.')),
      );
    }
  }

  Widget _art(
    DiscoverTrack track, {
    double size = 56,
    double radius = 7,
    BoxFit fit = BoxFit.cover,
  }) {
    final show = AppSettings.instance.discoverArtwork && track.thumbnailUrl.isNotEmpty;
    final placeholder = Container(
      width: size.isFinite ? size : null,
      height: size.isFinite ? size : null,
      color: const Color(0xFF1A1B20),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size.isFinite ? size : null,
        height: size.isFinite ? size : null,
        child: show
            ? DiscoverThumbnail(
                url: DiscoverThumbnailCache.urlForSize(
                  track.thumbnailUrl,
                  size <= 60 ? 160 : 320,
                ),
                cacheWidth: size <= 60 ? 160 : 320,
                fit: fit,
                fallback: placeholder,
                errorFallback: _artFallback(size),
              )
            : _artFallback(size),
      ),
    );
  }

  Widget _artFallback(double size) => Container(
    width: size.isFinite ? size : null,
    height: size.isFinite ? size : null,
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    alignment: Alignment.center,
    child: Icon(Icons.music_note_rounded, size: size.isFinite ? size * .42 : 44),
  );

  Future<void> _showFeedTrackActions(
    DiscoverTrack track, {
    List<DiscoverTrack>? queueOverride,
    IndexedFile? local,
  }) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: GlassSheet(
          padding: EdgeInsets.zero,
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('Play'),
              onTap: () => Navigator.pop(sheetContext, 'play'),
            ),
            ListTile(
              leading: const Icon(Icons.speed_rounded),
              title: Text(_isSpeedDialPinned(track)
                  ? 'Remove from Speed Dial'
                  : 'Add to Speed Dial'),
              onTap: () => Navigator.pop(sheetContext, 'speed_dial'),
            ),
            ListTile(
              leading: const Icon(Icons.radio_rounded),
              title: const Text('Start radio'),
              onTap: () => Navigator.pop(sheetContext, 'radio'),
            ),
            if (AppSettings.instance.discoverLyrics)
              ListTile(
                leading: const Icon(Icons.lyrics_rounded),
                title: const Text('Lyrics'),
                onTap: () => Navigator.pop(sheetContext, 'lyrics'),
              ),
          ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'play':
        await _play(track, queueOverride: queueOverride);
        break;
      case 'speed_dial':
        await _toggleSpeedDial(track);
        break;
      case 'radio':
        await _loadRadio(track);
        break;
      case 'lyrics':
        await _showLyrics(track, local: local);
        break;
    }
  }

  Widget _feedCard(
    DiscoverTrack track, {
    List<DiscoverTrack>? queueOverride,
    double cardWidth = 137,
  }) {
    final theme = Theme.of(context);
    final local = AppSettings.instance.discoverLocalLossless
        ? DiscoverService.findServerLosslessMatch(track, _localLibrary) : null;
    return SizedBox(
      width: cardWidth,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _play(track, queueOverride: queueOverride),
        onLongPress: () => _showFeedTrackActions(
          track,
          queueOverride: queueOverride,
          local: local,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _art(track, size: double.infinity, radius: 14),
                  if (local != null)
                    Positioned(
                      left: 7,
                      bottom: 7,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: const Text(
                          'LOSSLESS',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            letterSpacing: .4,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              track.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: .5),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _shelfHeading(String title, {VoidCallback? onSeeAll}) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.35,
                ),
              ),
            ),
            if (onSeeAll != null)
              TextButton(
                onPressed: onSeeAll,
                child: const Text('See all'),
              ),
          ],
        ),
      );

  void _showShelf(_DiscoverShelf shelf) {
    _requestGeneration++;
    setState(() {
      _tracks = shelf.tracks;
      _sectionTitle = shelf.title;
      _homeShelves = const [];
      _homeContinuation = '';
    });
  }

  List<DiscoverTrack> get _spotlightTracks {
    final shelves = _homeShelves
        .map((shelf) => DiscoverHomeShelf(
              title: shelf.title,
              tracks: shelf.tracks,
              items: shelf.items,
            ))
        .toList(growable: true);
    if (_spotlightFallbackTracks.isNotEmpty) {
      shelves.add(DiscoverHomeShelf(
        title: 'Continue listening',
        tracks: _spotlightFallbackTracks,
      ));
    }
    return buildDiscoverSpotlightTracks(
      shelves: shelves,
      recentlyPlayed: _recentlyPlayed,
    );
  }

  List<DiscoverHeroSlideData> get _spotlightSlides {
    final slides = <DiscoverHeroSlideData>[];
    final player = PersistentAudioPlayer.instance;
    final current = player.currentItem;
    if (player.isActive &&
        player.isMusic &&
        current != null &&
        (current.artworkUrl?.isNotEmpty ?? false)) {
      final track = DiscoverTrack(
        videoId: current.lyricsVideoId ?? current.path,
        title: current.title,
        artist: current.artist ?? 'Now Playing',
        durationText: current.durationText,
        thumbnailUrl: current.artworkUrl!,
      );
      slides.add(DiscoverHeroSlideData(
        kind: DiscoverHeroSlideKind.nowPlaying,
        track: track,
        queue: [track],
        label: 'NOW PLAYING',
        title: track.title,
        ctaLabel: player.isPlaying ? 'Pause' : 'Play',
      ));
    }

    final picks = _listeningPicks.isNotEmpty ? _listeningPicks : _spotlightTracks;
    for (final track in picks) {
      if (slides.any((slide) => slide.track?.videoId == track.videoId)) {
        continue;
      }
      slides.add(DiscoverHeroSlideData(
        kind: DiscoverHeroSlideKind.editorial,
        track: track,
        queue: picks,
        label: _listeningPicks.isNotEmpty ? 'MADE FOR YOU' : 'CONTINUE LISTENING',
        title: track.title,
        ctaLabel: 'Play',
      ));
      if (slides.length >= 5) break;
    }

    if (slides.isEmpty) {
      for (final shelf in _homeShelves) {
        for (final item in shelf.items) {
          if (item.type == DiscoverHomeItemType.artist &&
              item.browseId.isNotEmpty &&
              item.thumbnailUrl.isNotEmpty) {
            slides.add(DiscoverHeroSlideData(
              kind: DiscoverHeroSlideKind.artist,
              track: DiscoverTrack(
                videoId: item.videoId,
                title: item.title,
                artist: item.subtitle.isEmpty ? 'Artist' : item.subtitle,
                thumbnailUrl: item.thumbnailUrl,
              ),
              label: 'ARTIST SPOTLIGHT',
              title: item.title,
              ctaLabel: 'View',
              artistItem: item,
              artistItems: shelf.items,
            ));
            return slides;
          }
        }
      }
    }
    return slides;
  }

  int get _spotlightPageCount =>
      _spotlightSlides.length + (_speedDial.isEmpty ? 0 : 1);

  void _startSpotlightAutoAdvance() {
    _spotlightAutoAdvanceTimer?.cancel();
    _spotlightAutoAdvanceTimer = null;
    if (!mounted ||
        !_appResumed ||
        _spotlightPausedForNowPlaying ||
        (_observedNowPlayingProgress?.value ?? 0.0) > 0.05 ||
        !AppSettings.instance.discoverMotion ||
        AppSettings.instance.batterySaverEnabled) {
      return;
    }
    _spotlightAutoAdvanceTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        if (!mounted ||
            !_appResumed ||
            !AppSettings.instance.discoverMotion ||
            AppSettings.instance.batterySaverEnabled ||
            ModalRoute.of(context)?.isCurrent == false ||
            _spotlightUserDragging ||
            _spotlightPageCount < 2 ||
            !_spotlightPageController.hasClients ||
            (_scrollController.hasClients && _scrollController.offset > 48)) {
          return;
        }
        _spotlightPageController.animateToPage(
          _spotlightPage + 1,
          duration: Duration(
            milliseconds: AppSettings.instance.discoverMotionDurationMs,
          ),
          curve: const Cubic(0.32, 0, 0.15, 1),
        );
      },
    );
  }

  Widget _spotlightMediaMotion(int _, Widget child) {
    // PageView already owns horizontal paging. A second per-page translation
    // and scale exposed the viewport's black background as a vertical slit.
    return child;
  }

  Widget _spotlightTextMotion(int index, Widget child) {
    return AnimatedBuilder(
      animation: Listenable.merge([_spotlightPageController, AppSettings.instance]),
      child: child,
      builder: (context, content) {
        if (!AppSettings.instance.discoverMotion) return content!;
        final page = safePageControllerPage(
          _spotlightPageController,
          index.toDouble(),
        );
        final distance = (index - page).abs().clamp(0.0, 1.0).toDouble();
        final opacity = (1 - distance * 1.9).clamp(0.0, 1.0).toDouble();
        return Opacity(opacity: opacity, child: content);
      },
    );
  }

  Widget _speedDialHeroPage() {
    final tracks = _speedDial;
    if (tracks.isEmpty) return const SizedBox.shrink();
    return Material(
      color: const Color(0xFF08090C),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _art(tracks.first, size: double.infinity, radius: 0, fit: BoxFit.cover),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xB8000000),
                  Color(0x20000000),
                  Color(0x3A000000),
                  Color(0xF0000000),
                ],
                stops: [0, .30, .52, 1],
              ),
            ),
          ),
          Positioned(
            top: 84,
            right: 30,
            child: Row(
              children: [
                for (final track in tracks.take(3))
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Container(
                      width: 58,
                      height: 58,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: .7),
                          width: 1.2,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Colors.black45,
                            blurRadius: 14,
                            offset: Offset(0, 5),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: _art(track, size: 58, radius: 0, fit: BoxFit.cover),
                    ),
                  ),
              ],
            ),
          ),
          Positioned(
            left: 36,
            right: 28,
            bottom: 62,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'YOUR SPEED DIAL',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: Colors.white.withValues(alpha: .72),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.35,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Your saved tracks',
                  maxLines: 2,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    height: 1.04,
                    letterSpacing: -.7,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  '${tracks.length} pinned songs, ready when you are',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Colors.white.withValues(alpha: .68),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 15),
                FilledButton.icon(
                  onPressed: _openSpeedDialSheet,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: .88),
                    foregroundColor: const Color(0xFF202124),
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.queue_music_rounded, size: 18),
                  label: const Text(
                    'Open Speed Dial',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _spotlightHero() {
    final slides = _spotlightSlides;
    final pageCount = slides.length + (_speedDial.isEmpty ? 0 : 1);
    if (pageCount == 0) return const SliverToBoxAdapter();

    final activePage = ((_spotlightPage - _spotlightInitialPage) % pageCount + pageCount) % pageCount;
    final heroHeight = (MediaQuery.sizeOf(context).height * .60)
        .clamp(420.0, 460.0)
        .toDouble();
    return SliverToBoxAdapter(
      child: SizedBox(
        height: heroHeight,
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification is ScrollStartNotification &&
                notification.dragDetails != null) {
              _spotlightUserDragging = true;
              _spotlightAutoAdvanceTimer?.cancel();
              _spotlightAutoAdvanceTimer = null;
            } else if (notification is ScrollEndNotification &&
                _spotlightUserDragging) {
              _spotlightUserDragging = false;
              _startSpotlightAutoAdvance();
            }
            return false;
          },
          child: PageView.builder(
            controller: _spotlightPageController,
            physics: pageCount <= 1
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            onPageChanged: (index) {
              if (!mounted) return;
              if (index != _spotlightPage) setState(() => _spotlightPage = index);
              _precacheSpotlightArtwork(index);
              if (!_spotlightUserDragging) _startSpotlightAutoAdvance();
            },
            itemBuilder: (context, index) {
              final pageIndex =
                  ((index - _spotlightInitialPage) % pageCount + pageCount) % pageCount;
              if (_speedDial.isNotEmpty && pageIndex == slides.length) {
                return _spotlightPageMotion(
                  index,
                  _speedDialHeroPage(),
                );
              }
              final slide = slides[pageIndex];
              final track = slide.track!;
              final player = PersistentAudioPlayer.instance;
              final isNowPlaying = slide.kind == DiscoverHeroSlideKind.nowPlaying;
              final isArtist = slide.kind == DiscoverHeroSlideKind.artist;
              return _spotlightPageMotion(
                index,
                Material(
                  color: const Color(0xFF08090C),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _spotlightMediaMotion(
                        index,
                        _art(
                          track,
                          size: double.infinity,
                          radius: 0,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0xB8000000),
                              Color(0x17000000),
                              Color(0x28000000),
                              Colors.black,
                            ],
                            stops: [0, .30, .52, 1],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 36,
                        right: 28,
                        bottom: 62,
                        child: _spotlightTextMotion(
                          index,
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                slide.label,
                                maxLines: 1,
                                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                                  color: Colors.white.withValues(alpha: .72),
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.35,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                slide.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  height: 1.04,
                                  letterSpacing: -.7,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                  color: Colors.white.withValues(alpha: .68),
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 15),
                              Row(
                                children: [
                                  FilledButton.icon(
                                    onPressed: () {
                                      if (isNowPlaying) {
                                        if (player.isPlaying) {
                                          player.pause();
                                        } else {
                                          player.play();
                                        }
                                      } else if (isArtist) {
                                        _openHomeItem(slide.artistItem!, slide.artistItems);
                                      } else {
                                        _play(track, queueOverride: slide.queue);
                                      }
                                    },
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Colors.white.withValues(alpha: .88),
                                      foregroundColor: const Color(0xFF202124),
                                      minimumSize: const Size(0, 36),
                                      padding: const EdgeInsets.symmetric(horizontal: 20),
                                      shape: const StadiumBorder(),
                                    ),
                                    icon: Icon(
                                      isNowPlaying && player.isPlaying
                                          ? Icons.pause_rounded
                                          : isArtist
                                              ? Icons.arrow_forward_rounded
                                              : Icons.play_arrow_rounded,
                                      size: 19,
                                    ),
                                    label: Text(
                                      isNowPlaying
                                          ? (player.isPlaying ? 'Pause' : 'Play')
                                          : slide.ctaLabel,
                                      style: const TextStyle(fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                  if (!isNowPlaying && !isArtist && slide.queue.length > 1) ...[
                                    const SizedBox(width: 10),
                                    IconButton(
                                      tooltip: 'Shuffle featured tracks',
                                      onPressed: () {
                                        final tracks = slide.queue;
                                        if (tracks.isEmpty) return;
                                        final selected = tracks[math.Random().nextInt(tracks.length)];
                                        _play(selected, queueOverride: tracks);
                                      },
                                      style: IconButton.styleFrom(
                                        backgroundColor: Colors.white.withValues(alpha: .16),
                                        foregroundColor: Colors.white,
                                        fixedSize: const Size(38, 38),
                                      ),
                                      icon: const Icon(Icons.shuffle_rounded, size: 18),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (pageCount > 1)
                        Positioned(
                          top: 18,
                          right: 20,
                          child: Row(
                            children: List.generate(pageCount, (dotIndex) {
                              final selected = dotIndex == activePage;
                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                margin: const EdgeInsets.only(left: 4),
                                width: selected ? 18 : 5,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: selected
                                      ? Colors.white.withValues(alpha: .9)
                                      : Colors.white.withValues(alpha: .38),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              );
                            }),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _spotlightPageMotion(int index, Widget child) {
    // Keep adjacent pages edge-to-edge during a swipe. Scaling each page down
    // exposed the PageView's dark viewport behind it as a vertical black seam.
    return child;
  }

  void _openSpeedDialSheet() {
    final tracks = List<DiscoverTrack>.of(_speedDial);
    if (tracks.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * .84,
        child: Material(
          color: const Color(0xFF0E0E10),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          clipBehavior: Clip.antiAlias,
          child: DiscoverSpeedDialSheet(
            tracks: tracks,
            onPlay: (track) async => _play(track, queueOverride: tracks),
            onRemove: _toggleSpeedDial,
          ),
        ),
      ),
    );
  }


  Duration _nextShelfRevealDelay() {
    final now = DateTime.now();
    if (_shelfRevealBurstStartedAt == null ||
        now.difference(_shelfRevealBurstStartedAt!) >
            const Duration(milliseconds: 120)) {
      _shelfRevealBurstStartedAt = now;
      _shelfRevealBurstCount = 0;
    }
    final step = math.min(_shelfRevealBurstCount++, 6).toInt();
    final skeletonExitDelay = _showSkeletonOverlay ? 520 : 0;
    return Duration(milliseconds: skeletonExitDelay + step * 60);
  }

  Widget _shelfReveal({required String key, required Widget child}) {
    return DiscoverShelfReveal(
      key: ValueKey(key),
      revealKey: key,
      child: child,
      scrollController: _scrollController,
      seenKeys: _revealedShelfKeys,
      revealDelay: _nextShelfRevealDelay,
    );
  }

  Widget _cardReveal({
    required String key,
    required int index,
    required Widget child,
  }) {
    return DiscoverCardReveal(
      key: ValueKey(key),
      revealKey: key,
      child: child,
      seenKeys: _revealedCardKeys,
      delay: Duration(
        milliseconds: (_showSkeletonOverlay ? 400 : 0) +
            math.min(index, 4).toInt() * 60,
      ),
    );
  }

  Widget _listeningPicksShelf() {
    if (_listeningPicks.isEmpty) return const SliverToBoxAdapter();
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'top_picks',
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _shelfHeading('Top Picks for You'),
          SizedBox(
            height: 190,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: _listeningPicks.length,
              separatorBuilder: (_, __) => const SizedBox(width: 15),
              itemBuilder: (context, index) => _cardReveal(
                key: 'top_picks:${_listeningPicks[index].videoId}',
                index: index,
                child: _feedCard(
                  _listeningPicks[index],
                  queueOverride: _listeningPicks,
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _speedDialShelf() {
    if (_speedDial.isEmpty) return const SliverToBoxAdapter();
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'speed_dial',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _shelfHeading('Speed Dial', onSeeAll: _openSpeedDialSheet),
            SizedBox(
              height: 190,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                scrollDirection: Axis.horizontal,
                itemCount: _speedDial.length,
                separatorBuilder: (_, __) => const SizedBox(width: 15),
                itemBuilder: (context, index) => _cardReveal(
                  key: 'speed_dial:${_speedDial[index].videoId}',
                  index: index,
                  child: _feedCard(
                    _speedDial[index],
                    queueOverride: _speedDial,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _recentlyPlayedShelf() {
    if (_recentlyPlayed.isEmpty) return const SliverToBoxAdapter();
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'recently_played',
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _shelfHeading('Recently Played'),
          SizedBox(
            height: 190,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: _recentlyPlayed.length,
              separatorBuilder: (_, __) => const SizedBox(width: 15),
              itemBuilder: (context, index) => _cardReveal(
                key: 'recently_played:${_recentlyPlayed[index].videoId}',
                index: index,
                child: _feedCard(
                  _recentlyPlayed[index],
                  queueOverride: _recentlyPlayed,
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  void _openTrackInNowPlaying(DiscoverTrack track) {
    final player = PersistentAudioPlayer.instance;
    final current = player.presentationItem;
    if ((player.isActive || player.isSelectionLoading) &&
        current?.isDiscover == true && current?.path == track.videoId) {
      NowPlayingOverlayController.open();
      return;
    }
    unawaited(_play(track));
  }

  Widget _showTrackMenu(DiscoverTrack track) {
    final local = AppSettings.instance.discoverLocalLossless
        ? DiscoverService.findServerLosslessMatch(track, _localLibrary) : null;
    return PopupMenuButton<String>(
      onSelected: (value) {
        if (value == 'speed_dial') _toggleSpeedDial(track);
        if (value == 'play') _play(track);
        if (value == 'now_playing') _openTrackInNowPlaying(track);
        if (value == 'radio') _loadRadio(track);
        if (value == 'lyrics') _showLyrics(track, local: local);
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'play', child: Text('Play')),
        const PopupMenuItem(value: 'now_playing', child: Text('Open in Now Playing')),
        PopupMenuItem(
          value: 'speed_dial',
          child: Text(_isSpeedDialPinned(track)
              ? 'Remove from Speed Dial'
              : 'Add to Speed Dial'),
        ),
        const PopupMenuItem(value: 'radio', child: Text('Start radio')),
        if (AppSettings.instance.discoverLyrics)
          const PopupMenuItem(value: 'lyrics', child: Text('Lyrics')),
      ],
      icon: const Icon(Icons.more_horiz_rounded),
    );
  }


  Widget _trackPager(_DiscoverShelf shelf) {
    final tracks = shelf.tracks.take(20).toList(growable: false);
    if (tracks.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final width = MediaQuery.sizeOf(context).width * .86;
    final pageCount = (tracks.length / 4).ceil();
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'track:' + shelf.title,
        child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _shelfHeading(shelf.title, onSeeAll: () => _showShelf(shelf)),
          SizedBox(
            height: 4 * 66,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: pageCount,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, page) {
                final start = page * 4;
                final end = (start + 4).clamp(0, tracks.length).toInt();
                return SizedBox(
                  width: width,
                  child: Column(children: [
                    for (var index = start; index < end; index++)
                      Expanded(
                        child: _cardReveal(
                          key: 'track:${shelf.title}:${tracks[index].videoId}',
                          index: index - start,
                          child: _compactTrackRow(tracks[index]),
                        ),
                      ),
                  ]),
                );
              },
            ),
          ),
        ]),
      ),
      ),
    );
  }

  Widget _compactTrackRow(DiscoverTrack track) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => _play(track),
      child: Row(children: [
        _art(track, size: 50),
        const SizedBox(width: 10),
        Expanded(child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        )),
        SizedBox(width: 36, child: _showTrackMenu(track)),
      ]),
    );
  }

  bool _isMoodOrGenreShelf(_DiscoverShelf shelf) {
    final title = shelf.title.trim().toLowerCase();
    return title.contains('genre') ||
        title.contains('mood') ||
        title.contains('moment');
  }

  bool _isRecentHomeShelf(_DiscoverShelf shelf) {
    final normalized = shelf.title.trim().toLowerCase();
    return normalized == 'recent' ||
        normalized == 'recents' ||
        normalized == 'recently played' ||
        normalized == 'recently played tracks';
  }

  bool _isListLayoutShelf(_DiscoverShelf shelf) {
    final title = shelf.title.toLowerCase();
    return title.contains('recents') ||
        title.contains('quick picks') ||
        title.contains('listen again') ||
        title.contains('your music') ||
        title.contains('top songs');
  }

  void _openHomeItem(DiscoverHomeItem item, List<DiscoverHomeItem> shelfItems) {
    if (item.isPlayableTrack) {
      final queue = shelfItems.where((entry) => entry.isPlayableTrack)
          .map((entry) => entry.toTrack()).toList(growable: false);
      _play(item.toTrack(), queueOverride: queue.isEmpty ? null : queue);
      return;
    }
    if (item.browseId.isNotEmpty) {
      _openMood(DiscoverMood(
        title: item.title,
        browseId: item.browseId,
        params: item.params,
      ));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('This collection cannot be opened right now.')),
    );
  }

  Widget _homeItemCard(
    DiscoverHomeItem item,
    List<DiscoverHomeItem> shelfItems, {
    double cardWidth = 137,
  }) {
    final track = item.toTrack();
    final isArtist = item.type == DiscoverHomeItemType.artist;
    return SizedBox(
      width: cardWidth,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _openHomeItem(item, shelfItems),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(isArtist ? 84 : 14),
                child: _art(track, size: double.infinity, radius: isArtist ? 84 : 14),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              item.subtitle.isNotEmpty
                  ? item.subtitle
                  : switch (item.type) {
                      DiscoverHomeItemType.playlist => 'Playlist',
                      DiscoverHomeItemType.album => 'Album',
                      DiscoverHomeItemType.artist => 'Artist',
                      DiscoverHomeItemType.collection => 'Collection',
                      DiscoverHomeItemType.track => 'Song',
                    },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .5),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _isCommunityShelf(_DiscoverShelf shelf) {
    final title = shelf.title.toLowerCase();
    return title.contains('community') &&
        shelf.items.any((item) => item.type == DiscoverHomeItemType.playlist);
  }

  Widget _communityHomeShelf(_DiscoverShelf shelf) {
    final items = shelf.items.take(4).toList(growable: false);
    if (items.isEmpty) return _homeShelf(shelf);
    final width = (MediaQuery.sizeOf(context).width - 52) / 2;
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'community:' + shelf.title,
        child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _shelfHeading(shelf.title),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 14,
                mainAxisExtent: width + 52,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) => _cardReveal(
                key: 'community:${shelf.title}:${items[index].id}',
                index: index,
                child: _homeItemCard(items[index], items, cardWidth: width),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  bool _isArtistShelf(_DiscoverShelf shelf) =>
      AppSettings.instance.discoverArtistGrid &&
      shelf.items.length >= 4 &&
      shelf.items.every((item) => item.type == DiscoverHomeItemType.artist);

  Widget _artistHomeShelf(_DiscoverShelf shelf) {
    final items = shelf.items.take(8).toList(growable: false);
    final width = (MediaQuery.sizeOf(context).width - 52) / 2;
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'artist:' + shelf.title,
        child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _shelfHeading(shelf.title),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 14,
                mainAxisExtent: width + 52,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) => _cardReveal(
                key: 'artist:${shelf.title}:${items[index].id}',
                index: index,
                child: _homeItemCard(items[index], items, cardWidth: width),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _homeShelf(_DiscoverShelf shelf) {
    return SliverToBoxAdapter(
      child: _shelfReveal(
        key: 'home:' + shelf.title,
        child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _shelfHeading(
            shelf.title,
            onSeeAll: shelf.tracks.isEmpty ? null : () => _showShelf(shelf),
          ),
          SizedBox(
            height: 190,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: (shelf.items.isNotEmpty
                      ? shelf.items.length
                      : shelf.tracks.length).clamp(0, 12),
              separatorBuilder: (_, __) => const SizedBox(width: 15),
              itemBuilder: (context, index) {
                if (shelf.items.isNotEmpty) {
                  return _cardReveal(
                    key: 'home:${shelf.title}:${shelf.items[index].id}',
                    index: index,
                    child: _homeItemCard(shelf.items[index], shelf.items),
                  );
                }
                return _cardReveal(
                  key: 'home:${shelf.title}:${shelf.tracks[index].videoId}',
                  index: index,
                  child: _feedCard(shelf.tracks[index]),
                );
              },
            ),
          ),
        ]),
      ),
      ),
    );
  }

  Widget _feedRow(DiscoverTrack track) {
    final local = AppSettings.instance.discoverLocalLossless
        ? DiscoverService.findServerLosslessMatch(track, _localLibrary) : null;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 3),
      leading: _art(track, size: 54),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${track.artist}${track.durationText.isEmpty ? '' : ' · ${track.durationText}'}${local == null ? '' : ' · LOSSLESS'}',
        maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: PopupMenuButton<String>(
        onSelected: (v) {
          if (v == 'speed_dial') _toggleSpeedDial(track);
          if (v == 'play') _play(track);
          if (v == 'now_playing') _openTrackInNowPlaying(track);
          if (v == 'radio') _loadRadio(track);
          if (v == 'lyrics') _showLyrics(track, local: local);
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'play', child: Text('Play')),
          const PopupMenuItem(value: 'now_playing', child: Text('Open in Now Playing')),
          PopupMenuItem(
            value: 'speed_dial',
            child: Text(_isSpeedDialPinned(track)
                ? 'Remove from Speed Dial'
                : 'Add to Speed Dial'),
          ),
          const PopupMenuItem(value: 'radio', child: Text('Start radio')),
          if (AppSettings.instance.discoverLyrics)
            const PopupMenuItem(value: 'lyrics', child: Text('Lyrics')),
        ],
      ),
      onTap: () => _play(track),
    );
  }

  Future<void> _refreshDiscover() async {
    await Future.wait([
      _loadHome(forceRefresh: true),
      _loadLocalLibrary(forceRefresh: true),
    ]);
    if (mounted && _error != null && _tracks.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not refresh Discover. Showing saved results.')),
      );
    }
  }

  Future<void> _openMusicLibrary() async {
    final api = widget.api;
    if (api == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Connect to a PocketLink server to open your music library.',
            style: TextStyle(color: Colors.white),
          ),
          backgroundColor: const Color(0xFF18181B),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      );
      return;
    }
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => MusicLibraryScreen(
        api: api,
        onOpenGenres: _openMoodsAndMoments,
        onOpenImported: () async {
          await Navigator.of(context).push<void>(MaterialPageRoute<void>(
            builder: (_) => ImportedPlaylistManagerScreen(
              api: widget.api!,
              onPlay: _playImportedPlaylist,
            ),
          ));
        },
      ),
    ));
  }
  @override
  Widget build(BuildContext context) {
    super.build(context);
    final top = LayoutInsetsScope.of(context).topClearance;
    final bottom = LayoutInsetsScope.of(context).bottomClearance;
    final hasTracks = _tracks.isNotEmpty;
    final hasPersonalContent = _speedDial.isNotEmpty ||
        _recentlyPlayed.isNotEmpty ||
        _listeningPicks.isNotEmpty;
    final hasHomeContent = hasTracks || _homeShelves.isNotEmpty || hasPersonalContent;
    final showSpotlightHero = AppSettings.instance.discoverSpotlight &&
        _spotlightPageCount > 0 &&
        (_homeShelves.isNotEmpty ||
            _sectionTitle == 'Top charts in India' ||
            _sectionTitle.startsWith('Discover in '));
    final showSpotlightSkeleton = _loading && !hasHomeContent &&
        AppSettings.instance.discoverSpotlight;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PocketLinkAppBar(
        feathered: true, showHome: false, automaticallyImplyLeading: true,
        title: TitleDropdownPopover<String>(
          tooltip: 'Discover navigation',
          items: const [
            SmokedGlassPopoverMenuItem(value: 'discover', label: 'Discover', icon: Icons.explore_rounded),
            SmokedGlassPopoverMenuItem(value: 'library', label: 'Library', icon: Icons.library_music_rounded),
          ],
          onSelected: (value) {
            if (value == 'library') _openMusicLibrary();
          },
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Text('Discover'),
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
          ]),
        ),
        actionsBeforeHome: [
          IconButton(
            tooltip: 'Search moods and genres',
            onPressed: _openMoodsAndMoments,
            icon: const Icon(Icons.search_rounded),
          ),
        ],
        actions: [PocketLinkAppBarAction(
          label: 'Refresh Discover', icon: Icons.refresh_rounded,
          onPressed: _loading ? null : _refreshDiscover,
        )],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          RefreshIndicator(
            onRefresh: _refreshDiscover,
            child: CustomScrollView(
          controller: _scrollController,
          cacheExtent: 600,
          physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // Keep the scrollable behind the transparent shared app bar so
          // content can feather through it exactly like the other sections.
          SliverToBoxAdapter(
            child: SizedBox(height: showSpotlightHero || showSpotlightSkeleton ? 0 : top),
          ),
          if (_localLibraryLoading && AppSettings.instance.discoverLocalLossless && widget.api != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    ),
                    const SizedBox(width: 9),
                    Text(
                      'Checking server music library…',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_loading && !hasHomeContent)
              SliverToBoxAdapter(
                child: DiscoverHomeSkeleton(shimmerAnimation: _shimmerController),
              )
            else if (_error != null && !hasHomeContent)
              SliverFillRemaining(hasScrollBody: false, child: Center(child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.cloud_off_rounded, size: 38),
                  const SizedBox(height: 12),
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 14),
                  FilledButton.icon(onPressed: _loadHome, icon: const Icon(Icons.refresh_rounded), label: const Text('Try again')),
                ]),
              )))
            else if (hasHomeContent) ...[
              if (_loading) const SliverToBoxAdapter(child: LinearProgressIndicator(minHeight: 2)),
              if (showSpotlightHero) _spotlightHero(),
              if (_homeShelves.isNotEmpty) ...[
                // BitChord Home order: Top Picks, Recents, then the live
                // upstream shelves. Find Your Mood is inserted after the
                // lead feed shelf rather than before the feed.
                _speedDialShelf(),
                _recentlyPlayedShelf(),
                _listeningPicksShelf(),
                for (var index = 0; index < _homeShelves.length; index++) ...[
                  if (!_isMoodOrGenreShelf(_homeShelves[index]) &&
                      (_recentlyPlayed.isEmpty ||
                          !_isRecentHomeShelf(_homeShelves[index]))) ...[
                  _isCommunityShelf(_homeShelves[index])
                      ? _communityHomeShelf(_homeShelves[index])
                      : _isArtistShelf(_homeShelves[index])
                          ? _artistHomeShelf(_homeShelves[index])
                          : _isListLayoutShelf(_homeShelves[index]) &&
                              _homeShelves[index].tracks.isNotEmpty &&
                              (_homeShelves[index].items.isEmpty ||
                                  _homeShelves[index].items.every((item) => item.isPlayableTrack))
                          ? _trackPager(_homeShelves[index])
                          : _homeShelf(_homeShelves[index]),
                  ],
                ],
              ] else ...[
                _speedDialShelf(),
                if (_sectionTitle == 'Top charts in India' ||
                    _sectionTitle.startsWith('Discover in ')) ...[
                  _recentlyPlayedShelf(),
                ],
                _listeningPicksShelf(),
                if (_tracks.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
                      child: PocketLinkSectionHeader(_sectionTitle),
                    ),
                  ),
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _feedRow(_tracks[index]),
                      childCount: _tracks.length,
                    ),
                  ),
                ],
                if (_error != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Online recommendations are unavailable. Your saved and local content is still available.',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _loadHome,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          if (_loadingMore)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 22),
                child: Center(child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: bottom + 16)),
          ],
            ),
          ),
          if (_showSkeletonOverlay)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _skeletonOverlayFading ? 0 : 1,
                  duration: PocketLinkMotion.settingsReveal,
                  curve: const Cubic(0.2, 0, 0, 1),
                  child: ColoredBox(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: showSpotlightSkeleton ? 0 : top,
                        ),
                        child: DiscoverHomeSkeleton(shimmerAnimation: _shimmerController),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}