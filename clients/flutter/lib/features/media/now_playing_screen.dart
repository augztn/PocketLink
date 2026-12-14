import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart' as mpv;
import 'package:share_plus/share_plus.dart';

import '../../core/navigation/pocketlink_navigation.dart';
import '../../core/network/offline_file_cache.dart';
import '../../core/logging/app_logger.dart';
import '../../core/settings/app_settings.dart';
import '../../core/motion/pocketlink_motion.dart';
import '../../core/widgets/smoked_glass_popover_menu.dart';
import '../../core/widgets/glass_primitives.dart';
import '../../core/widgets/pocketlink_skeleton.dart';
import '../../core/network/server_api.dart';
import '../files/file_manager_screen.dart';
import '../storage/storage_browser_screen.dart';
import 'track_artwork_view.dart';
import 'now_playing_lyrics_mode.dart';
import 'now_playing_scrubber.dart';
import 'now_playing_transport_controls.dart';
import 'now_playing_scroll_dismiss_detector.dart';
import 'persistent_audio_player.dart';
import 'now_playing_artwork_palette.dart';
import 'discover/discover_thumbnail_cache.dart';
import 'widgets/media_info_row.dart';
import 'track_options_sheet.dart';
import '../downloads/download_manager_service.dart';
import 'lyrics/lyrics_repository.dart';
import 'media_metadata.dart';
import 'audio_output_status.dart';
import 'audio_output_negotiation.dart';
import 'audio_playback_format.dart';
import 'lyrics/lyrics_viewport.dart';
import 'poster_cover_ring.dart';
import 'now_playing_artwork_mesh.dart';

class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({
    this.api,
    required this.queue,
    this.initialIndex = 0,
    this.resumeExisting = false,
    this.morphAnimation,
    this.useSharedArtwork = false,
    this.artworkTargetKey,
    this.onArtworkChanged,
    this.onPaletteChanged,
    required this.onDismiss,
    required this.onDismissDragStart,
    required this.onDismissDragUpdate,
    required this.onDismissDragEnd,
    super.key,
  });

  final ServerApi? api;
  final VoidCallback onDismiss;
  final VoidCallback onDismissDragStart;
  final ValueChanged<double> onDismissDragUpdate;
  final ValueChanged<double> onDismissDragEnd;
  final List<MediaQueueItem> queue;
  final int initialIndex;
  final bool resumeExisting;
  final Animation<double>? morphAnimation;
  final bool useSharedArtwork;
  final GlobalKey? artworkTargetKey;
  final ValueChanged<Uint8List?>? onArtworkChanged;
  final ValueChanged<List<Color>?>? onPaletteChanged;

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _secureStorage = FlutterSecureStorage();
  static const double _playerChromeHeight = 332;

  late final PersistentAudioPlayer _persistent;
  late final mpv.PlayerApi _player;
  late final StreamSubscription<mpv.Playlist> _playlistSubscription;
  Uint8List? _artwork;
  String? _artworkKey;
  List<Color>? _artworkPalette;
  ui.Image? _artworkMeshImage;
  static final Map<String, Uint8List> _artworkMeshPixelsCache =
      <String, Uint8List>{};
  static final Map<String, List<Color>> _artworkPaletteCache =
      <String, List<Color>>{};
  int _artworkRequest = 0;
  bool _cached = false;
  bool _artworkLoading = false;
  Set<String> _favorites = <String>{};
  double _trackSwipeDistance = 0;
  bool _trackSwipeActive = false;
  bool _verticalDismissGestureActive = false;
  bool _carouselSkipInFlight = false;
  final List<int> _queuedCarouselSkips = <int>[];
  Completer<void>? _carouselTrackChangeCompleter;
  int _trackChangeDirection = 1;
  late final AnimationController _lyricsController;
  late final AnimationController _carouselSettleController;
  late final AnimationController _posterLyricsFoundController;
  final ValueNotifier<double> _posterRingExpansion = ValueNotifier<double>(0);
  double? _posterHoldOriginalRate;
  String? _posterHoldRateLabel;
  static final LyricsRepository _lyricsRepository = LyricsRepository();
  Map<String, LyricsProviderResult> _lyricsProviderStates = const {};
  LyricsDocument? _activeLyrics;
  String? _lyricsQueryKey;
  bool _lyricsLoading = false;
  bool _lyricsTranslationEnabled = false;
  String? _observedTrackIdentity;
  int _observedQueueIndex = 0;
  int _observedQueueSession = 0;
  String? _carouselSwitcherKey;
  final GlobalKey _lyricsViewportKey = GlobalKey();
  String _configuredPlayerStyle = AppSettings.instance.nowPlayingPlayerStyle;
  bool _audioOutputPanelOpen = false;
  bool _queuePanelOpen = false;
  double _panelDismissDragDistance = 0;
  bool _audioPipelineOpen = false;
  bool _castPickerOpen = false;
  bool _castPickerOpening = false;
  bool _castDiscoveryActive = false;
  List<CastOutputDevice> _castDevices = const <CastOutputDevice>[];
  String? _castConnectingId;
  String? _castMessage;
  Timer? _castPollTimer;
  DateTime? _castScanStartedAt;
  Future<AudioOutputStatus?>? _audioOutputStatusFuture;
  Future<AudioEngineOutputStatus>? _audioEngineOutputFuture;
  Future<AudioTrackMetadata?>? _audioSourceMetadataFuture;

  void _handleDismissDragStart() {
    _verticalDismissGestureActive = true;
    widget.onDismissDragStart();
  }

  void _handleDismissDragEnd(double velocity) {
    _verticalDismissGestureActive = false;
    widget.onDismissDragEnd(velocity);
  }

  bool _handleBackRequest() {
    final expanded = (widget.morphAnimation?.value ?? 0) > 0.001;
    if (!expanded) return false;
    if (_castPickerOpen || _audioPipelineOpen) {
      _closeAudioSubModal();
      return true;
    }
    if (PocketLinkNavigation.shouldCloseAudioOutputPanelOnBack(
      nowPlayingExpanded: expanded,
      audioOutputPanelOpen: _audioOutputPanelOpen,
    )) {
      _closeAudioOutputPanel();
      return true;
    }
    if (_queuePanelOpen) {
      _closeQueuePanel();
      return true;
    }


    if (_lyricsController.value > 0.001) {
      unawaited(_lyricsController.reverse());
      return true;
    }

    widget.onDismiss();
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(AudioOutputStatus.refresh());
    }
  }

  void _onAppSettingsChanged() {
    final next = AppSettings.instance.nowPlayingPlayerStyle;
    if (next == _configuredPlayerStyle) return;
    final wasLyrics = _configuredPlayerStyle == 'lyrics';
    _configuredPlayerStyle = next;
    if (mounted) setState(() {});
    if (next == 'lyrics' && _lyricsController.value < 0.999) {
      unawaited(_lyricsController.forward());
    } else if (wasLyrics && next != 'lyrics' && _lyricsController.value > 0.001) {
      unawaited(_lyricsController.reverse());
    }
  }


  MediaQueueItem get _track =>
      _persistent.presentationItem ??
      widget.queue[widget.initialIndex.clamp(0, widget.queue.length - 1).toInt()];

  BuildContext? get _rootNavigatorContext =>
      PocketLinkNavigation.navigatorKey.currentContext;

  String get _trackIdentity =>
      '${widget.api?.baseUrl ?? 'discover'}|${_track.stableTrackId}';

  String get _trackKey => _trackIdentity;

  String get _trackPositionKey =>
      '${_persistent.queueSession}:${_carouselIndex}:$_trackIdentity';


  String get _favoriteId => '${_track.volume ?? 'internal'}:${_track.path}';

  String get _favoriteStorageKey =>
      'pocketlink.music.favorites.${Uri.encodeComponent(widget.api?.baseUrl ?? 'discover')}';

  String get _legacyFavoriteStorageKey =>
      'homeserver.music.favorites.${Uri.encodeComponent(widget.api?.baseUrl ?? 'discover')}';

  bool get _isFavorite => _favorites.contains(_favoriteId);

  String get _outputDeviceLabel {
    final device = _player.state.output.audioDevice.name.trim();
    final normalized = device.toLowerCase();
    if (device.isEmpty || normalized == 'auto' || normalized == 'default' || normalized == 'automatic') {
      return 'Phone speaker';
    }
    if (normalized.contains('usb')) return 'USB Audio · $device';
    if (normalized.contains('bluetooth')) return 'Bluetooth · $device';
    return device;
  }

  String _friendlyOutputLabel(AudioOutputStatus? status) {
    if (status?.castConnected == true) {
      final name = status?.castDeviceName;
      return name == null || name.isEmpty ? 'Cast connected' : 'Cast connected · $name';
    }
    if (status?.connected == true) {
      final name = status!.deviceName?.trim();
      final route = status.route?.toLowerCase() ?? '';
      final hasName = name != null && name.isNotEmpty;
      if (route.contains('cast')) return hasName ? 'Cast · $name' : 'Cast';
      if (status.isUsbDac) return hasName ? 'USB Audio · $name' : 'USB Audio';
      if (route.contains('bluetooth')) {
        return hasName ? 'Bluetooth · $name' : 'Bluetooth audio';
      }
      if (route.contains('wired') || route.contains('headphone')) {
        return hasName ? name : 'Headphones';
      }
      if (route.contains('speaker') || route.contains('built-in')) {
        return 'This phone';
      }
      if (hasName) return name;
    }
    return _outputDeviceLabel;
  }

  Widget _outputDeviceCaption() => FutureBuilder<AudioOutputStatus?>(
        future: _audioOutputStatusFuture,
        builder: (context, initial) => StreamBuilder<AudioOutputStatus>(
          stream: AudioOutputStatus.changes,
          initialData: initial.data,
          builder: (context, snapshot) => Text(
            _friendlyOutputLabel(snapshot.data),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.68),
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.1,
            ),
          ),
        ),
      );

  String get _fileName {
    final pathName = _track.path.split('/').last;
    final raw = _track.title.trim().isNotEmpty ? _track.title : pathName;
    final dot = raw.lastIndexOf('.');
    final name = (dot > 0 ? raw.substring(0, dot) : raw)
        .replaceAll('_', ' ')
        .trim();
    final artist = _folderName.trim();
    final suffixStart = name.lastIndexOf(' - ');
    if (suffixStart >= 0 &&
        artist.isNotEmpty &&
        name.substring(suffixStart + 3).trim().toLowerCase() ==
            artist.toLowerCase()) {
      return name.substring(0, suffixStart).trim();
    }
    return name;
  }

  String get _folder {
    final separator = _track.path.lastIndexOf('/');
    return separator < 0 ? '' : _track.path.substring(0, separator);
  }

  String get _folderName {
    if (_folder.isNotEmpty) return _folder.split('/').last;
    return _track.volume == null ? 'Internal storage' : 'External storage';
  }

  List<Color> get _trackPalette => _artworkPalette ??
      const <Color>[
        Color(0xFF66513F),
        Color(0xFF55483D),
        Color(0xFF3F3832),
      ];

  Future<List<Color>?> _extractArtworkPalette(
    Uint8List bytes,
    String trackKey,
  ) async {
    final cached = _artworkPaletteCache[trackKey];
    if (cached != null) return cached;
    final palette = await NowPlayingArtworkPalette.extract(bytes);
    if (palette == null) return null;
    _artworkPaletteCache[trackKey] = palette;
    if (_artworkPaletteCache.length > 64) {
      _artworkPaletteCache.remove(_artworkPaletteCache.keys.first);
    }
    return palette;
  }

  Future<Uint8List?> _loadArtworkMeshPixels(Uint8List bytes, String trackKey) async {
    final cached = _artworkMeshPixelsCache[trackKey];
    if (cached != null) return cached;
    final pixels = await NowPlayingArtworkMesh.extractPixels(
      bytes,
      seed: trackKey.hashCode,
    );
    if (pixels == null) return null;
    _artworkMeshPixelsCache[trackKey] = pixels;
    if (_artworkMeshPixelsCache.length > 24) {
      _artworkMeshPixelsCache.remove(_artworkMeshPixelsCache.keys.first);
    }
    return pixels;
  }

  Future<void> _publishArtworkProgressively(
    Uint8List bytes,
    String trackKey,
    int request,
  ) async {
    if (!mounted || request != _artworkRequest) return;

    // Publish the cover before the more expensive palette/mesh processing.
    // This keeps the morph from showing its dark fallback while the ambient
    // texture is still being prepared.
    final cachedPalette = _artworkPaletteCache[trackKey];
    setState(() {
      _artwork = bytes;
      _artworkKey = trackKey;
      // Retain the outgoing palette/mesh until the incoming artwork result is
      // ready. This prevents a temporary metadata/default colour from flashing
      // between two real artwork-derived ambient fields.
      _artworkPalette = cachedPalette ?? _artworkPalette;
    });
    widget.onArtworkChanged?.call(bytes);
    if (cachedPalette != null) widget.onPaletteChanged?.call(cachedPalette);

    // Palette publication and mesh decoding are independent. Publish each
    // as soon as it is ready instead of making the texture wait for palette
    // extraction to finish.
    final paletteFuture = () async {
      final palette = await _extractArtworkPalette(bytes, trackKey);
      if (!mounted || request != _artworkRequest) return;
      if (palette != null && palette != _artworkPalette) {
        setState(() => _artworkPalette = palette);
        widget.onPaletteChanged?.call(palette);
      }
    }();

    final meshFuture = () async {
      final meshPixels = await _loadArtworkMeshPixels(bytes, trackKey);
      if (!mounted || request != _artworkRequest) return;
      ui.Image? meshImage;
      if (meshPixels != null) {
        try {
          meshImage = await NowPlayingArtworkMesh.decode(meshPixels);
        } catch (_) {
          // A failed ambient texture must not discard the already-published cover.
        }
      }
      if (!mounted || request != _artworkRequest) {
        meshImage?.dispose();
        return;
      }

      final replacedMesh = _artworkMeshImage;
      setState(() {
        _artworkMeshImage = meshImage;
      });
      _disposeArtworkMeshAfterFrame(replacedMesh);
    }();

    await Future.wait([paletteFuture, meshFuture]);
  }

  void _disposeArtworkMeshAfterFrame(ui.Image? image) {
    if (image == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
  }

  List<MediaQueueItem> get _carouselQueue =>
      _persistent.queue.isNotEmpty ? _persistent.queue : widget.queue;

  int get _carouselIndex {
    final queue = _carouselQueue;
    final requested = _persistent.queue.isNotEmpty
        ? _persistent.currentIndex
        : widget.initialIndex;
    return queue.isEmpty ? 0 : requested.clamp(0, queue.length - 1).toInt();
  }

  List<Color> _paletteForQueueItem(MediaQueueItem item) {
    final key = '${widget.api?.baseUrl ?? 'discover'}|${item.stableTrackId}';
    return NowPlayingArtworkPalette.forTransition(
      current: _trackPalette,
      cached: _artworkPaletteCache[key],
    );
  }

  Widget _ambientTrackLayer({
    required List<Color> palette,
    required double opacity,
    required bool lyricsMode,
    ui.Image? artworkMesh,
  }) {
    final colors = NowPlayingArtworkPalette.ambientColors(palette);
    final screenSize = MediaQuery.sizeOf(context);
    final artworkSeam =
        (math.min(screenSize.width, screenSize.height * 0.68) /
                screenSize.height)
            .clamp(0.25, 0.78)
            .toDouble();
    return Positioned.fill(
      child: Opacity(
        opacity: opacity.clamp(0.0, 1.0).toDouble(),
        child: RepaintBoundary(
          child: NowPlayingArtworkMeshBackdrop(
            image: artworkMesh,
            fallbackColors: colors,
            seamFraction: artworkSeam,
            lyricsMode: lyricsMode,
          ),
        ),
      ),
    );
  }

  Widget _ambientBackground({bool lyricsMode = false}) {
    final queue = _carouselQueue;
    final index = _carouselIndex;
    // Keep the same cached artwork mesh painted inside the morph and settled screen.
    final width = MediaQuery.sizeOf(context).width;
    return AnimatedBuilder(
      animation: _carouselSettleController,
      builder: (context, _) {
        final drag = _carouselDragOffset(width);
        final towardNext = (-drag / width).clamp(0.0, 1.0).toDouble();
        final towardPrevious = (drag / width).clamp(0.0, 1.0).toDouble();
        final hasPrevious = index > 0;
        final hasNext = index + 1 < queue.length;
        return Stack(
          fit: StackFit.expand,
          children: [
            _ambientTrackLayer(
              palette: _trackPalette,
              opacity: 1,
              lyricsMode: lyricsMode,
              // Keep the previous decoded texture visible until the new
              // track's mesh has finished decoding and atomically replaces it.
              artworkMesh: _artworkMeshImage,
            ),
            if (hasPrevious && towardPrevious > 0)
              _ambientTrackLayer(
                palette: _paletteForQueueItem(queue[index - 1]),
                opacity: towardPrevious,
                lyricsMode: lyricsMode,
              ),
            if (hasNext && towardNext > 0)
              _ambientTrackLayer(
                palette: _paletteForQueueItem(queue[index + 1]),
                opacity: towardNext,
                lyricsMode: lyricsMode,
              ),
          ],
        );
      },
    );
  }

  void _onPersistentPlayerChanged() {
    if (!mounted) return;
    // Queue metadata is published synchronously before the media engine emits
    // its playlist stream. Observe that boundary so old artwork/lyrics cannot
    // survive for an extra engine/network event cycle.
    unawaited(_onTrackChanged());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lyricsController = AnimationController(vsync: this, duration: const Duration(milliseconds: 350), reverseDuration: const Duration(milliseconds: 350));
    PocketLinkNavigation.onNowPlayingBackRequested = _handleBackRequest;
    _carouselSettleController = AnimationController.unbounded(vsync: this, value: 0);
    _posterLyricsFoundController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 820),
      reverseDuration: const Duration(milliseconds: 820),
    );
    AppSettings.instance.addListener(_onAppSettingsChanged);
    if (_configuredPlayerStyle == 'lyrics') _lyricsController.value = 1;
    unawaited(_loadLyricsPreference());
    _persistent = PersistentAudioPlayer.instance;
    _player = _persistent.player;
    _audioOutputStatusFuture = AudioOutputStatus.refresh();
    _observedTrackIdentity = _trackIdentity;
    _observedQueueIndex = _carouselIndex;
    _observedQueueSession = _persistent.queueSession;
    _carouselSwitcherKey = _trackIdentity;
    unawaited(_loadTrackLyrics());
    unawaited(AppLogger.info('Now Playing screen initialized', fields: {
      'instanceId': identityHashCode(this),
      'queueLength': widget.queue.length,
      'initialIndex': widget.initialIndex,
      'resumeExisting': widget.resumeExisting,
      'queueSession': _persistent.queueSession,
      'playerActive': _persistent.isActive,
      'playerIsMusic': _persistent.isMusic,
    }));
    _playlistSubscription = _player.stream.playlist.listen((_) => _onTrackChanged());
    _persistent.addListener(_onPersistentPlayerChanged);
    unawaited(_initialize());
    if (!widget.resumeExisting) unawaited(_openQueue());
  }

  Future<void> _openQueue() async {
    try {
      await _persistent.openQueue(
        api: widget.api,
        queue: widget.queue,
        initialIndex: widget.initialIndex,
        isMusic: true,
      );
      await AppLogger.info('Now Playing queue opened', fields: {
        'queueLength': widget.queue.length,
      });
    } catch (error, stackTrace) {
      await AppLogger.error(
        'Now Playing queue failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) _message('Could not start playback. Check diagnostics for details.');
    }
  }

  Future<void> _initialize() async {
    await Future.wait([
      _loadFavorites(),
      _refreshCacheStatus(),
      _loadArtwork(),
    ]);
  }

  Future<void> _loadFavorites() async {
    try {
      var raw = await _secureStorage.read(key: _favoriteStorageKey);
      if (raw == null) {
        raw = await _secureStorage.read(key: _legacyFavoriteStorageKey);
        if (raw != null) {
          await _secureStorage.write(key: _favoriteStorageKey, value: raw);
        }
      }
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final favorites = decoded.whereType<String>().toSet();
        if (mounted) setState(() => _favorites = favorites);
      }
    } catch (_) {
      // A corrupt local favorites index must not prevent playback.
    }
  }

  Future<void> _toggleFavorite() async {
    final updated = Set<String>.from(_favorites);
    if (!updated.add(_favoriteId)) updated.remove(_favoriteId);
    try {
      await _secureStorage.write(
        key: _favoriteStorageKey,
        value: jsonEncode(updated.toList()),
      );
      if (mounted) setState(() => _favorites = updated);
    } catch (_) {
      _message('Could not save this favorite on the device.');
    }
  }

  Future<void> _refreshCacheStatus() async {
    final api = widget.api;
    if (api == null || _track.isDiscover ||
        _track.streamUrl != null || _track.localPath != null) {
      if (mounted) setState(() => _cached = false);
      return;
    }
    final cached = await OfflineFileCache().find(
      OfflineFileCache().serverId(api),
      _track.volume,
      _track.path,
    );
    if (mounted) setState(() => _cached = cached != null);
  }

  Future<void> _onTrackChanged() async {
    if (!mounted) return;
    final identity = _trackIdentity;
    final nextIndex = _carouselIndex;
    final nextSession = _persistent.queueSession;
    final identityChanged = identity != _observedTrackIdentity;
    final sessionChanged = _observedQueueSession != nextSession;
    final indexDelta = nextIndex - _observedQueueIndex;
    final positionChanged = sessionChanged || indexDelta != 0;

    if (!identityChanged && !positionChanged) {
      // Playlist snapshots can be emitted for decoder/metadata changes.
      // Preserve artwork, palette, and lyrics while the same song is active.
      if (_artwork == null && (_track.artworkUrl?.trim().isNotEmpty ?? false)) {
        unawaited(_loadArtwork());
      }
      return;
    }

    final previousOffset = _trackSwipeActive
        ? _trackSwipeDistance
        : _carouselSettleController.value;
    _observedTrackIdentity = identity;
    _observedQueueIndex = nextIndex;
    _observedQueueSession = nextSession;
    if (!(_carouselTrackChangeCompleter?.isCompleted ?? true)) {
      _carouselTrackChangeCompleter!.complete();
    }
    final requestedDirection = _persistent.takePendingTrackDirection();
    final isAdjacentChange =
        identityChanged && !sessionChanged && indexDelta.abs() == 1;
    // The queue index is authoritative when an adjacent track actually
    // changes. A concurrent automatic advance can otherwise consume a stale
    // manual-skip direction and animate the incoming track from the wrong side.
    final direction = indexDelta == 0
        ? (requestedDirection ?? 1)
        : (indexDelta < 0 ? -1 : 1);

    // A replaced queue invalidates queued button taps from the old queue.
    if (sessionChanged) _queuedCarouselSkips.clear();

    // Adjacent changes use the same three-slot row as a swipe. Non-adjacent
    // queue jumps retain the keyed switcher so the outgoing track can fade.
    if (!isAdjacentChange) _carouselSwitcherKey = identity;
    _carouselSettleController
      ..stop()
      ..value = isAdjacentChange
          ? previousOffset + direction * MediaQuery.sizeOf(context).width
          : 0;

    setState(() {
      _trackSwipeDistance = 0;
      _trackSwipeActive = false;
      _trackChangeDirection = direction;
      if (_audioOutputPanelOpen) _loadAudioOutputSnapshot();
      if (identityChanged) {
        _artwork = null;
        _artworkKey = null;
        // Keep the outgoing ambient palette and mesh visible while the new
        // track's artwork is loading. They are replaced by its sampled data.
        _lyricsQueryKey = null;
        _activeLyrics = null;
        _lyricsProviderStates = const {};
        _lyricsLoading = false;
      }
    });
    if (isAdjacentChange && _carouselSettleController.value != 0) {
      unawaited(_settleCarousel());
    }
    if (identityChanged) {
      _syncPosterLyricsAnimation();
      // Keep the outgoing shared cover mounted until _loadArtwork publishes
      // the incoming track's decoded bytes. A null publication here creates
      // an empty morph card during every track change.
      unawaited(_loadTrackLyrics());
      await Future.wait([
        _refreshCacheStatus(),
        _loadArtwork(),
      ]);
    }
  }

  Future<void> _loadArtwork() async {
    final request = ++_artworkRequest;
    final key = _trackKey;
    if (mounted) setState(() => _artworkLoading = true);
    try {
    if (_track.localPath == null && (_track.artworkUrl?.isNotEmpty ?? false)) {
      try {
        // Match Discover's playback prewarm and TrackArtworkView so all
        // player surfaces resolve the same cached thumbnail bytes.
        final bytes = await DiscoverThumbnailCache.load(
          DiscoverThumbnailCache.urlForSize(_track.artworkUrl!, 640),
        );
        if (!mounted || request != _artworkRequest) return;
        if (bytes != null && bytes.isNotEmpty) {
          await _publishArtworkProgressively(bytes, key, request);
          return;
        }
      } catch (_) {
        // Continue to server folder artwork when a remote thumbnail is unavailable.
      }
    }

    // Discover tracks are remote streams. If their remote thumbnail is
    // unavailable, keep the generated artwork fallback; never probe the
    // PocketLink server using a YouTube video ID as a filesystem path.
    if (_track.isDiscover || _track.streamUrl != null) {
      if (mounted && request == _artworkRequest) {
        setState(() {
          _artwork = null;
          _artworkKey = key;
          // Keep the outgoing artwork palette until valid incoming artwork
          // colours are available. A null publication resets the shared
          // morph surface to its generic fallback during track changes.
        });
      }
      widget.onArtworkChanged?.call(null);
      return;
    }

    if (_track.localPath != null || _folder.isEmpty) {
      if (mounted && request == _artworkRequest) {
        setState(() {
          _artwork = null;
          _artworkKey = key;
        });
      }
      widget.onArtworkChanged?.call(null);
      return;
    }

    // PocketLink currently exposes raw files, not embedded-artwork metadata.
    // Use an existing folder cover file when present; otherwise show the
    // compact artwork fallback rather than a blank full-height region.
    final api = widget.api;
    if (api == null) {
      if (mounted && request == _artworkRequest) {
        setState(() {
          _artwork = null;
          _artworkKey = key;
        });
      }
      widget.onArtworkChanged?.call(null);
      return;
    }
    try {
      final listing = _track.volume == null
          ? await api.listDirectory(_folder)
          : await api.listStorageDirectory(_track.volume!, _folder);
      const candidates = {
        'cover.jpg', 'cover.jpeg', 'cover.png', 'cover.webp',
        'folder.jpg', 'folder.png', 'album.jpg', 'album.png', 'front.jpg',
      };
      FileEntry? cover;
      for (final item in listing.items) {
        if (!item.isDirectory && candidates.contains(item.name.toLowerCase())) {
          cover = item;
          break;
        }
      }
      if (cover != null) {
        final path = '$_folder/${cover.name}';
        final bytes = _track.volume == null
            ? await api.downloadFile(path)
            : await api.downloadStorageFile(_track.volume!, path);
        if (!mounted || request != _artworkRequest) return;
        if (bytes.isNotEmpty) {
          await _publishArtworkProgressively(bytes, key, request);
          return;
        }
      }
    } catch (_) {
      // Artwork is optional; playback must not depend on it.
    }
    if (mounted && request == _artworkRequest) {
      setState(() {
        _artwork = null;
        _artworkKey = key;
      });
      // No cover was found. Keep the last valid artwork-derived palette
      // rather than publishing null and flashing the shared morph fallback.
      widget.onArtworkChanged?.call(null);
    }
    } finally {
      if (mounted && request == _artworkRequest) {
        setState(() => _artworkLoading = false);
      }
    }
  }

  Future<void> _runOption(TrackOptionAction action) async {
    switch (action) {
      case TrackOptionAction.favorite:
        await _toggleFavorite();
        break;
      case TrackOptionAction.download:
        await _downloadTrack();
        break;
      case TrackOptionAction.share:
        await _shareTrack();
        break;
      case TrackOptionAction.playNext:
        await _persistent.enqueue(_track, playNext: true);
        _message('Queued to play next.');
        break;
      case TrackOptionAction.addToQueue:
        await _persistent.enqueue(_track);
        _message('Added to queue.');
        break;
      case TrackOptionAction.showInFolder:
        _showInFolder();
        break;
      case TrackOptionAction.fileInfo:
        _showFileInfo();
        break;
      case TrackOptionAction.sleepTimer:
        await _chooseSleepTimer();
        break;
      case TrackOptionAction.removeFromCache:
        final api = widget.api;
        if (api == null) break;
        await OfflineFileCache().remove(
          OfflineFileCache().serverId(api),
          _track.volume,
          _track.path,
        );
        if (mounted) setState(() => _cached = false);
        _message('Removed from offline cache.');
        break;
    }
  }

  Future<Uint8List> _fileBytes() async {
    if (_track.isDiscover || _track.streamUrl != null) {
      throw StateError('Discover streams are not server files.');
    }
    if (_track.localPath != null) {
      return File(_track.localPath!).readAsBytes();
    }
    final api = widget.api;
    if (api == null) throw StateError('This Discover stream is not a server file.');
    final bytes = _track.volume == null
        ? await api.downloadFile(_track.path)
        : await api.downloadStorageFile(_track.volume!, _track.path);
    if (bytes.isEmpty) throw StateError('The server returned an empty file.');
    return bytes;
  }

  Future<void> _downloadTrack() async {
    if (_track.isDiscover || _track.streamUrl != null) {
      _message('Downloads are unavailable for Discover streams.');
      return;
    }
    if (_track.localPath != null) {
      _message('This track is already stored on this device.');
      return;
    }
    final api = widget.api;
    if (api == null) {
      _message('Downloads are unavailable for Discover streams.');
      return;
    }
    try {
      await DownloadManagerService.instance.enqueueServerFile(
        api: api,
        name: _track.path.split('/').last,
        sourcePath: _track.path,
        volume: _track.volume,
        size: _track.size,
      );
      _message('Added to Downloads.');
    } catch (_) {
      _message('Could not add this track to Downloads.');
    }
  }

  Future<void> _shareTrack() async {
    try {
      final bytes = await _fileBytes();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, name: _track.path.split('/').last)],
          text: _fileName,
        ),
      );
    } catch (_) {
      _message('Could not share this track.');
    }
  }

  Future<int?> _resolveFileSize() async {
    if (_track.isDiscover || _track.streamUrl != null) return null;
    if (_track.size != null) return _track.size;
    if (_track.localPath != null) {
      try {
        return await File(_track.localPath!).length();
      } catch (_) {
        return null;
      }
    }
    final api = widget.api;
    if (api == null) return null;
    try {
      final listing = _track.volume == null
          ? await api.listDirectory(_folder)
          : await api.listStorageDirectory(_track.volume!, _folder);
      final name = _track.path.split('/').last;
      for (final entry in listing.items) {
        if (!entry.isDirectory && entry.name == name) return entry.size;
      }
    } catch (_) {
      // File information remains useful even when the parent folder is offline.
    }
    return null;
  }

  void _showFileInfo() {
    final fileName = _track.path.split('/').last;
    final navigatorContext = _rootNavigatorContext;
    if (navigatorContext == null) return;
    final api = widget.api;
    final isServerFile = !_track.isDiscover &&
        _track.streamUrl == null &&
        api != null;
    // A cached copy can still have a server-backed source path. Prefer the
    // host's original-file metadata whenever that source is reachable.
    final metadataFuture = isServerFile
        ? api.audioTrackMetadata(_track.path, volume: _track.volume)
        : Future<AudioTrackMetadata?>.value(null);
    final fileSizeFuture = _resolveFileSize();
    var outputFuture = AudioOutputStatus.read();
    final engineOutputFuture = AudioEngineOutputStatus.readFromMpvPlayer(_player);

    showModalBottomSheet<void>(
      context: navigatorContext,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.64),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => FutureBuilder<AudioTrackMetadata?>(
        future: metadataFuture,
        builder: (context, metadataSnapshot) {
          final metadata = metadataSnapshot.data;
          final pending =
              metadataSnapshot.connectionState == ConnectionState.waiting;
          String value(String? item) =>
              item == null || item.trim().isEmpty ? '—' : item;
          String durationLabel(int? milliseconds) {
            if (milliseconds == null || milliseconds <= 0) {
              return 'Unavailable';
            }
            final duration = Duration(milliseconds: milliseconds);
            final hours = duration.inHours;
            final minutes = duration.inMinutes.remainder(60);
            final seconds = duration.inSeconds.remainder(60);
            final mm = minutes.toString().padLeft(2, '0');
            final ss = seconds.toString().padLeft(2, '0');
            return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
          }

          Widget sectionTitle(String title) => Padding(
                padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
                child: Text(
                  title.toUpperCase(),
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 10,
                    letterSpacing: 1.15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              );

          final title = value(metadata?.title ?? _track.title);
          final artist = value(metadata?.artist ?? _track.artist);
          final sourceTrack = _player.state.file.currentAudioTrack;
          final decoderParams = _player.state.file.audioParams;
          final sourceSampleRateHz = sourceTrack?.sampleRate;
          final sourceBitrate = sourceTrack?.demuxBitrate;
          final pathExtension = _track.path.contains('.')
              ? _track.path.split('.').last
              : null;
          final playbackFormat = AudioPlaybackFormat.inspect(
            sourceCodec: metadata?.codec ?? metadata?.codecMime ?? sourceTrack?.codec,
            sourceExtension: metadata?.fileExtension ?? pathExtension,
            sourceBitDepth: metadata?.bitDepth,
            sourceSampleRateHz: metadata?.sampleRateHz ?? sourceTrack?.sampleRate,
            sourceChannels: metadata?.channels ?? sourceTrack?.channelCount,
            decoderSampleFormat: decoderParams.format?.mpvValue,
            decoderSampleRateHz: decoderParams.sampleRate,
            decoderChannels: decoderParams.channelCount,
          );
          final details = <Widget>[
            sectionTitle('Audio properties'),
            MediaInfoRow('Container', value(metadata?.fileExtension ?? pathExtension)),
            MediaInfoRow(
              'Codec',
              pending ? 'Reading…' : value(metadata?.codec ?? sourceTrack?.codec),
            ),
            MediaInfoRow('Codec MIME', value(metadata?.codecMime)),
            MediaInfoRow('Source MIME', value(metadata?.sourceMime)),
            MediaInfoRow(
              'Bit depth',
              pending
                  ? 'Reading…'
                  : metadata?.bitDepthLabel ?? 'Unavailable',
            ),
            MediaInfoRow(
              'Sample rate',
              pending
                  ? 'Reading…'
                  : metadata?.sampleRateLabel ??
                      (sourceSampleRateHz == null
                          ? 'Unavailable'
                          : sourceSampleRateHz >= 1000
                              ? '${(sourceSampleRateHz / 1000).toStringAsFixed(sourceSampleRateHz % 1000 == 0 ? 0 : 1)} kHz'
                              : '$sourceSampleRateHz Hz'),
            ),
            MediaInfoRow(
              'Channels',
              (metadata?.channels ?? sourceTrack?.channelCount) == null
                  ? 'Unavailable'
                  : '${metadata?.channels ?? sourceTrack?.channelCount}',
            ),
            MediaInfoRow(
              'Bitrate',
              pending
                  ? 'Reading…'
                  : metadata?.bitrateLabel ??
                      (sourceBitrate == null
                          ? 'Unavailable'
                          : '${(sourceBitrate / 1000).round()} kbps'),
            ),
            MediaInfoRow(
              'Duration',
              durationLabel(metadata?.durationMs ?? _player.state.playback.duration.inMilliseconds),
            ),
            MediaInfoRow('Source encoding', playbackFormat.losslessLabel),
            MediaInfoRow(
              'Hi-res source',
              playbackFormat.isHiResSource == null
                  ? 'Unverified'
                  : playbackFormat.isHiResSource!
                      ? 'Yes'
                      : 'No',
            ),
            MediaInfoRow('Decoder output', playbackFormat.decoderOutputLabel),
            MediaInfoRow('Decoder precision', playbackFormat.decoderPrecisionLabel),
            FutureBuilder<AudioEngineOutputStatus>(
              future: engineOutputFuture,
              builder: (context, snapshot) {
                final engine = snapshot.data;
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const MediaInfoRow('Engine output PCM', 'Reading…');
                }
                if (engine == null) {
                  return const MediaInfoRow('Engine output PCM', 'Unavailable');
                }
                return Column(
                  children: [
                    MediaInfoRow('Audio output driver', value(engine.driver)),
                    MediaInfoRow('Engine output PCM', engine.formatLabel),
                    MediaInfoRow(
                      'Output stage integrity',
                      playbackFormat.outputStageLabel(
                        outputSampleFormat: engine.sampleFormat,
                        outputSampleRateHz: engine.sampleRateHz,
                        outputChannels: engine.channelCount,
                        playbackRate: _player.state.settings.rate,
                        playbackPitch: _player.state.settings.pitch,
                        playerVolume: _player.state.settings.volume,
                      ),
                    ),
                    MediaInfoRow('Engine output device', value(engine.device)),
                  ],
                );
              },
            ),
            sectionTitle('Audio output'),
            FutureBuilder<AudioOutputStatus?>(
              future: outputFuture,
              builder: (context, outputSnapshot) {
                final output = outputSnapshot.data;
                if (outputSnapshot.connectionState == ConnectionState.waiting) {
                  return const MediaInfoRow('Detected output', 'Checking Android audio devices…');
                }
                if (output == null) {
                  return const MediaInfoRow('Detected output', 'Unavailable on this platform');
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MediaInfoRow(
                      'Connected output device',
                      output.connected
                          ? '${output.deviceName ?? output.route ?? 'Audio device'}${output.isUsbDac ? ' (USB DAC; active route unverified)' : ' (active route unverified)'}'
                          : 'No external output detected',
                    ),
                    if (output.connected) ...[
                      Builder(
                        builder: (context) {
                          final recommendation = AudioOutputNegotiation.recommend(
                            source: playbackFormat,
                            output: output,
                          );
                          return Column(
                            children: [
                              MediaInfoRow(
                                'Recommended output format',
                                recommendation.formatLabel,
                              ),
                              MediaInfoRow(
                                'Format negotiation',
                                recommendation.exactBitPerfectProfile
                                    ? 'Exact Android bit-perfect mixer profile advertised; not yet active'
                                    : recommendation.exactSourceMatch
                                        ? 'Source format appears in device capabilities; active output unverified'
                                        : recommendation.explanation,
                              ),
                            ],
                          );
                        },
                      ),
                      MediaInfoRow('Device sample rates', output.sampleRateLabel),
                      MediaInfoRow('Device bit depths', output.bitDepthLabel),
                      MediaInfoRow('Device encodings', output.encodingLabel),
                      MediaInfoRow('Device channel counts', output.channelCountLabel),
                      MediaInfoRow('Bit-perfect mixer profiles', output.bitPerfectProfileLabel),
                    ],
                    MediaInfoRow(
                      'Android expected route',
                      output.expectedDeviceName == null
                          ? 'Unavailable'
                          : '${output.expectedDeviceName}${output.expectedRoute == null ? '' : ' (${output.expectedRoute})'}',
                    ),
                    const MediaInfoRow(
                      'Active playback route',
                      'Not exposed by the current audio engine',
                    ),
                    MediaInfoRow(
                      'Android mixer preference',
                      output.isBitPerfectPreferenceSet
                          ? 'Bit-perfect preference accepted'
                          : 'Default mixer preference',
                    ),
                    const MediaInfoRow('Playback backend', 'mpv_audio_kit / libmpv'),
                    const MediaInfoRow('Negotiated DAC format', 'Not exposed beyond the Android audio HAL'),
                    const MediaInfoRow('Bit-perfect confirmation', 'Not verified at the active output'),
                    if (output.isUsbDac &&
                        output.expectedIsUsbDac &&
                        output.expectedDeviceId == output.deviceId &&
                        output.deviceId != null &&
                        (output.androidApi ?? 0) >= 34)
                      FutureBuilder<AudioEngineOutputStatus>(
                        future: engineOutputFuture,
                        builder: (context, engineSnapshot) {
                          final engine = engineSnapshot.data;
                          if (engine == null ||
                              engine.driver == 'aaudio' ||
                              !playbackFormat.canRequestBitPerfectWith(
                                outputSampleFormat: engine.sampleFormat,
                                outputSampleRateHz: engine.sampleRateHz,
                                outputChannels: engine.channelCount,
                        playbackRate: _player.state.settings.rate,
                        playbackPitch: _player.state.settings.pitch,
                        playerVolume: _player.state.settings.volume,
                              )) {
                            return const SizedBox.shrink();
                          }
                          final encoding =
                              AudioPlaybackFormat.androidPcmEncodingFor(
                            engine.sampleFormat,
                          );
                          if (encoding == null ||
                              !output.supportsBitPerfect(
                                sampleRateHz: engine.sampleRateHz!,
                                encoding: encoding,
                                channelCount: engine.channelCount!,
                              )) {
                            return const SizedBox.shrink();
                          }
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: () async {
                                final result = await AudioOutputStatus.setBitPerfectPreference(
                                  deviceId: output.deviceId!,
                                  sampleRateHz: engine.sampleRateHz!,
                                  encoding: encoding,
                                  channelCount: engine.channelCount!,
                                );
                                if (!sheetContext.mounted) return;
                                ScaffoldMessenger.of(sheetContext).showSnackBar(
                                  SnackBar(content: Text(result.reason)),
                                );
                                setSheetState(() {
                                  outputFuture = AudioOutputStatus.read();
                                });
                              },
                              icon: const Icon(Icons.high_quality_rounded, size: 16),
                              label: const Text('Request Android bit-perfect'),
                            ),
                          );
                        },
                      ),
                    if (output.isUsbDac &&
                        output.deviceId != null &&
                        output.isBitPerfectPreferenceSet)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () async {
                            final result = await AudioOutputStatus.clearBitPerfectPreference(
                              deviceId: output.deviceId!,
                            );
                            if (!sheetContext.mounted) return;
                            ScaffoldMessenger.of(sheetContext).showSnackBar(
                              SnackBar(content: Text(result.reason)),
                            );
                            setSheetState(() {
                              outputFuture = AudioOutputStatus.read();
                            });
                          },
                          child: const Text('Use default mixer'),
                        ),
                      ),
                    const Padding(
                      padding: EdgeInsets.only(top: 6, bottom: 8),
                      child: Text(
                        'Android mixer preference is a request for this app and USB DAC. It does not prove the active player route or delivered PCM format. AAudio output is available as an optional Android driver; native Direct USB is not implemented.',
                        style: TextStyle(color: Colors.white54, fontSize: 11, height: 1.35),
                      ),
                    ),
                  ],
                );
              },
            ),
            sectionTitle('Tags'),
            MediaInfoRow('Album', value(metadata?.album)),
            MediaInfoRow('Album artist', value(metadata?.albumArtist)),
            MediaInfoRow('Genre', value(metadata?.genre)),
            MediaInfoRow('Year', value(metadata?.year)),
            MediaInfoRow('Track', value(metadata?.trackNumber)),
            MediaInfoRow('Disc', value(metadata?.discNumber)),
            sectionTitle('File'),
            FutureBuilder<int?>(
              future: fileSizeFuture,
              builder: (context, sizeSnapshot) => MediaInfoRow(
                'File size',
                metadata?.fileSizeBytes != null
                    ? _formatBytes(metadata!.fileSizeBytes!)
                    : sizeSnapshot.connectionState == ConnectionState.waiting
                        ? 'Reading…'
                        : sizeSnapshot.data == null
                            ? 'Unavailable'
                            : _formatBytes(sizeSnapshot.data!),
              ),
            ),
            MediaInfoRow('Filename', fileName),
            MediaInfoRow('Location', _track.path),
            if (!isServerFile)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'Technical metadata is available for files on a connected PocketLink host.',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ),
            if (isServerFile && !pending && metadata == null)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'The host could not read technical metadata for this file.',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ),
          ];

          return SafeArea(
            top: false,
            child: Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88,
              ),
              decoration: const BoxDecoration(
                color: Color(0xFF1C1C1E),
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                border: Border(
                  top: BorderSide(color: Color(0x20FFFFFF)),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white30,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 18, 12, 14),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: SizedBox(
                            width: 64,
                            height: 64,
                            child: _artwork != null
                                ? Image.memory(
                                    _artwork!,
                                    fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                  )
                                : Container(
                                    color: const Color(0xFF292B31),
                                    alignment: Alignment.center,
                                    child: const Icon(
                                      Icons.music_note_rounded,
                                      color: Colors.white54,
                                      size: 28,
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Track details',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(sheetContext),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Colors.white12),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(18, 2, 18, 24),
                      children: details,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      ),
    );
  }

  Future<void> _chooseSleepTimer() async {
    final navigatorContext = _rootNavigatorContext;
    if (navigatorContext == null) return;
    final minutes = await showModalBottomSheet<int>(
      context: navigatorContext,
      useRootNavigator: true,
      backgroundColor: const Color(0xFF1C1C1E),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Sleep timer', style: TextStyle(color: Colors.white)),
            ),
            for (final value in [15, 30, 45, 60, 90])
              ListTile(
                title: Text('$value minutes', style: const TextStyle(color: Colors.white)),
                onTap: () => Navigator.pop(context, value),
              ),
            if (_persistent.hasSleepTimer)
              ListTile(
                title: const Text('Cancel timer', style: TextStyle(color: Colors.white70)),
                onTap: () => Navigator.pop(context, 0),
              ),
          ],
        ),
      ),
    );
    if (minutes == null) return;
    if (minutes == 0) {
      _persistent.cancelSleepTimer();
      _message('Sleep timer cancelled.');
      return;
    }
    _persistent.schedulePauseAfter(Duration(minutes: minutes));
    _message('Playback will pause in $minutes minutes.');
  }

  void _showInFolder() {
    final api = widget.api;
    if (api == null) {
      _message('Discover tracks do not have a server folder.');
      return;
    }
    final navigator = PocketLinkNavigation.navigatorKey.currentState;
    if (navigator == null) return;
    if (_track.volume == null) {
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => FileManagerScreen(api: api, initialPath: _folder),
      ));
    } else {
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => StorageBrowserScreen(
          api: api,
          initialVolume: _track.volume,
          initialPath: _folder,
        ),
      ));
    }
  }

  Future<void> _toggleShuffle() async {
    try {
      await _player.setShuffle(!_player.state.playback.shuffle);
    } catch (_) {
      _message('Could not change shuffle mode.');
    }
  }

  Future<void> _cycleRepeat() async {
    final next = switch (_player.state.playback.loop) {
      mpv.Loop.off => mpv.Loop.playlist,
      mpv.Loop.playlist => mpv.Loop.file,
      mpv.Loop.file => mpv.Loop.off,
    };
    try {
      await _player.setLoop(next);
    } catch (_) {
      _message('Could not change repeat mode.');
    }
  }

  Future<void> _showQueue() async {
    if (!mounted || _queuePanelOpen) return;
    setState(() => _queuePanelOpen = true);
  }

  void _startPanelDismissDrag() {
    _panelDismissDragDistance = 0;
  }

  void _updatePanelDismissDrag(DragUpdateDetails details) {
    if (details.delta.dy > 0) {
      _panelDismissDragDistance += details.delta.dy;
    }
  }

  void _endPanelDismissDrag(DragEndDetails details, VoidCallback dismiss) {
    final shouldDismiss = _panelDismissDragDistance >= 56 ||
        details.velocity.pixelsPerSecond.dy >= 650;
    _panelDismissDragDistance = 0;
    if (shouldDismiss) dismiss();
  }

  void _closeQueuePanel() {
    if (!mounted || !_queuePanelOpen) return;
    setState(() => _queuePanelOpen = false);
  }

  Widget _queuePanel() {
    if (!_queuePanelOpen) return const SizedBox.shrink();
    final queue = _persistent.queue;
    return Positioned.fill(
      child: Material(
        color: Colors.black.withValues(alpha: 0.42),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _closeQueuePanel,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.65,
                  ),
                  child: GlassSheet(
                    enableBlur: true,
                    fillOpacity: 0.48,
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onVerticalDragStart: (_) => _startPanelDismissDrag(),
                          onVerticalDragUpdate: _updatePanelDismissDrag,
                          onVerticalDragEnd: (details) =>
                              _endPanelDismissDrag(details, _closeQueuePanel),
                          child: SizedBox(
                            width: double.infinity,
                            height: 36,
                            child: Center(
                              child: Container(
                                width: 38,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.34),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Up next',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 18,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Flexible(
                          child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: queue.length,
                            itemBuilder: (context, index) {
                              final item = queue[index];
                              final current = index == _persistent.currentIndex;
                              return ListTile(
                                leading: Icon(
                                  current
                                      ? Icons.equalizer_rounded
                                      : Icons.music_note_rounded,
                                  color: current ? Colors.white : Colors.white54,
                                ),
                                title: Text(
                                  item.title.replaceAll('_', ' '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white),
                                ),
                                subtitle: Text(
                                  item.path,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white38),
                                ),
                                onTap: () {
                                  _closeQueuePanel();
                                  _player.jump(index);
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
            ),
          ),
        ),
      ),
    );
  }

  void _showStatsForNerds() {
    const surfaceColor = Color(0xFF171717);
    final accentColor = Theme.of(context).colorScheme.primary;
    final navigatorContext = _rootNavigatorContext;
    if (navigatorContext == null) return;
    showModalBottomSheet<void>(
      context: navigatorContext,
      useRootNavigator: true,
      backgroundColor: surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Icon(Icons.query_stats_rounded, color: accentColor),
                  const SizedBox(width: 10),
                  Text(
                    'Stats for nerds',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              StreamBuilder<mpv.MpvTrack?>(
                stream: _player.stream.currentAudioTrack,
                initialData: _player.state.file.currentAudioTrack,
                builder: (context, trackSnapshot) {
                  final audioTrack = trackSnapshot.data ?? _player.state.file.currentAudioTrack;
                  return StreamBuilder<double?>(
                    stream: _player.stream.audioBitrate,
                    initialData: _player.state.file.audioBitrate,
                    builder: (context, bitrateSnapshot) =>
                        StreamBuilder<mpv.AudioParams>(
                      stream: _player.stream.audioParams,
                      initialData: _player.state.file.audioParams,
                      builder: (context, paramsSnapshot) {
                        final trackBitrate = audioTrack?.demuxBitrate;
                        final streamBitrate = bitrateSnapshot.data ??
                            _player.state.file.audioBitrate;
                        final bitrate = _formatBitrate(
                          trackBitrate != null && trackBitrate > 0
                              ? trackBitrate.toDouble()
                              : streamBitrate,
                        );
                        final sourceSampleRate = audioTrack?.sampleRate;
                        final outputSampleRate = paramsSnapshot.data?.sampleRate ??
                            _player.state.file.audioParams.sampleRate;
                        final sampleRate = sourceSampleRate != null &&
                                sourceSampleRate > 0
                            ? _formatSampleRate(sourceSampleRate)
                            : outputSampleRate != null && outputSampleRate > 0
                                ? '${_formatSampleRate(outputSampleRate)} (output)'
                                : 'Not available';
                        final rawCodec = audioTrack?.codec?.trim();
                        final codec = rawCodec == null || rawCodec.isEmpty
                            ? 'Not available'
                            : rawCodec.toUpperCase();

                        return Column(
                          children: [
                            MediaInfoRow('Codec', codec),
                            const Divider(height: 18, color: Colors.white12),
                            MediaInfoRow('Bitrate', bitrate),
                            const Divider(height: 18, color: Colors.white12),
                            MediaInfoRow('Sample rate', sampleRate),
                          ],
                        );
                      },
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
              const Text(
                'Values are reported by the media source. Some files and streams do not provide every detail.',
                style: TextStyle(color: Colors.white38, fontSize: 11, height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatBitrate(double? bitsPerSecond) {
    if (bitsPerSecond == null ||
        !bitsPerSecond.isFinite ||
        bitsPerSecond <= 0) {
      return 'Not available';
    }
    if (bitsPerSecond >= 1000000) {
      return '${(bitsPerSecond / 1000000).toStringAsFixed(2)} Mbps';
    }
    final kilobitsPerSecond = bitsPerSecond / 1000;
    final precision =
        kilobitsPerSecond == kilobitsPerSecond.roundToDouble() ? 0 : 1;
    return '${kilobitsPerSecond.toStringAsFixed(precision)} kbps';
  }

  String _formatSampleRate(int sampleRate) {
    final kilohertz = sampleRate / 1000;
    final precision = kilohertz == kilohertz.roundToDouble() ? 0 : 1;
    return '${kilohertz.toStringAsFixed(precision)} kHz';
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = bytes / 1024;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(1)} ${units[unit]}';
  }

  Widget _frostedCircle({
    required Widget child,
    required BorderRadius radius,
    double intensity = 1,
  }) {
    final transitioning = widget.morphAnimation != null &&
        widget.morphAnimation!.value < 1.0;
    return GlassSurface(
      tier: GlassTier.standard,
      radius: radius,
      intensity: intensity,
      fillOpacity: 0.16,
      enableBlur: !transitioning,
      expandProgress: transitioning ? 0.5 : 1.0,
      child: child,
    );
  }

  Widget _moreMenuButton({double contentOpacity = 1}) => SizedBox(
        width: 38,
        height: 38,
        child: _frostedCircle(
          radius: BorderRadius.circular(20),
          intensity: contentOpacity,
          child: SmokedGlassPopoverMenu<String>(
            tooltip: 'More playback options',
            items: [
              const SmokedGlassPopoverMenuItem(value: 'queue', label: 'Queue', icon: Icons.queue_music_rounded),
              const SmokedGlassPopoverMenuItem(value: 'shuffle', label: 'Shuffle', icon: Icons.shuffle_rounded),
              const SmokedGlassPopoverMenuItem(value: 'repeat', label: 'Repeat', icon: Icons.repeat_rounded),
              if (widget.api != null || _track.localPath != null)
                const SmokedGlassPopoverMenuItem(value: 'share', label: 'Share', icon: Icons.ios_share_rounded, dividerBefore: true),
              const SmokedGlassPopoverMenuItem(value: 'play_next', label: 'Play next', icon: Icons.skip_next_rounded),
              const SmokedGlassPopoverMenuItem(value: 'add_queue', label: 'Add to queue', icon: Icons.playlist_add_rounded),
              if (widget.api != null)
                const SmokedGlassPopoverMenuItem(value: 'show_folder', label: 'Show in folder', icon: Icons.folder_open_rounded),
              if (widget.api != null || _track.localPath != null)
                const SmokedGlassPopoverMenuItem(value: 'file_info', label: 'File info', icon: Icons.info_outline_rounded),
              const SmokedGlassPopoverMenuItem(value: 'audio_output', label: 'Audio output', icon: Icons.volume_up_rounded),
              const SmokedGlassPopoverMenuItem(value: 'sleep_timer', label: 'Sleep timer', icon: Icons.bedtime_outlined),
              if (widget.api != null)
                const SmokedGlassPopoverMenuItem(value: 'download', label: 'Download track', icon: Icons.download_rounded),
              if (_cached)
                const SmokedGlassPopoverMenuItem(value: 'remove_cache', label: 'Remove from cache', icon: Icons.delete_sweep_outlined, destructive: true),
              if (AppSettings.instance.showStatsForNerds)
                const SmokedGlassPopoverMenuItem(value: 'stats', label: 'Stats for nerds', icon: Icons.query_stats_rounded, dividerBefore: true),
            ],
            onSelected: (value) {
              switch (value) {
                case 'queue': unawaited(_showQueue()); break;
                case 'shuffle': unawaited(_toggleShuffle()); break;
                case 'repeat': unawaited(_cycleRepeat()); break;
                case 'share': unawaited(_runOption(TrackOptionAction.share)); break;
                case 'play_next': unawaited(_runOption(TrackOptionAction.playNext)); break;
                case 'add_queue': unawaited(_runOption(TrackOptionAction.addToQueue)); break;
                case 'show_folder': unawaited(_runOption(TrackOptionAction.showInFolder)); break;
                case 'file_info': unawaited(_runOption(TrackOptionAction.fileInfo)); break;
                case 'audio_output': unawaited(_showAudioOutput()); break;
                case 'sleep_timer': unawaited(_runOption(TrackOptionAction.sleepTimer)); break;
                case 'download': unawaited(_runOption(TrackOptionAction.download)); break;
                case 'remove_cache': unawaited(_runOption(TrackOptionAction.removeFromCache)); break;
                case 'stats': _showStatsForNerds(); break;
              }
            },
            child: Opacity(
              opacity: contentOpacity,
              child: const SizedBox(
                width: 38,
                height: 38,
                child: Icon(Icons.more_horiz_rounded, color: Colors.white, size: 20),
              ),
            ),
          ),
        ),
      );


  Widget _roundAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color foreground = Colors.white,
    double contentOpacity = 1,
  }) {
    return SizedBox(
      width: 38,
      height: 38,
      child: _frostedCircle(
        radius: BorderRadius.circular(20),
        intensity: contentOpacity,
        child: Opacity(
          opacity: contentOpacity,
          child: IconButton(
          tooltip: tooltip,
          onPressed: onTap,
          padding: EdgeInsets.zero,
          iconSize: 19,
          style: IconButton.styleFrom(
            fixedSize: const Size(38, 38),
            shape: const CircleBorder(),
            backgroundColor: Colors.transparent,
            foregroundColor: foreground,
          ),
          icon: Icon(icon),
          ),
        ),
      ),
    );
  }

  Widget _timeline() => StreamBuilder<Duration>(
    stream: _player.stream.position,
    initialData: _player.state.playback.position,
    builder: (context, positionSnapshot) => StreamBuilder<Duration>(
      stream: _player.stream.duration,
      initialData: _player.state.playback.duration,
      builder: (context, durationSnapshot) => StreamBuilder<Duration>(
        stream: _player.stream.buffer,
        initialData: _player.state.network.buffer,
        builder: (context, bufferSnapshot) => StreamBuilder<bool>(
          stream: _player.stream.buffering,
          initialData: _player.state.network.buffering,
          builder: (context, bufferingSnapshot) => StreamBuilder<bool>(
            stream: _player.stream.playWhenReady,
            initialData: _player.state.playback.playWhenReady,
            builder: (context, playingSnapshot) {
              final duration = durationSnapshot.data ?? Duration.zero;
              final position = duration > Duration.zero
                  ? positionSnapshot.data ?? Duration.zero
                  : Duration.zero;
              return AnimatedBuilder(
                animation: AppSettings.instance,
                builder: (context, _) => NowPlayingScrubber(
                  style: NowPlayingScrubberStyle.appleCapsule,
                  position: position,
                  duration: duration,
                  bufferedPosition: bufferSnapshot.data ?? Duration.zero,
                  isPlaying: playingSnapshot.data ?? false,
                  isBuffering: bufferingSnapshot.data ?? false,
                  onSeek: (value) => unawaited(_persistent.seek(value)),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _transport() => NowPlayingTransportControls(
        playing: _player.stream.playWhenReady,
        initialPlaying: _player.state.playback.playWhenReady,
        selectionLoading: () => _persistent.isSelectionLoading,
        hasMultipleTracks: () => _persistent.queue.length > 1,
        onPrevious: () => unawaited(_requestTrackSkip(-1)),
        onPlayPause: _persistent.togglePlayback,
        onNext: () => unawaited(_requestTrackSkip(1)),
        previousKey: PocketLinkNavigation.nowPlayingPreviousKey,
        playKey: PocketLinkNavigation.nowPlayingPlayKey,
        nextKey: PocketLinkNavigation.nowPlayingNextKey,
      );

  Widget _bottomUtilities({bool lyricsActive = false}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Center(
                child: _utilityButton(
                  icon: SizedBox(
                    width: 44,
                    height: 44,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 23,
                          color: Colors.white.withValues(
                            alpha: lyricsActive ? 1 : 0.82,
                          ),
                        ),
                        Positioned(
                          top: 10,
                          child: Text(
                            '”',
                            style: TextStyle(
                              color: Colors.white.withValues(
                                alpha: lyricsActive ? 1 : 0.88,
                              ),
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              height: 1,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  label: 'Lyrics',
                  onTap: () => unawaited(_showTrackLyrics()),
                ),
              ),
            ),
            Expanded(
              child: Center(child: _audioOutputUtilityButton()),
            ),
            Expanded(
              child: Center(
                child: _utilityButton(
                  icon: Icon(
                    Icons.format_list_bulleted_rounded,
                    size: 23,
                    color: Colors.white.withValues(alpha: 0.82),
                  ),
                  label: 'Queue',
                  onTap: _showQueue,
                ),
              ),
            ),
          ],
        ),
      );

  IconData? _audioOutputIcon(AudioOutputStatus? status) {
    if (status?.castConnected == true) return Icons.cast_rounded;
    final route = status?.route?.toLowerCase() ?? '';
    final device = (status?.deviceName ??
            _player.state.output.audioDevice.name)
        .toLowerCase();
    if (route.contains('cast') || device.contains('cast')) {
      return Icons.cast_rounded;
    }
    if (route.contains('speaker') ||
        route.contains('built-in') ||
        device.contains('this phone')) {
      return Icons.smartphone_rounded;
    }
    if (status?.isUsbDac == true ||
        route.contains('usb') ||
        device.contains('usb')) {
      return Icons.usb_rounded;
    }
    if (route.contains('bluetooth') || device.contains('bluetooth')) {
      return Icons.bluetooth_audio_rounded;
    }
    if (route.contains('wired') ||
        route.contains('headphone') ||
        device.contains('headphone')) {
      return Icons.headphones_rounded;
    }
    return null;
  }

  Widget _audioOutputUtilityButton() =>
      FutureBuilder<AudioOutputStatus?>(
        future: _audioOutputStatusFuture,
        builder: (context, initial) => StreamBuilder<AudioOutputStatus>(
          stream: AudioOutputStatus.changes,
          initialData: initial.data,
          builder: (context, snapshot) {
            final icon = _audioOutputIcon(snapshot.data);
            return _utilityButton(
              icon: icon == null
                  ? _ConcentricOutputIcon(
                      color: Colors.white.withValues(alpha: 0.82),
                    )
                  : Icon(
                      icon,
                      size: 23,
                      color: Colors.white.withValues(alpha: 0.82),
                    ),
              label: 'Audio Output',
              onTap: _showAudioOutput,
            );
          },
        ),
      );

  Widget _utilityButton({
    required Widget icon,
    required String label,
    required VoidCallback onTap,
  }) => Tooltip(
        message: label,
        child: TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            foregroundColor: Colors.white70,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(child: icon),
          ),
        ),
      );

  Future<void> _showTrackLyrics() async {
    if (!mounted) return;

    // Toggle from the visible state rather than AnimationStatus. A system
    // Back gesture can interrupt an in-flight transition, leaving status as
    // reverse/forward while the controller is already near the opposite end.
    if (_lyricsController.value >= 0.5) {
      await _lyricsController.reverse();
      return;
    }

    // Start the visual transition immediately; lyric lookup runs alongside it.
    unawaited(_lyricsController.forward());
    await _loadTrackLyrics();
  }

  Future<void> _loadLyricsPreference() async {
    try {
      final value = await _secureStorage.read(key: 'pocketlink.lyrics.translation.enabled');
      if (mounted) setState(() => _lyricsTranslationEnabled = value == 'true');
    } catch (_) {}
  }

  void _syncPosterLyricsAnimation() {
    final hasSyncedLyrics =
        _activeLyrics?.synced == true && _activeLyrics!.lines.isNotEmpty;
    if (hasSyncedLyrics) {
      _posterLyricsFoundController.forward();
    } else {
      _posterLyricsFoundController.reverse();
    }
  }

  Future<void> _loadTrackLyrics({bool retry = false}) async {
    final query = LyricsTrackQuery(track: _track, api: widget.api);
    if (retry) {
      _lyricsRepository.cancel(query.key);
      if (mounted) {
        setState(() {
          _lyricsProviderStates = const {};
          _activeLyrics = null;
          _lyricsLoading = false;
        });
      }
      _syncPosterLyricsAnimation();
    }
    if (_lyricsQueryKey == query.key &&
        (_lyricsLoading || _activeLyrics != null || _lyricsProviderStates.isNotEmpty)) {
      return;
    }

    final cachedStates = _lyricsRepository.resultsFor(query.key);
    final cachedDocument = _lyricsRepository.current(query.key);
    final hasCompletedCache = cachedStates.isNotEmpty &&
        cachedStates.values.every((value) => value.status != LyricsLookupStatus.loading);
    setState(() {
      _lyricsQueryKey = query.key;
      // Keep an already-resolved lyric document visible when other providers
      // are still enriching the cache in the background after a sheet reopen.
      _lyricsLoading = !hasCompletedCache && cachedDocument == null;
      _activeLyrics = cachedDocument;
      _lyricsProviderStates = cachedStates;
      if (_lyricsProviderStates.isEmpty) {
        _lyricsProviderStates = {
          for (final provider in _lyricsRepository.providers)
            provider.id: const LyricsProviderResult(LyricsLookupStatus.loading),
        };
      }
    });
    _syncPosterLyricsAnimation();
    try {
      final states = await _lyricsRepository.lookup(query, onUpdate: (next) {
        if (!mounted || _lyricsQueryKey != query.key) return;
        final active = _lyricsRepository.current(query.key);
        setState(() {
          _lyricsProviderStates = next;
          if (active != null) _activeLyrics = active;
        });
        _syncPosterLyricsAnimation();
      });
      if (!mounted || _lyricsQueryKey != query.key) return;
      setState(() {
        _lyricsProviderStates = states;
        _activeLyrics = _lyricsRepository.current(query.key);
        _lyricsLoading = false;
      });
      _syncPosterLyricsAnimation();
    } catch (_) {
      if (mounted && _lyricsQueryKey == query.key) {
        setState(() => _lyricsLoading = false);
        _message('Could not load lyrics from available providers.');
      }
    }
  }

  Future<void> _chooseLyricsProvider() async {
    final key = _lyricsQueryKey;
    if (key == null) return;
    final selected = await showLyricsProviderSheet(
      context,
      providers: _lyricsRepository.providers,
      results: _lyricsProviderStates,
      activeProvider: _activeLyrics?.providerId,
    );
    if (selected == null || !mounted) return;
    final document = _lyricsRepository.select(key, selected);
    if (document != null) {
      setState(() => _activeLyrics = document);
      _syncPosterLyricsAnimation();
    }
  }

  Future<void> _toggleLyricsTranslation() async {
    final next = !_lyricsTranslationEnabled;
    setState(() => _lyricsTranslationEnabled = next);
    try {
      await _secureStorage.write(key: 'pocketlink.lyrics.translation.enabled', value: next.toString());
    } catch (_) {
      if (mounted) _message('Could not save the lyrics display preference.');
    }
    if (mounted) {
      _message(next
          ? 'Translation is enabled when a translated lyric source is available.'
          : 'Original lyrics displayed.');
    }
  }

  Widget _lyricsArtwork(double progress) {
    final hasArtwork = _artwork != null && _artworkKey == _trackKey;
    final palette = _trackPalette;
    final image = hasArtwork
        ? Image.memory(_artwork!, cacheWidth: 544, cacheHeight: 544, fit: BoxFit.cover, gaplessPlayback: true)
        : DecoratedBox(
            decoration: BoxDecoration(gradient: LinearGradient(colors: [palette[0], palette[1], palette[2]])),
            child: const Center(child: Icon(Icons.music_note_rounded, color: Colors.white, size: 34)),
          );
    return ClipRRect(
      borderRadius: BorderRadius.lerp(
        BorderRadius.circular(26),
        BorderRadius.circular(8),
        progress,
      )!,
      child: progress < 0.98
          ? ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.white, Colors.white, Colors.transparent],
                stops: [0, 0.58, 1],
              ).createShader(bounds),
              child: image,
            )
          : image,
    );
  }

  Widget _lyricsMode(double progress) {
    return NowPlayingLyricsMode(
      progress: progress,
      background: _ambientBackground(lyricsMode: true),
      artwork: _lyricsArtwork(progress),
      trackTitle: _fileName,
      artistLabel: resolveMediaArtist(artist: _track.artist, title: _track.title, path: _track.path, fallback: _folderName),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _roundAction(
            icon: _isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
            tooltip: 'Favorite',
            foreground: _isFavorite ? const Color(0xFFFFD66B) : Colors.white,
            onTap: () => unawaited(_toggleFavorite()),
            contentOpacity: progress,
          ),
          const SizedBox(width: 10),
          _moreMenuButton(contentOpacity: progress),
        ],
      ),
      onClose: () => unawaited(_showTrackLyrics()),
      lyricsContent: StreamBuilder<Duration>(
        stream: _player.stream.position,
        initialData: _player.state.playback.position,
        builder: (context, snapshot) => LyricsViewport(
          key: _lyricsViewportKey,
          document: _activeLyrics,
          position: snapshot.data ?? Duration.zero,
          loading: _lyricsLoading,
          results: _lyricsProviderStates,
          providers: _lyricsRepository.providers,
          onSeek: (position) => unawaited(_persistent.seek(position)),
          onChooseProvider: _chooseLyricsProvider,
          onToggleTranslation: _toggleLyricsTranslation,
          onRetry: () => unawaited(_loadTrackLyrics(retry: true)),
          translationEnabled: _lyricsTranslationEnabled,
        ),
      ),
      providerLabel: _activeLyrics == null ? '' : 'Lyrics by ${_activeLyrics!.providerName}',
      onChooseProvider: _chooseLyricsProvider,
      translationControl: LyricsTranslationControlPill(
        translationEnabled: _lyricsTranslationEnabled,
        onChooseProvider: _chooseLyricsProvider,
        onToggleTranslation: _toggleLyricsTranslation,
      ),
      footer: const SizedBox(height: _playerChromeHeight + 12),
    );
  }

  double _carouselDragOffset(double width) {
    final distance = _trackSwipeActive
        ? _trackSwipeDistance
        : _carouselSettleController.value;
    final index = _carouselIndex;
    final atBoundary = (distance > 0 && index == 0) ||
        (distance < 0 && index >= _carouselQueue.length - 1);
    final resisted = atBoundary ? distance * 0.3 : distance;
    return resisted.clamp(-width, width).toDouble();
  }

  Future<void> _settleCarousel({
    double velocity = 0,
    double target = 0,
  }) async {
    final start = _trackSwipeActive
        ? _trackSwipeDistance
        : _carouselSettleController.value;
    _carouselSettleController
      ..stop()
      ..value = start;
    if (mounted) {
      setState(() {
        _trackSwipeDistance = 0;
        _trackSwipeActive = false;
      });
    }
    try {
      await _carouselSettleController.animateWith(
        SpringSimulation(
          const SpringDescription(mass: 1, stiffness: 324, damping: 36),
          start,
          target,
          velocity.clamp(-5000.0, 5000.0),
        ),
      ).orCancel;
      if (target == 0 && mounted) _carouselSettleController.value = 0;
    } on TickerCanceled {
      // A confirmed track change resets the row to the new song's center.
    }
  }

  Future<void> _requestTrackSkip(int direction, {double velocity = 0}) async {
    if (!_persistent.isActive) return;
    if (_carouselSkipInFlight) {
      _queuedCarouselSkips.add(direction);
      return;
    }
    final queue = _carouselQueue;
    final index = _carouselIndex;
    final targetIndex = index + direction;
    if (targetIndex < 0 || targetIndex >= queue.length) return;

    _carouselSkipInFlight = true;
    final previousPosition = _trackPositionKey;
    final width = MediaQuery.sizeOf(context).width;
    final signedVelocity = direction > 0
        ? velocity.clamp(-5000.0, 0.0).toDouble()
        : velocity.clamp(0.0, 5000.0).toDouble();
    final trackChanged = Completer<void>();
    _carouselTrackChangeCompleter = trackChanged;
    try {
      await _settleCarousel(
        velocity: signedVelocity,
        target: -direction * width,
      );
      if (!mounted || _trackPositionKey != previousPosition) return;
      if (direction > 0) {
        await _persistent.skipToNext();
      } else {
        await _persistent.skipToPrevious();
      }
      await Future.any<void>([
        trackChanged.future,
        Future<void>.delayed(const Duration(milliseconds: 1200)),
      ]);
      if (!mounted) return;
      if (_trackPositionKey == previousPosition) await _settleCarousel();
    } catch (error, stackTrace) {
      await AppLogger.error(
        'Now Playing carousel skip failed',
        category: 'media',
        component: 'now_playing_carousel',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        await _settleCarousel();
        _message('Could not change track.');
      }
    } finally {
      if (identical(_carouselTrackChangeCompleter, trackChanged)) {
        _carouselTrackChangeCompleter = null;
      }
      _carouselSkipInFlight = false;
      if (mounted && _queuedCarouselSkips.isNotEmpty) {
        final queuedDirection = _queuedCarouselSkips.removeAt(0);
        unawaited(_requestTrackSkip(queuedDirection));
      }
    }
  }

  Widget _trackTransition({
    required Widget child,
    required String key,
    bool followDrag = true,
  }) {
    return AnimatedBuilder(
      animation: _carouselSettleController,
      builder: (context, _) {
        final direction = _trackChangeDirection.toDouble();
        final screenWidth = MediaQuery.sizeOf(context).width;
        final dragProgress = !followDrag || screenWidth <= 0
            ? 0.0
            : (_carouselDragOffset(screenWidth) / screenWidth)
                .clamp(-0.42, 0.42)
                .toDouble();
        final metadataOpacity = (1 - dragProgress.abs() * 1.5)
            .clamp(0.0, 1.0)
            .toDouble();
        return Transform.translate(
          offset: Offset(dragProgress * screenWidth * 0.75, 0),
          child: Opacity(
            opacity: metadataOpacity,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 420),
              reverseDuration: const Duration(milliseconds: 360),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                final slide = Tween<Offset>(
                  begin: Offset(direction, 0),
                  end: Offset.zero,
                ).animate(animation);
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(position: slide, child: child),
                );
              },
              child: KeyedSubtree(key: ValueKey(key), child: child),
            ),
          ),
        );
      },
    );
  }

  Widget _artworkCarousel() {
    final queue = _persistent.queue.isNotEmpty ? _persistent.queue : widget.queue;
    final requestedIndex = _persistent.queue.isNotEmpty
        ? _persistent.currentIndex
        : widget.initialIndex;
    final index = queue.isEmpty
        ? 0
        : requestedIndex.clamp(0, queue.length - 1).toInt();
    final screenSize = MediaQuery.sizeOf(context);
    final width = screenSize.width;
    final artworkExtent = math.min(width, screenSize.height * 0.68).toDouble();
    final drag = _carouselDragOffset(width);

    Widget slot(MediaQueueItem item, {bool current = false}) {
      // Keep the outgoing artwork palette on uncached tracks while their
      // covers load. A metadata-hash fallback can be vivid emerald and flash
      // across the large artwork surface during Next/Previous/swipe.
      final palette = _paletteForQueueItem(item);
      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: artworkExtent,
          height: artworkExtent,
          child: Stack(
            fit: StackFit.expand,
            children: [
              TrackArtworkView(
                bytes: current && _artworkKey == _trackKey ? _artwork : null,
                artworkUrl: item.artworkUrl,
                fallbackColors: palette,
                fallbackIconSize: 92,
                cacheWidth: 640,
                fallbackAlignment: const Alignment(0, -0.42),
                fit: BoxFit.cover,
              ),
              if (current && _artworkLoading)
                Positioned.fill(
                  child: PocketLinkSkeleton(
                    child: ColoredBox(color: Colors.white.withValues(alpha: 0.12)),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    Widget page(
      MediaQueueItem item, {
      required double offset,
      bool current = false,
    }) {
      return Positioned(
        left: offset,
        top: 0,
        bottom: 0,
        width: width,
        child: ClipRect(
          child: Transform.translate(
            // Mochy's cover pages move at full speed while their pictures
            // drift at 30%, creating depth without exposing adjacent pages.
            offset: Offset(-offset * 0.3, 0),
            child: slot(item, current: current),
          ),
        ),
      );
    }

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (index > 0)
            page(queue[index - 1], offset: -width + drag),
          if (index + 1 < queue.length)
            page(queue[index + 1], offset: width + drag),
          page(_track, offset: drag, current: true),
        ],
      ),
    );
  }

  String _queueItemTitle(MediaQueueItem item) {
    final pathName = item.path.split('/').last;
    final raw = item.title.trim().isNotEmpty ? item.title : pathName;
    final dot = raw.lastIndexOf('.');
    return (dot > 0 ? raw.substring(0, dot) : raw)
        .replaceAll('_', ' ')
        .trim();
  }

  String _queueItemArtist(MediaQueueItem item) {
    final separator = item.path.lastIndexOf('/');
    final folder = separator > 0
        ? item.path.substring(0, separator).split('/').last
        : 'Music';
    return resolveMediaArtist(
      artist: item.artist,
      title: item.title,
      path: item.path,
      fallback: folder,
    );
  }

  Widget _metadataTextForItem(MediaQueueItem item, {required bool current}) {
    final title = current ? _fileName : _queueItemTitle(item);
    final artist = _queueItemArtist(item);
    const titleStyle = TextStyle(
      color: Colors.white,
      fontSize: 22,
      height: 1.18,
      fontWeight: FontWeight.w700,
    );
    final artistStyle = TextStyle(
      color: Colors.white.withValues(alpha: 0.72),
      fontSize: 16,
      height: 1.2,
      fontWeight: FontWeight.w400,
    );
    return SizedBox(
      width: double.infinity,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (current)
            AnimatedBuilder(
              animation: widget.morphAnimation ??
                  const AlwaysStoppedAnimation<double>(1),
              builder: (context, _) => _ArtworkTitleMarquee(
                text: title,
                style: titleStyle,
                enabled: (widget.morphAnimation?.value ?? 1.0) >= 0.99,
              ),
            )
          else
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: titleStyle,
            ),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final painter = TextPainter(
                text: TextSpan(text: artist, style: artistStyle),
                maxLines: 1,
                textDirection: Directionality.of(context),
              )..layout(maxWidth: constraints.maxWidth);
              final text = Text(
                artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: artistStyle,
              );
              if (!painter.didExceedMaxLines &&
                  painter.width <= constraints.maxWidth) {
                return text;
              }
              return ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) => const LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Colors.transparent,
                    Colors.white,
                    Colors.white,
                    Colors.transparent,
                  ],
                  stops: [0, 0.06, 0.90, 1],
                ).createShader(bounds),
                child: text,
              );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _metadataCarouselText() {
    final queue = _carouselQueue;
    final index = _carouselIndex;
    final width = MediaQuery.sizeOf(context).width;
    final drag = _carouselDragOffset(width);
    Widget entry(MediaQueueItem item, double pageOffset, {bool current = false}) {
      final progress = (pageOffset / width).clamp(-1.0, 1.0).toDouble();
      final opacity = (1 - progress.abs() * 1.5).clamp(0.0, 1.0).toDouble();
      return Positioned.fill(
        child: Align(
          alignment: Alignment.centerLeft,
          child: Transform.translate(
            offset: Offset(pageOffset * 0.75, 0),
            child: Opacity(
              opacity: opacity,
              child: _metadataTextForItem(item, current: current),
            ),
          ),
        ),
      );
    }

    return ClipRect(
      child: SizedBox(
        height: 56,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (index > 0) entry(queue[index - 1], -width + drag),
            if (index + 1 < queue.length)
              entry(queue[index + 1], width + drag),
            entry(_track, drag, current: true),
          ],
        ),
      ),
    );
  }

  Widget _trackMetadata({double contentOpacity = 1}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Opacity(
              opacity: contentOpacity,
              child: AnimatedBuilder(
                animation: _carouselSettleController,
                builder: (context, _) => KeyedSubtree(
                  key: PocketLinkNavigation.nowPlayingTitleKey,
                  child: _metadataCarouselText(),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          _moreMenuButton(contentOpacity: contentOpacity),
        ],
      ),
    );
  }

  Widget _lyricPreview() => StreamBuilder<Duration>(
        stream: _player.stream.position,
        initialData: _player.state.playback.position,
        builder: (context, snapshot) {
          final lines = _activeLyrics?.lines ?? const <LyricsLine>[];
          final position = snapshot.data?.inMilliseconds ?? 0;
          final index = _activeLyrics?.synced == true
              ? lines.lastIndexWhere((line) => line.timeMs <= position)
              : 0;
          final inInstrumentalGap = _activeLyrics?.synced == true &&
              (index < 0 || (index < lines.length - 1 && lines[index + 1].timeMs - position > 12000));
          final rawPreview = inInstrumentalGap
              ? 'Instrumental'
              : lines.isEmpty
                  ? (_lyricsLoading ? 'Finding lyrics…' : 'Lyrics not available')
                  : lines[index < 0 ? 0 : index].text;
          final preview = rawPreview.trim().isEmpty
              ? (_lyricsLoading ? 'Finding lyrics…' : 'Lyrics not available')
              : rawPreview.trim();
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_showTrackLyrics()),
            child: SizedBox(
              width: double.infinity,
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: Row(children: [
                  if (inInstrumentalGap) ...[
                    const Icon(Icons.music_note_rounded, color: Colors.white, size: 18),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.72),
                        fontSize: 17,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),

                ]),
              ),
            ),
          );
        },
      );

  Widget _volumeControl() => StreamBuilder<double>(
        stream: _persistent.systemMediaVolumeStream,
        initialData: _persistent.systemMediaVolume,
        builder: (context, snapshot) {
          final volume = (snapshot.data ?? _persistent.systemMediaVolume)
              .clamp(0.0, 100.0)
              .toDouble();
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              children: [
                const Icon(
                  Icons.volume_down_rounded,
                  color: Colors.white,
                  size: 19,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: SliderComponentShape.noThumb,
                      overlayShape: SliderComponentShape.noOverlay,
                      activeTrackColor: Colors.white.withValues(alpha: 0.96),
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
                    ),
                    child: Slider(
                      min: 0,
                      max: 100,
                      value: volume,
                      semanticFormatterCallback: (value) =>
                          'Media volume ${value.round()} percent',
                      onChanged: (value) =>
                          unawaited(_persistent.setSystemMediaVolume(value)),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                const Icon(
                  Icons.volume_up_rounded,
                  color: Colors.white,
                  size: 19,
                ),
              ],
            ),
          );
        },
      );

  void _loadAudioOutputSnapshot() {
    _audioOutputStatusFuture = AudioOutputStatus.read();
    _audioEngineOutputFuture =
        AudioEngineOutputStatus.readFromMpvPlayer(_player);
    final api = widget.api;
    final isServerFile = !_track.isDiscover &&
        _track.streamUrl == null &&
        api != null;
    _audioSourceMetadataFuture = isServerFile
        ? api.audioTrackMetadata(_track.path, volume: _track.volume)
        : Future<AudioTrackMetadata?>.value(null);
  }

  Widget _audioSourceFormatRows() => FutureBuilder<AudioTrackMetadata?>(
        future: _audioSourceMetadataFuture,
        builder: (context, metadataSnapshot) =>
            StreamBuilder<mpv.MpvTrack?>(
          stream: _player.stream.currentAudioTrack,
          initialData: _player.state.file.currentAudioTrack,
          builder: (context, trackSnapshot) => StreamBuilder<double?>(
            stream: _player.stream.audioBitrate,
            initialData: _player.state.file.audioBitrate,
            builder: (context, bitrateSnapshot) {
              final metadata = metadataSnapshot.data;
              final sourceTrack = trackSnapshot.data ??
                  _player.state.file.currentAudioTrack;
              final bitrate = metadata?.bitrateBps != null
                  ? _formatBitrate(metadata!.bitrateBps!.toDouble())
                  : _formatBitrate(
                      sourceTrack?.demuxBitrate?.toDouble() ??
                          bitrateSnapshot.data ??
                          _player.state.file.audioBitrate,
                    );
              final sampleRate = metadata?.sampleRateHz ?? sourceTrack?.sampleRate;
              final channels = metadata?.channels ?? sourceTrack?.channelCount;
              final codec = metadata?.codec ?? sourceTrack?.codec;
              final extension = metadata?.fileExtension ??
                  (_track.path.contains('.') ? _track.path.split('.').last : null);
              String value(String? raw) =>
                  raw == null || raw.trim().isEmpty ? '—' : raw;
              String rateLabel(int? rate) => rate == null || rate <= 0
                  ? '—'
                  : rate >= 1000
                      ? '${(rate / 1000).toStringAsFixed(rate % 1000 == 0 ? 0 : 1)} kHz'
                      : '$rate Hz';
              final pending = metadataSnapshot.connectionState ==
                  ConnectionState.waiting;
              final bitDepth = metadata?.bitDepth;
              final pcmDataRateBps = sampleRate != null && sampleRate > 0 &&
                      channels != null && channels > 0 &&
                      bitDepth != null && bitDepth > 0
                  ? sampleRate * channels * bitDepth
                  : null;
              final source = _track.isDiscover
                  ? 'Discover stream'
                  : _track.localPath != null
                      ? 'Local file'
                      : 'PocketLink server';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MediaInfoRow('Source', source),
                  MediaInfoRow('Format', pending && codec == null
                      ? 'Reading…' : value(codec?.toUpperCase())),
                  MediaInfoRow('Source MIME', value(metadata?.codecMime ?? metadata?.sourceMime)),
                  MediaInfoRow('Bit Depth', pending && bitDepth == null
                      ? 'Reading…'
                      : bitDepth == null ? '—' : bitDepth.toString() + '-bit'),
                  MediaInfoRow('Sample Rate', rateLabel(sampleRate)),
                  MediaInfoRow('Bitrate', pending && metadata?.bitrateBps == null &&
                          sourceTrack?.demuxBitrate == null
                      ? 'Reading…' : bitrate),
                  MediaInfoRow('PCM Data Rate', pcmDataRateBps == null
                      ? '—' : _formatBitrate(pcmDataRateBps.toDouble()) + ' PCM equivalent'),
                  MediaInfoRow('Channels', channels == null
                      ? '—' : channels.toString()),
                  MediaInfoRow('Container', value(extension?.toUpperCase())),
                ],
              );
            },
          ),
        ),
      );

  Future<void> _showAudioOutput() async {
    if (!mounted) return;
    setState(() {
      _audioOutputPanelOpen = true;
      _loadAudioOutputSnapshot();
    });
  }


  void _closeAudioOutputPanel() {
    if (!mounted || !_audioOutputPanelOpen) return;
    setState(() => _audioOutputPanelOpen = false);
  }

  String _pacOutputFormatLabel() {
    if (_persistent.isPacDopActive) return 'DoP carrier · packed 24-bit PCM';
    final reportedEncoding = _persistent.pacOutputEncodingLabel;
    final encoding = reportedEncoding.isNotEmpty
        ? reportedEncoding
        : switch (_persistent.pacEncodingCode) {
            2 => '16-bit PCM',
            3 => '24-bit packed PCM',
            4 => '32-bit PCM',
            _ => 'PCM encoding unavailable',
          };
    final rate = _persistent.pacSampleRateHz;
    final channels = _persistent.pacChannelCount;
    final parts = <String>[
      encoding,
      if (rate > 0)
        rate >= 1000
            ? '${(rate / 1000).toStringAsFixed(rate % 1000 == 0 ? 0 : 1)} kHz'
            : '$rate Hz',
      if (channels > 0) '$channels ch',
    ];
    return parts.join(' · ');
  }

  Future<void> _openSystemOutputPicker() async {
    final opened = await AudioOutputStatus.openSystemMediaOutputPicker();
    if (!mounted || opened) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Android media output selection is unavailable on this device.'),
      ),
    );
  }

  Widget _outputDeviceTile(AudioOutputDevice device) {
    final route = device.route.toLowerCase();
    final icon = device.name == 'This phone'
        ? Icons.smartphone_rounded
        : route.contains('bluetooth')
        ? Icons.bluetooth_audio_rounded
        : device.isUsb || route.contains('usb')
            ? Icons.usb_rounded
            : route.contains('wired')
                ? Icons.headphones_rounded
                : route.contains('cast')
                    ? Icons.cast_rounded
                    : Icons.speaker_rounded;
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: GlassSurface(enableBlur: false,
        tier: device.active ? GlassTier.active : GlassTier.standard,
        fillOpacity: device.active ? 0.22 : 0.14,
        radius: BorderRadius.circular(20),
        child: ListTile(
          leading: Icon(icon, color: Colors.white.withValues(alpha: 0.88)),
          title: Text(
            device.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            device.active
                ? device.routeConfirmed ? 'Playing here' : 'Likely active · Android route not confirmed'
                : device.route + ' · Choose in Android',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white.withValues(alpha: 0.62), fontSize: 12),
          ),
          trailing: device.active
              ? const Icon(Icons.check_rounded, color: Colors.white)
              : const Icon(Icons.chevron_right_rounded, color: Colors.white54),
          onTap: _openSystemOutputPicker,
        ),
      ),
    );
  }

  Future<void> _showCastPicker() async {
    if (!mounted || _castPickerOpen || _castPickerOpening) return;
    _castPickerOpening = true;
    final started = await AudioOutputStatus.startCastDiscovery();
    if (!mounted) {
      _castPickerOpening = false;
      if (started) await AudioOutputStatus.stopCastDiscovery();
      return;
    }
    if (!started) {
      _castPickerOpening = false;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Google Cast discovery is unavailable. Check local network access and Google Play services.',
          ),
        ),
      );
      return;
    }

    final devices = await AudioOutputStatus.readCastDevices();
    if (!mounted) {
      _castPickerOpening = false;
      await AudioOutputStatus.stopCastDiscovery();
      return;
    }
    setState(() {
      _castPickerOpening = false;
      _castDiscoveryActive = true;
      _castPickerOpen = true;
      _castDevices = devices;
      _castConnectingId = null;
      _castMessage = null;
      _castScanStartedAt = DateTime.now();
    });
    _castPollTimer?.cancel();
    _castPollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_refreshCastDevices()),
    );
  }

  Future<void> _refreshCastDevices() async {
    if (!_castPickerOpen) return;
    final devices = await AudioOutputStatus.readCastDevices();
    if (!mounted || !_castPickerOpen) return;
    final selected = _castConnectingId != null &&
        devices.any((device) =>
            device.id == _castConnectingId && device.selected);
    setState(() => _castDevices = devices);
    if (selected) _closeAudioSubModal();
  }

  Future<void> _selectCastDevice(CastOutputDevice device) async {
    if (_castConnectingId != null || device.selected) return;
    setState(() {
      _castConnectingId = device.id;
      _castMessage = 'Connecting to ${device.name}…';
    });
    final selected = await AudioOutputStatus.selectCastDevice(device.id);
    if (!mounted || !_castPickerOpen) return;
    if (!selected) {
      setState(() {
        _castConnectingId = null;
        _castMessage = 'Could not connect to this device.';
      });
      return;
    }
    await _refreshCastDevices();
  }

  void _closeAudioSubModal() {
    if (!_castPickerOpen && !_audioPipelineOpen) return;
    _castPollTimer?.cancel();
    _castPollTimer = null;
    final stopDiscovery = _castDiscoveryActive;
    setState(() {
      _castPickerOpen = false;
      _audioPipelineOpen = false;
      _castDiscoveryActive = false;
      _castConnectingId = null;
      _castMessage = null;
    });
    if (stopDiscovery) unawaited(AudioOutputStatus.stopCastDiscovery());
  }

  Widget _castPickerOverlay() {
    if (!_castPickerOpen) return const SizedBox.shrink();
    final scanTimedOut = _castScanStartedAt != null &&
        DateTime.now().difference(_castScanStartedAt!).inSeconds >= 10;
    return Positioned.fill(
      child: Material(
        color: Colors.black.withValues(alpha: 0.58),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _closeAudioSubModal,
          child: Center(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: Dialog(
                backgroundColor: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                elevation: 0,
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 24,
                ),
                child: GlassSurface(
                  tier: GlassTier.elevated,
                  fillOpacity: 0.48,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Cast',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Connect to a Chromecast or Google Cast speaker',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 22),
                        if (_castDevices.isEmpty) ...[
                          const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            scanTimedOut
                                ? 'No devices found yet'
                                : 'Looking for devices…',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                          if (scanTimedOut)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                'Keep this screen open while nearby devices are discovered.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.56),
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ] else
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 260),
                            child: ListView(
                              shrinkWrap: true,
                              children: [
                                for (final device in _castDevices)
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(
                                      Icons.cast_rounded,
                                      color: Colors.white,
                                    ),
                                    title: Text(
                                      device.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    subtitle: device.description.isEmpty
                                        ? null
                                        : Text(
                                            device.description,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: Colors.white.withValues(alpha: 0.58),
                                              fontSize: 11,
                                            ),
                                          ),
                                    trailing: _castConnectingId == device.id
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : device.selected
                                            ? const Icon(
                                                Icons.check_rounded,
                                                color: Colors.white,
                                              )
                                            : const Icon(
                                                Icons.chevron_right_rounded,
                                                color: Colors.white70,
                                              ),
                                    onTap: _castConnectingId != null ||
                                            device.selected
                                        ? null
                                        : () => unawaited(
                                              _selectCastDevice(device),
                                            ),
                                  ),
                              ],
                            ),
                          ),
                        if (_castMessage != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _castMessage!,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.7),
                              fontSize: 11,
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        SizedBox(
                          width: double.infinity,
                          child: TextButton(
                            onPressed: _closeAudioSubModal,
                            child: const Text(
                              'Done',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _audioOutputPanel() {
    final outputFuture = _audioOutputStatusFuture;
    final pacActive = _persistent.isPacActive;
    final pipelineLabel = pacActive
        ? _pacOutputFormatLabel()
        : 'MPV · Android-managed output';
    return Positioned.fill(
      child: Material(
        color: Colors.black.withValues(alpha: 0.18),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _closeAudioOutputPanel,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.82,
                  ),
                  child: GlassSheet(
                    enableBlur: true,
                    fillOpacity: 0.48,
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onVerticalDragStart: (_) => _startPanelDismissDrag(),
                            onVerticalDragUpdate: _updatePanelDismissDrag,
                            onVerticalDragEnd: (details) =>
                                _endPanelDismissDrag(details, _closeAudioOutputPanel),
                            child: SizedBox(
                              width: double.infinity,
                              height: 36,
                              child: Center(
                                child: Container(
                                  width: 38,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.34),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 17),
                          const Text(
                            'Audio output',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(height: 14),
                          FutureBuilder<AudioOutputStatus?>(
                            future: outputFuture,
                            builder: (context, initial) =>
                                StreamBuilder<AudioOutputStatus>(
                              stream: AudioOutputStatus.changes,
                              initialData: initial.data,
                              builder: (context, snapshot) {
                                final status = snapshot.data;
                                final devices = status?.outputDevices ?? const <AudioOutputDevice>[];
                                if (devices.isEmpty) {
                                  return _outputDeviceTile(AudioOutputDevice(
                                    id: status?.expectedDeviceId ?? -1,
                                    name: _friendlyOutputLabel(status),
                                    route: status?.expectedRoute ?? 'Phone speaker',
                                    type: -1,
                                    isUsb: status?.expectedIsUsbDac ?? false,
                                    active: true,
                                    routeConfirmed: false,
                                  ));
                                }
                                return Column(
                                  children: [
                                    for (final device in devices) _outputDeviceTile(device),
                                  ],
                                );
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 9),
                            child: GlassSurface(enableBlur: false,
                              tier: GlassTier.standard,
                              fillOpacity: 0.22,
                              radius: BorderRadius.circular(20),
                              child: ListTile(
                                leading: const Icon(Icons.cast_rounded, color: Colors.white),
                                title: const Text(
                                  'Cast',
                                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                                ),
                                subtitle: FutureBuilder<AudioOutputStatus?>(
                                  future: outputFuture,
                                  builder: (context, initial) => StreamBuilder<AudioOutputStatus>(
                                    stream: AudioOutputStatus.changes,
                                    initialData: initial.data,
                                    builder: (context, snapshot) {
                                      final status = snapshot.data;
                                      final subtitle = status?.castConnected == true
                                          ? 'Connected to ${status?.castDeviceName ?? 'Cast device'} · track stays on this phone'
                                          : 'Chromecast and Google Cast speakers';
                                      return Text(
                                        subtitle,
                                        style: TextStyle(color: Colors.white.withValues(alpha: 0.62), fontSize: 12),
                                      );
                                    },
                                  ),
                                ),
                                trailing: const Icon(Icons.chevron_right_rounded, color: Colors.white54),
                                onTap: _showCastPicker,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _volumeControl(),
                          ),
                          GlassSurface(enableBlur: false,
                            tier: GlassTier.standard,
                            fillOpacity: 0.14,
                            radius: BorderRadius.circular(20),
                            child: ListTile(
                              leading: const Icon(Icons.graphic_eq_rounded, color: Colors.white),
                              title: const Text(
                                'Audio Pipeline',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                pipelineLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Colors.white.withValues(alpha: 0.62), fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded, color: Colors.white54),
                              onTap: _showAudioPipeline,
                            ),
                          ),

                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _audioPipelineSection(
    String title,
    IconData icon,
    List<Widget> rows, {
    bool isLast = false,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 38,
                child: Column(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.12),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
                      ),
                      child: Icon(icon, color: Colors.white, size: 17),
                    ),
                    if (!isLast)
                      Expanded(
                        child: Container(
                          width: 1.5,
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          color: Colors.white.withValues(alpha: 0.24),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 5, bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title.toUpperCase(),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.84),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.0,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ...rows,
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  void _showAudioPipeline() {
    if (!mounted || _audioPipelineOpen) return;
    _loadAudioOutputSnapshot();
    setState(() => _audioPipelineOpen = true);
  }

  Widget _audioPipelineOverlay() {
    if (!_audioPipelineOpen) return const SizedBox.shrink();
    return Positioned.fill(
      child: Material(
        color: Colors.black.withValues(alpha: 0.58),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _closeAudioSubModal,
          child: Center(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: GlassDialog(
        fillOpacity: 0.48,
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.82,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Audio Pipeline',
                style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                'Live signal path, decoder to output',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.62), fontSize: 12),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      _audioPipelineSection('Track Info', Icons.music_note_rounded, [
                        _audioSourceFormatRows(),
                      ]),
                      _audioPipelineSection('Decoder', Icons.memory_rounded, [
                        MediaInfoRow(
                          'Decoder Name',
                          _persistent.isPacActive
                              ? 'PocketLink Audio Core · native decoder'
                              : 'MPV',
                        ),
                      ]),
                      _audioPipelineSection('Resampler', Icons.multiline_chart_rounded, [
                        FutureBuilder<AudioEngineOutputStatus>(
                          future: _audioEngineOutputFuture,
                          builder: (context, snapshot) => MediaInfoRow(
                            'I/O Rate',
                            _persistent.isPacActive
                                ? (_persistent.pacSampleRateHz > 0
                                    ? _persistent.pacSampleRateHz.toString() + ' Hz'
                                    : 'Not reported')
                                : snapshot.data?.sampleRateHz == null
                                    ? 'Not reported'
                                    : snapshot.data!.sampleRateHz.toString() + ' Hz',
                          ),
                        ),
                        const MediaInfoRow('Type', '—'),
                        const MediaInfoRow('Cutoff', '—'),
                        const MediaInfoRow('Quality', '—'),
                      ]),
                      _audioPipelineSection('DSP', Icons.tune_rounded, [
                        MediaInfoRow(
                          'PCM Format',
                          _persistent.isPacActive
                              ? _pacOutputFormatLabel()
                              : 'MPV',
                        ),
                        FutureBuilder<AudioEngineOutputStatus>(
                          future: _audioEngineOutputFuture,
                          builder: (context, snapshot) => MediaInfoRow(
                            'Sample Rate',
                            _persistent.isPacActive
                                ? (_persistent.pacSampleRateHz > 0 ? _persistent.pacSampleRateHz.toString() + ' Hz' : 'Not reported')
                                : snapshot.data?.sampleRateHz == null ? 'Not reported' : snapshot.data!.sampleRateHz.toString() + ' Hz',
                          ),
                        ),
                        MediaInfoRow('Player volume', '${_player.state.settings.volume.round().clamp(0, 100)}%'),
                        const MediaInfoRow('Measured', '—'),
                        const MediaInfoRow('EQ Preset', '—'),
                        const MediaInfoRow('Stereo Expand', '—'),
                        const MediaInfoRow('Buffers', '—'),
                        FutureBuilder<AudioEngineOutputStatus>(
                          future: _audioEngineOutputFuture,
                          builder: (context, snapshot) => MediaInfoRow(
                            'Output API',
                            _persistent.isPacActive
                                ? 'PAC · Android AudioTrack'
                                : 'MPV · ${snapshot.data?.driver ?? '—'}',
                          ),
                        ),
                        const MediaInfoRow('Bit-exact', 'Unverified'),
                      ]),
                      _audioPipelineSection('Output Device', Icons.speaker_group_rounded, [
                        FutureBuilder<AudioOutputStatus?>(
                          future: _audioOutputStatusFuture,
                          builder: (context, snapshot) {
                            final output = snapshot.data;
                            return Column(
                              children: [
                                MediaInfoRow(
                                  'Device Name',
                                  output?.expectedDeviceName ?? output?.deviceName ?? 'Not reported',
                                ),
                                MediaInfoRow(
                                  'Route',
                                  output?.expectedRoute ?? output?.route ?? 'Not reported',
                                ),
                                MediaInfoRow(
                                  'Transport',
                                  output?.expectedRoute ?? output?.route ?? 'Android-managed',
                                ),
                                const MediaInfoRow('Direct', 'No'),
                                FutureBuilder<AudioEngineOutputStatus>(
                                  future: _audioEngineOutputFuture,
                                  builder: (context, engineSnapshot) => MediaInfoRow(
                                    'AudioTrack',
                                    _persistent.isPacActive ||
                                            engineSnapshot.data?.driver == 'audiotrack'
                                        ? 'Active'
                                        : '—',
                                  ),
                                ),
                                const MediaInfoRow('Fallback', 'MPV'),
                                MediaInfoRow(
                                  'USB Device Capability',
                                  output?.usbDacAvailable == true
                                      ? (output?.usbDacCandidateName ?? 'USB audio device')
                                      : 'No USB DAC',
                                ),
                              ],
                            );
                          },
                        ),
                      ], isLast: true),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _closeAudioSubModal,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.16),
                    foregroundColor: Colors.white,
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
        ),
      ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _playerDetails({double contentOpacity = 1}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _trackTransition(
            key: _carouselSwitcherKey ?? _trackIdentity,
            followDrag: false,
            child: _trackMetadata(contentOpacity: contentOpacity),
          ),
          const SizedBox(height: 18),
          Opacity(opacity: contentOpacity, child: _lyricPreview()),
        ]),
      );

  void _beginPosterHoldSpeed(double factor, String label) {
    if (_posterHoldOriginalRate != null) return;
    final originalRate = _player.state.settings.rate;
    _posterHoldOriginalRate = originalRate;
    if (mounted) setState(() => _posterHoldRateLabel = label);
    unawaited(
      _persistent.setPlaybackRate((originalRate * factor).clamp(0.25, 4.0).toDouble()),
    );
  }

  void _endPosterHoldSpeed() {
    final originalRate = _posterHoldOriginalRate;
    if (originalRate == null) return;
    _posterHoldOriginalRate = null;
    if (mounted) setState(() => _posterHoldRateLabel = null);
    unawaited(_persistent.setPlaybackRate(originalRate));
  }

  Widget _posterPill({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool enabled = true,
    Color foreground = Colors.white,
    Key? key,
    double? holdSpeedFactor,
    String? holdSpeedLabel,
  }) =>
      SizedBox(
        key: key,
        width: 59,
        height: 42,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPressStart: enabled && holdSpeedFactor != null
              ? (_) => _beginPosterHoldSpeed(
                    holdSpeedFactor,
                    holdSpeedLabel ?? '${holdSpeedFactor}×',
                  )
              : null,
          onLongPressEnd: enabled && holdSpeedFactor != null
              ? (_) => _endPosterHoldSpeed()
              : null,
          onLongPressCancel: enabled && holdSpeedFactor != null
              ? _endPosterHoldSpeed
              : null,
          child: Material(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(24),
            child: Stack(
              fit: StackFit.expand,
              children: [
                IconButton(
                  tooltip: holdSpeedLabel == null
                      ? tooltip
                      : '$tooltip · hold for $holdSpeedLabel',
                  onPressed: enabled ? onTap : null,
                  padding: EdgeInsets.zero,
                  iconSize: 24,
                  color: foreground,
                  disabledColor: Colors.white38,
                  icon: Icon(icon),
                ),
                if (_posterHoldRateLabel != null &&
                    holdSpeedFactor != null)
                  IgnorePointer(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Transform.translate(
                        offset: const Offset(3, -3),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xFF34363D),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Text(
                              _posterHoldRateLabel!,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );

  Widget _posterTurntableControls({required bool horizontal}) =>
      StreamBuilder<bool>(
        stream: _player.stream.playWhenReady,
        initialData: _player.state.playback.playWhenReady,
        builder: (context, snapshot) {
          final playing = snapshot.data ?? false;
          final canSkip = _persistent.queue.length > 1;
          final controls = <Widget>[
            _posterPill(
              icon: _isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              tooltip: _isFavorite ? 'Remove favorite' : 'Favorite',
              foreground: _isFavorite ? const Color(0xFFFF6B83) : Colors.white,
              onTap: () => unawaited(_toggleFavorite()),
            ),
            _posterPill(
              key: PocketLinkNavigation.nowPlayingPreviousKey,
              icon: Icons.skip_previous_rounded,
              tooltip: 'Previous track',
              enabled: canSkip,
              holdSpeedFactor: 0.5,
              holdSpeedLabel: '0.5×',
              onTap: () => unawaited(_requestTrackSkip(-1)),
            ),
            _posterPill(
              key: PocketLinkNavigation.nowPlayingPlayKey,
              icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              tooltip: playing ? 'Pause' : 'Play',
              onTap: _persistent.togglePlayback,
            ),
            _posterPill(
              key: PocketLinkNavigation.nowPlayingNextKey,
              icon: Icons.skip_next_rounded,
              tooltip: 'Next track',
              enabled: canSkip,
              holdSpeedFactor: 2.0,
              holdSpeedLabel: '2×',
              onTap: () => unawaited(_requestTrackSkip(1)),
            ),
          ];
          if (horizontal) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < controls.length; i++) ...[
                  if (i > 0) const SizedBox(width: 11),
                  controls[i],
                ],
              ],
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < controls.length; i++) ...[
                if (i > 0) const SizedBox(height: 11),
                controls[i],
              ],
            ],
          );
        },
      );

  /// Poster seeks on the cover rim; its four controls sit beside the lyrics.
  Widget _posterPlayerChrome() => const SizedBox.shrink();

  /// One persistent, transparent control stack shared by Artwork and Lyrics
  /// modes. The controls float over the artwork-derived ambient canvas; only
  /// the More action uses the centralized frosted-glass treatment.
  Widget _playerChrome({required double contentOpacity}) {
    if (contentOpacity <= 0.001) return const SizedBox.shrink();
    return Opacity(
      opacity: contentOpacity.clamp(0.0, 1.0).toDouble(),
      child: Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: _timeline(),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: _transport(),
          ),
          const SizedBox(height: 12),
          _volumeControl(),
          const SizedBox(height: 12),
          _bottomUtilities(lyricsActive: _lyricsController.value > 0.5),
          const SizedBox(height: 4),
          _outputDeviceCaption(),
        ]),
      ),
    );
  }

  Widget _playerLayout(double contentOpacity) {
    final style = AppSettings.instance.nowPlayingPlayerStyle;
    final isMorphing = widget.morphAnimation != null &&
        widget.morphAnimation!.value < 0.999;
    final child = style == 'poster'
        ? _posterPlayerLayout(contentOpacity)
        : _pocketLinkPlayerLayout(contentOpacity);
    return TweenAnimationBuilder<double>(
      key: ValueKey(style),
      tween: Tween<double>(begin: 0, end: 1),
      // The global container transform already animates the player into view.
      // Do not fade/scale its artwork a second time during that transition.
      duration: MediaQuery.of(context).disableAnimations || isMorphing
          ? Duration.zero
          : const Duration(milliseconds: 520),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, value, child) {
        final progress =
            MediaQuery.of(context).disableAnimations || isMorphing ? 1.0 : value;
        return Opacity(
          opacity: progress,
          child: Transform.scale(
            scale: 0.975 + 0.025 * progress,
            child: child,
          ),
        );
      },
    );
  }

  Widget _posterPlayerLayout(double contentOpacity) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final landscape = size.width > size.height;
        final insets = MediaQuery.paddingOf(context);
        final bottomInset = insets.bottom;
        final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
        // Mochy shrinks the poster circle on tablets/foldables so the lyric
        // column retains usable space; phones keep the full-width composition.
        final unit = (landscape
                ? (tablet ? math.min(size.height, size.width * 0.45) : size.height)
                : (tablet ? math.min(size.width, size.height * 0.48) : size.width))
            .toDouble();
        final center = landscape
            ? Offset(unit * 0.04, unit * 0.30)
            : Offset(unit * 0.13, unit * 0.06);
        final radius = unit * (landscape ? 0.953 : 1.14);
        final diameter = radius * 2;
        final textTop = landscape
            ? 18.0 + 43.0 + 42.0 + 18.0
            : (unit * 1.24).clamp(0.0, size.height * 0.60).toDouble();
        final textLeft = landscape
            ? math.max(unit * 1.08, size.width * (tablet ? 0.48 : 0.50)).toDouble()
            : 28.0;
        final textRight = landscape ? 24.0 + insets.right : 22.0 + 59.0 + 16.0;
        final textBottom = landscape ? 20.0 : bottomInset + 36.0;

        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(child: _ambientBackground()),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Colors.black.withValues(alpha: 0.16),
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.64),
                      ],
                      stops: const [0, 0.48, 1],
                    ),
                  ),
                ),
              ),
            ),

            // Mochy's Poster cover: an oversized disc cropped by the player
            // viewport, rather than a centered album-art tile.
            Positioned(
              left: center.dx - radius,
              top: center.dy - radius,
              width: diameter,
              height: diameter,
              child: KeyedSubtree(
                key: widget.artworkTargetKey,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 820),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: child,
                  ),
                  child: ClipOval(
                    key: ValueKey(_trackIdentity),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        TrackArtworkView(
                          bytes: _artworkKey == _trackKey ? _artwork : null,
                          artworkUrl: _track.artworkUrl,
                          fallbackColors: _trackPalette,
                          fallbackIconSize: 90,
                          cacheWidth: 640,
                          fit: BoxFit.cover,
                          borderRadius: BorderRadius.zero,
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.28),
                              ],
                              stops: const [0.78, 1],
                            ),
                          ),
                        ),
                        if (_artworkLoading)
                          Positioned.fill(
                            child: PocketLinkSkeleton(
                              child: ColoredBox(
                                color: Colors.white.withValues(alpha: 0.10),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Mochy's touch-sensitive arc follows the visible lower/right
            // cover edge. Seeking remains continuous with the persistent music engine.
            Positioned.fill(
              child: StreamBuilder<Duration>(
                stream: _player.stream.position,
                initialData: _player.state.playback.position,
                builder: (context, snapshot) => StreamBuilder<bool>(
                  stream: _player.stream.playWhenReady,
                  initialData: _player.state.playback.playWhenReady,
                  builder: (context, playingSnapshot) => PosterCoverRing(
                    center: center,
                    radius: radius,
                    landscape: landscape,
                    position: snapshot.data ?? Duration.zero,
                    duration: _player.state.playback.duration,
                    onSeek: (position) => unawaited(_persistent.seek(position)),
                    expansion: _posterRingExpansion,
                    isPlaying: playingSnapshot.data ?? false,
                    trackIdentity: _trackIdentity,
                  ),
                ),
              ),
            ),

            Positioned(
              top: insets.top + 16,
              right: landscape ? 20 + insets.right : 22,
              child: _moreMenuButton(contentOpacity: contentOpacity),
            ),
            // The Poster uses Mochy's four tactile pills instead of a second
            // horizontal transport row below the seek ring.
            Positioned(
              right: landscape ? 20 + insets.right + 43 + 8 : 22,
              top: landscape ? 18 : null,
              bottom: landscape ? null : textBottom,
              child: _posterTurntableControls(horizontal: landscape),
            ),

            Positioned(
              left: textLeft,
              right: textRight,
              top: textTop,
              bottom: textBottom,
              child: StreamBuilder<Duration>(
                stream: _player.stream.position,
                initialData: _player.state.playback.position,
                builder: (context, snapshot) {
                  final positionMs = snapshot.data?.inMilliseconds ??
                      _player.state.playback.position.inMilliseconds;
                  final lines = _activeLyrics?.synced == true
                      ? _activeLyrics!.lines
                      : const <LyricsLine>[];
                  final activeIndex = lines.lastIndexWhere(
                    (line) => line.timeMs <= positionMs,
                  );
                  final activeLine =
                      activeIndex >= 0 ? lines[activeIndex] : null;
                                    final availableTextHeight =
                      (size.height - textTop - textBottom)
                          .clamp(1.0, size.height)
                          .toDouble();
                  final preferredFontSize =
                      (unit * (landscape ? 0.095 : 0.12))
                          .clamp(landscape ? 28.0 : 34.0, landscape ? 46.0 : 56.0)
                          .toDouble();
                  final fontSize = math.min(
                    preferredFontSize,
                    ((availableTextHeight - 40) / 4).clamp(28.0, 56.0),
                  ).toDouble();
                  final smallTitleSize = landscape ? 17.0 : 19.0;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => unawaited(_showTrackLyrics()),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, _) {
                              final titleScale =
                                  (smallTitleSize / fontSize).clamp(0.28, 1.0).toDouble();
                              final titleStyle = TextStyle(
                                color: Colors.white,
                                fontSize: fontSize,
                                height: 0.98,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -1.4,
                              );
                              Widget lyricContent;
                              if (activeLine == null) {
                                lyricContent = const SizedBox.shrink();
                              } else if (activeLine.words.isNotEmpty) {
                                final words = activeLine.words;
                                final activeWordIndex = words.lastIndexWhere(
                                  (word) =>
                                      positionMs >= word.startMs &&
                                      positionMs < word.endMs,
                                );
                                final completedWordIndex = activeWordIndex >= 0
                                    ? activeWordIndex - 1
                                    : words.lastIndexWhere(
                                        (word) => positionMs >= word.endMs,
                                      );
                                lyricContent = Text.rich(
                                  TextSpan(
                                    children: [
                                      for (var i = 0; i < words.length; i++)
                                        TextSpan(
                                          text: words[i].text,
                                          style: TextStyle(
                                            color: i == activeWordIndex
                                                ? Colors.white
                                                : i <= completedWordIndex
                                                    ? Colors.white.withValues(alpha: 0.68)
                                                    : Colors.white.withValues(alpha: 0.38),
                                          ),
                                        ),
                                    ],
                                  ),
                                  maxLines: 4,
                                  overflow: TextOverflow.fade,
                                  style: titleStyle,
                                );
                              } else {
                                lyricContent = Text(
                                  activeLine.text,
                                  maxLines: 4,
                                  overflow: TextOverflow.fade,
                                  style: titleStyle,
                                );
                              }

                              return Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned.fill(
                                    child: AnimatedBuilder(
                                      animation: _posterLyricsFoundController,
                                      builder: (context, _) {
                                        final found =
                                            _posterLyricsFoundController.value;
                                        final opacity =
                                            ((found - 0.25) / 0.75)
                                                .clamp(0.0, 1.0)
                                                .toDouble();
                                        return Opacity(
                                          opacity: opacity,
                                          child: Align(
                                            alignment: Alignment.bottomLeft,
                                            child: AnimatedSwitcher(
                                              duration: const Duration(milliseconds: 360),
                                              switchInCurve: Curves.easeOutCubic,
                                              switchOutCurve: Curves.easeInCubic,
                                              transitionBuilder: (child, animation) =>
                                                  FadeTransition(
                                                opacity: animation,
                                                child: SlideTransition(
                                                  position: Tween<Offset>(
                                                    begin: const Offset(0, 0.08),
                                                    end: Offset.zero,
                                                  ).animate(animation),
                                                  child: child,
                                                ),
                                              ),
                                              child: KeyedSubtree(
                                                key: ValueKey(activeLine?.timeMs ?? -1),
                                                child: lyricContent,
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  AnimatedBuilder(
                                    animation: _posterLyricsFoundController,
                                    builder: (context, _) {
                                      final found =
                                          _posterLyricsFoundController.value;
                                      final opacity =
                                          (1 - ((found - 0.6) / 0.35)
                                              .clamp(0.0, 1.0))
                                              .toDouble();
                                      return Positioned(
                                        left: 0,
                                        right: 0,
                                        bottom: 0,
                                        child: Opacity(
                                          opacity: opacity,
                                          child: Transform.translate(
                                            offset: Offset(
                                              0,
                                              (landscape ? 15 : 18) * found,
                                            ),
                                            child: Transform.scale(
                                              alignment: Alignment.bottomLeft,
                                              scale: 1 + (titleScale - 1) * found,
                                              child: Text(
                                                _fileName,
                                                maxLines: 4,
                                                overflow: TextOverflow.fade,
                                                style: titleStyle,
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                        SizedBox(height: landscape ? 8 : 12),
                        KeyedSubtree(
                          key: PocketLinkNavigation.nowPlayingTitleKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              KeyedSubtree(
                                key: PocketLinkNavigation.nowPlayingArtistKey,
                                child: _ArtworkTitleMarquee(
                                  enabled: (widget.morphAnimation?.value ?? 1.0) >= 0.99,
                                  text: resolveMediaArtist(
                                    artist: _track.artist,
                                    title: _track.title,
                                    path: _track.path,
                                    fallback: _folderName,
                                  ),
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.72),
                                    fontSize: landscape ? 12 : 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              AnimatedBuilder(
                                animation: _posterLyricsFoundController,
                                builder: (context, child) => Opacity(
                                  opacity: ((_posterLyricsFoundController.value - 0.6) / 0.4)
                                      .clamp(0.0, 1.0)
                                      .toDouble(),
                                  child: child,
                                ),
                                child: KeyedSubtree(
                                  key: PocketLinkNavigation.nowPlayingTrackTitleKey,
                                  child: _ArtworkTitleMarquee(
                                    enabled: (widget.morphAnimation?.value ?? 1.0) >= 0.99,
                                    text: _fileName,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.90),
                                      fontSize: smallTitleSize,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _pocketLinkPlayerLayout(double contentOpacity) {
    final screenSize = MediaQuery.sizeOf(context);
    final heroHeight = math.min(screenSize.width, screenSize.height * 0.68).toDouble();
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: AnimatedBuilder(
            animation: widget.morphAnimation ??
                const AlwaysStoppedAnimation<double>(1),
            builder: (context, _) {
              final progress = widget.morphAnimation?.value ?? 1.0;
              // GlobalMediaOverlay owns the transition surface. Do not paint
              // the settled screen's ambient mesh beneath its moving card;
              // that creates two competing artwork-derived backdrops.
              final opacity = widget.useSharedArtwork && progress < 0.999
                  ? 0.0
                  : 1.0;
              return Opacity(
                opacity: opacity,
                child: _ambientBackground(),
              );
            },
          ),
        ),
        Positioned.fill(
          child: AnimatedBuilder(
            animation: widget.morphAnimation ??
                const AlwaysStoppedAnimation<double>(1),
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) {
                final artworkFraction =
                    (math.min(bounds.width, bounds.height * 0.68) / bounds.height)
                        .clamp(0.2, 0.78)
                        .toDouble();
                final fadeStart = artworkFraction * 0.52;
                final fadeMiddle = artworkFraction * 0.88;
                return LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: const [
                    Colors.white,
                    Colors.white,
                    Color(0xA6FFFFFF),
                    Colors.transparent,
                    Colors.transparent,
                  ],
                  stops: [
                    0,
                    fadeStart,
                    fadeMiddle,
                    artworkFraction,
                    1,
                  ],
                ).createShader(bounds);
              },
              child: AnimatedBuilder(
                animation: _carouselSettleController,
                builder: (context, _) => _trackTransition(
                  key: _carouselSwitcherKey ?? _trackIdentity,
                  followDrag: false,
                  child: _artworkCarousel(),
                ),
              ),
            ),
            builder: (context, artwork) {
              final progress = widget.morphAnimation?.value ?? 1.0;
              // The morph shell owns the sole artwork layer until its final
              // frame. Switch to the measured in-screen image atomically at
              // completion; cross-fading both layers caused visible ghosting.
              final opacity = widget.useSharedArtwork && progress < 0.999
                  ? 0.0
                  : 1.0;
              return Opacity(opacity: opacity, child: artwork);
            },
          ),
        ),
        Positioned(
          top: 0,
          left: (screenSize.width - heroHeight) / 2,
          width: heroHeight,
          height: heroHeight,
          child: SizedBox(
            key: widget.artworkTargetKey,
            child: const SizedBox.expand(),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 154,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.28),
                    Colors.black.withValues(alpha: 0.08),
                    Colors.transparent,
                  ],
                  stops: const [0, 0.55, 1],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: MediaQuery.paddingOf(context).top + 12,
          left: 24,
          right: 24,
          child: IgnorePointer(
            child: Opacity(
              opacity: contentOpacity,
              child: Center(
                child: Text(
                  'Playing from ${_track.sourceLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.90),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    shadows: const [Shadow(color: Colors.black38, blurRadius: 6)],
                  ),
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Column(children: [
            const Spacer(),
            _playerDetails(
              contentOpacity: contentOpacity *
                  (1 - const Interval(0.22, 0.34, curve: Curves.easeInCubic)
                      .transform(_lyricsController.value)),
            ),
            const SizedBox(height: _playerChromeHeight),
          ]),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final animation = widget.morphAnimation;
    final listenables = <Listenable>[AppSettings.instance, _lyricsController, _carouselSettleController];
    if (animation != null) listenables.add(animation);
    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final progress = animation?.value ?? 1.0;
        // Keep a short neutral handoff after the mini controls disappear;
        // expanded metadata and transport controls enter only once the sheet
        // is large enough to avoid a second row of controls in the pill.
        final contentOpacity = animation == null
            ? const Interval(
                0.22,
                0.62,
                curve: Curves.easeOutCubic,
              ).transform(progress)
            : const Interval(
                0.48,
                0.94,
                curve: Curves.easeOutCubic,
              ).transform(progress);
        // The morph animation object remains attached for the route's entire
        // lifetime. Only use the clipped morph artwork while the controller is
        // actually between its collapsed and fully expanded states.
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarIconBrightness: Brightness.light,
          ),
          child: Scaffold(
          // The morph sheet owns the opaque backdrop. Keep this route
          // transparent while morphing so its shared artwork remains visible
          // behind the foreground title, badges and controls.
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    IgnorePointer(
                      ignoring: _lyricsController.value >= 0.34,
                      child: Opacity(
                        opacity: 1 - const Interval(
                          0.0,
                          0.34,
                          curve: Curves.easeInCubic,
                        ).transform(_lyricsController.value),
                        child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: AppSettings.instance.enableNowPlayingGestures &&
                          (widget.morphAnimation?.value ?? 1.0) >= 0.99
                      ? (_) {
                          if (_carouselSkipInFlight ||
                              _verticalDismissGestureActive) return;
                          final currentOffset = _carouselSettleController.value;
                          _carouselSettleController.stop();
                          setState(() {
                            _trackSwipeDistance = currentOffset;
                            _trackSwipeActive = true;
                          });
                        }
                      : null,
                  onHorizontalDragUpdate: AppSettings.instance.enableNowPlayingGestures
                      ? (details) {
                          if (_carouselSkipInFlight ||
                              !_trackSwipeActive ||
                              _verticalDismissGestureActive) return;
                          setState(() {
                            _trackSwipeDistance = (_trackSwipeDistance +
                                    (details.primaryDelta ?? 0))
                                .clamp(
                                  -MediaQuery.sizeOf(context).width * 0.9,
                                  MediaQuery.sizeOf(context).width * 0.9,
                                )
                                .toDouble();
                          });
                        }
                      : null,
                  onHorizontalDragEnd: AppSettings.instance.enableNowPlayingGestures
                      ? (details) {
                          if (_carouselSkipInFlight ||
                              !_trackSwipeActive ||
                              _verticalDismissGestureActive) return;
                          final distance = _trackSwipeDistance;
                          final velocity = details.primaryVelocity ?? 0;
                          final index = _carouselIndex;
                          final canSkipNext = index < _carouselQueue.length - 1;
                          final canSkipPrevious = index > 0;
                          final commitDistance =
                              MediaQuery.sizeOf(context).width * 0.5;
                          final isFling = velocity.abs() > 500;
                          final skipNext = canSkipNext &&
                              (isFling ? velocity < -500 : distance < -commitDistance);
                          final skipPrevious = canSkipPrevious &&
                              (isFling ? velocity > 500 : distance > commitDistance);
                          if (skipNext) {
                            unawaited(_requestTrackSkip(1, velocity: velocity));
                          } else if (skipPrevious) {
                            unawaited(_requestTrackSkip(-1, velocity: velocity));
                          } else {
                            unawaited(_settleCarousel(velocity: velocity));
                          }
                        }
                      : null,
                  onHorizontalDragCancel: AppSettings.instance.enableNowPlayingGestures
                      ? () {
                          if (!_carouselSkipInFlight &&
                              _trackSwipeActive &&
                              !_verticalDismissGestureActive) {
                            unawaited(_settleCarousel());
                          }
                        }
                      : null,
                  // The artwork remains edge-to-edge; only player controls
                  // are inset by SafeArea inside _playerLayout.
                  child: NowPlayingScrollDismissDetector(
                    enabled: AppSettings.instance.enableNowPlayingGestures,
                    onDismissDragStart: _handleDismissDragStart,
                    onDismissDragUpdate: widget.onDismissDragUpdate,
                    onDismissDragEnd: _handleDismissDragEnd,
                    child: _playerLayout(contentOpacity),
                  ),
                    ),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        ignoring: _lyricsController.value <= 0.34,
                        child: Opacity(
                          opacity: const Interval(
                            0.34,
                            0.72,
                            curve: Curves.easeOutCubic,
                          ).transform(_lyricsController.value),
                          child: NowPlayingScrollDismissDetector(
                            enabled: AppSettings.instance.enableNowPlayingGestures,
                            onDismissDragStart: _handleDismissDragStart,
                            onDismissDragUpdate: widget.onDismissDragUpdate,
                            onDismissDragEnd: _handleDismissDragEnd,
                            scrollableKey: _lyricsViewportKey,
                            child: _lyricsMode(_lyricsController.value),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: AppSettings.instance.nowPlayingPlayerStyle == 'poster'
                      ? Opacity(
                          opacity: contentOpacity,
                          child: _posterPlayerChrome(),
                        )
                      : _playerChrome(contentOpacity: contentOpacity),
                ),
              ),
              if (_audioOutputPanelOpen) _audioOutputPanel(),
              if (_queuePanelOpen) _queuePanel(),
              if (_castPickerOpen) _castPickerOverlay(),
              if (_audioPipelineOpen) _audioPipelineOverlay(),
            ],
          ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _castPollTimer?.cancel();
    if (_castDiscoveryActive) unawaited(AudioOutputStatus.stopCastDiscovery());
    WidgetsBinding.instance.removeObserver(this);
    unawaited(AppLogger.info('Now Playing screen disposed', fields: {
      'instanceId': identityHashCode(this),
      'queueLength': _persistent.queue.length,
      'currentIndex': _persistent.currentIndex,
      'queueSession': _persistent.queueSession,
      'playerActive': _persistent.isActive,
      'playerIsMusic': _persistent.isMusic,
    }));
    AppSettings.instance.removeListener(_onAppSettingsChanged);
    _persistent.removeListener(_onPersistentPlayerChanged);
    PocketLinkNavigation.onNowPlayingBackRequested = null;
    unawaited(_playlistSubscription.cancel());
    _lyricsController.dispose();
    _carouselSettleController.dispose();
    _artworkMeshImage?.dispose();
    _posterLyricsFoundController.dispose();
    _posterRingExpansion.dispose();
    final heldRate = _posterHoldOriginalRate;
    _posterHoldOriginalRate = null;
    if (heldRate != null) unawaited(_persistent.setPlaybackRate(heldRate));
    super.dispose();
  }
}


class _ArtworkTitleMarquee extends StatefulWidget {
  const _ArtworkTitleMarquee({
    required this.text,
    required this.style,
    this.enabled = true,
  });
  final String text;
  final TextStyle style;
  final bool enabled;

  @override
  State<_ArtworkTitleMarquee> createState() => _ArtworkTitleMarqueeState();
}

class _ArtworkTitleMarqueeState extends State<_ArtworkTitleMarquee>
    with SingleTickerProviderStateMixin {
  static const double _gap = 36;
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 8500),
  );

  @override
  void didUpdateWidget(covariant _ArtworkTitleMarquee oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final painter = TextPainter(
            text: TextSpan(text: widget.text, style: widget.style),
            maxLines: 1,
            textDirection: Directionality.of(context),
          )..layout();
          final overflow = painter.width - constraints.maxWidth;
          if (overflow <= 1 || !widget.enabled || !PocketLinkMotion.enabled(context)) {
            _controller.stop();
            _controller.value = 0;
            return Text(widget.text, maxLines: 1, softWrap: false, style: widget.style);
          }
          if (!_controller.isAnimating) _controller.repeat();
          final distance = painter.width + _gap;
          final scroll = TweenSequence<double>([
            TweenSequenceItem<double>(tween: ConstantTween<double>(0), weight: 1.5),
            TweenSequenceItem<double>(tween: Tween<double>(begin: 0, end: distance), weight: 7),
          ]).animate(_controller);
          // The mask must use the viewport width, not the duplicated text
          // strip width. Masking the strip itself makes the fade travel with
          // the text and leaves hard-clipped glyphs at the viewport edges.
          return SizedBox(
            width: constraints.maxWidth,
            height: painter.height,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final scrollOffset = scroll.value;
                return ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => LinearGradient(
                    colors: scrollOffset > 1.0
                        ? const [
                            Colors.transparent,
                            Colors.white,
                            Colors.white,
                            Colors.transparent,
                          ]
                        : const [
                            Colors.white,
                            Colors.white,
                            Colors.white,
                            Colors.transparent,
                          ],
                    stops: const [0, 0.06, 0.90, 1],
                  ).createShader(bounds),
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: constraints.maxWidth,
                      maxWidth: double.infinity,
                      minHeight: painter.height,
                      maxHeight: painter.height,
                      child: Transform.translate(
                        offset: Offset(-scrollOffset, 0),
                        child: SizedBox(
                          width: painter.width * 2 + _gap,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(widget.text, maxLines: 1, softWrap: false, style: widget.style),
                              const SizedBox(width: _gap),
                              Text(widget.text, maxLines: 1, softWrap: false, style: widget.style),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      );
}

class _ConcentricOutputIcon extends StatelessWidget {
  const _ConcentricOutputIcon({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: const Size(24, 24),
        painter: _ConcentricOutputPainter(color),
      );
}

class _ConcentricOutputPainter extends CustomPainter {
  const _ConcentricOutputPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, 2.1, Paint()..color = color);
    for (final radius in const [6.0, 10.0]) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi * 0.72,
        math.pi * 1.44,
        false,
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ConcentricOutputPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _LyricsSearchingPulse extends StatefulWidget {
  const _LyricsSearchingPulse();

  @override
  State<_LyricsSearchingPulse> createState() => _LyricsSearchingPulseState();
}

class _LyricsSearchingPulseState extends State<_LyricsSearchingPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (PocketLinkMotion.enabled(context)) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else {
      _pulse.stop();
      _pulse.value = 0.5;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween<double>(begin: .48, end: 1).animate(
          CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
        ),
        child: PocketLinkSkeleton(
          child: const Text(
            'Searching lyrics…',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      );
}
