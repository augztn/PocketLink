import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart' as mpv;

import 'audio_output_status.dart';
import 'audio_engine_adapter.dart';
import 'discover_retry_guard.dart';

import '../../core/logging/app_logger.dart';
import '../../core/network/server_api.dart';
import '../../core/settings/app_settings.dart';
import '../../core/storage/home_activity_store.dart';

class MediaQueueItem {
  const MediaQueueItem({required this.title, required this.path, this.volume, this.localPath, this.size, this.streamUrl, this.isDiscover = false, this.httpHeaders = const {}, this.artist, this.artworkUrl, this.lyricsVideoId, this.durationText = '', this.streamCodec, this.streamResolver, this.streamBitrateBps});

  final String title;
  final String path;
  final String? volume;
  final String? localPath;
  final int? size;
  final String? streamUrl;
  final bool isDiscover;
  final Map<String, String> httpHeaders;
  final String? artist;
  final String? artworkUrl;
  final String? lyricsVideoId;
  final String durationText;
  final String? streamCodec;
  final String? streamResolver;
  final int? streamBitrateBps;

  /// Stable identity for artwork, lyrics, and track-scoped UI state.
  /// Mutable playback state is deliberately excluded.
  String get stableTrackId {
    final videoId = lyricsVideoId?.trim();
    if ((isDiscover || streamUrl != null) &&
        videoId != null && videoId.isNotEmpty) {
      return 'discover:' + videoId.toLowerCase();
    }
    final normalizedPath = path.trim().toLowerCase();
    if (normalizedPath.isNotEmpty) {
      return 'file:' + (volume ?? 'internal').trim().toLowerCase() + ':' + normalizedPath;
    }
    final local = localPath?.trim();
    if (local != null && local.isNotEmpty) return 'local:' + local;
    if (videoId != null && videoId.isNotEmpty) return 'discover:' + videoId;
    String normalize(String value) => value.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    return 'metadata:' + normalize(title) + '|' + normalize(artist ?? '');
  }

  /// Merge refreshed metadata without discarding known artwork or lyrics IDs.
  MediaQueueItem mergeMetadata(MediaQueueItem update) => MediaQueueItem(
        title: update.title.trim().isEmpty ? title : update.title,
        path: update.path.trim().isEmpty ? path : update.path,
        volume: update.volume ?? volume,
        localPath: update.localPath ?? localPath,
        size: update.size ?? size,
        streamUrl: update.streamUrl ?? streamUrl,
        isDiscover: update.isDiscover || isDiscover,
        httpHeaders: update.httpHeaders.isEmpty ? httpHeaders : update.httpHeaders,
        artist: update.artist ?? artist,
        artworkUrl: (update.artworkUrl?.trim().isNotEmpty ?? false) ? update.artworkUrl : artworkUrl,
        lyricsVideoId: update.lyricsVideoId ?? lyricsVideoId,
        durationText: update.durationText.isEmpty ? durationText : update.durationText,
        streamCodec: update.streamCodec ?? streamCodec,
        streamResolver: update.streamResolver ?? streamResolver,
        streamBitrateBps: update.streamBitrateBps ?? streamBitrateBps,
      );

  /// Describes the origin of the media, not the device or cache used to play it.
  String get sourceLabel {
    if (localPath != null) return 'Local';
    if (isDiscover || streamUrl != null) return 'Discover';
    return 'PocketLink';
  }
}

/// App-scoped owner for the native media engine.
///
/// Screens may come and go; the Player remains alive until the app process ends.
class PersistentAudioPlayer extends ChangeNotifier {
  PersistentAudioPlayer._() {
    _engine = MpvAudioEngineAdapter();
    player = _engine.player;
    _engineReady = _initializeEngine();
    if (defaultTargetPlatform == TargetPlatform.android) {
      _mediaChannel.setMethodCallHandler(_handleMediaCommand);
      unawaited(refreshSystemMediaVolume());
    }
    _playlistSubscription = player.stream.playlist.listen((playlist) {
      final previousIndex = _currentIndex;
      _currentIndex = playlist.index.clamp(0, _queue.isEmpty ? 0 : _queue.length - 1).toInt();
      if (previousIndex != _currentIndex) {
        _lastCompletedPlaybackKey = null;
        if (_pacQueueEnabled) unawaited(_startPacForCurrentItem(force: true));
        if (_storageFailureStreak > 0) {
          _storageFailureResetTimer?.cancel();
          _storageFailureResetTimer = Timer(const Duration(seconds: 5), () {
            _storageFailureStreak = 0;
            _storageFailureResetTimer = null;
          });
        }
      }
      final signature = playlist.items.map((media) => media.uri).join('\\u0000');
      if (_lastPlaylistSignature != null &&
          signature == _lastPlaylistSignature &&
          _lastPlaylistIndex != null &&
          playlist.index != _lastPlaylistIndex) {
        _playbackTransition++;
      }
      _lastPlaylistSignature = signature;
      _lastPlaylistIndex = playlist.index;
      _recordCurrentTrackIfNeeded();
      notifyListeners();
      unawaited(_syncMediaSession());
    });
    _playingSubscription = player.stream.playWhenReady.listen((playing) {
      final playbackKey = _currentPlaybackKey;
      if (playing && playbackKey != null &&
          _lastCompletedPlaybackKey == playbackKey) {
        // Some backends emit a transient playing=true while restoring a
        // completed queue. Do not publish a false start or flash the player.
        AppLogger.warning('Ignored playback start after track completion',
          category: 'media', component: 'persistent_player',
          fields: {'queue_index': _currentIndex, 'queue_session': _queueSession});
        unawaited(pause());
        return;
      }
      AppLogger.event(playing ? 'playback.started' : 'playback.paused',
        category: 'media', component: 'persistent_player',
        fields: {'queue_length': _queue.length, 'queue_index': _currentIndex,
          'source': currentItem?.sourceLabel ?? 'unknown'});
      if (playing) {
        _miniPlayerDismissed = false;
        if (_storageFailureStreak > 0) {
          _storageFailureResetTimer?.cancel();
          _storageFailureResetTimer = Timer(const Duration(seconds: 5), () {
            _storageFailureStreak = 0;
            _storageFailureResetTimer = null;
          });
        }
        _recordCurrentTrackIfNeeded();
      }
      notifyListeners();
      unawaited(_syncMediaSession());
    });
    _pacPlayingSubscription = player.stream.playing.listen((playing) {
      if (!_pacQueueEnabled) return;
      if (playing) {
        if (_pacActive) {
          unawaited(_resumePacSession());
        } else {
          unawaited(_startPacForCurrentItem(force: true));
        }
      } else if (_pacActive) {
        unawaited(_pausePacSession());
      }
    });
    _completedSubscription = player.stream.completed.listen((completed) {
      // The engine emits both true and false completion-state changes. Only
      // true is a completed track; duplicate true events are keyed to the
      // current queue session and index.
      if (!completed) return;
      final playbackKey = _currentPlaybackKey;
      if (playbackKey == null || _lastCompletedPlaybackKey == playbackKey) return;
      _lastCompletedPlaybackKey = playbackKey;
      AppLogger.event('playback.completed', category: 'media',
        component: 'persistent_player',
        fields: {'queue_length': _queue.length, 'queue_index': _currentIndex});
      notifyListeners();
      unawaited(_syncMediaSession());
    });
    _errorSubscription = player.stream.error.listen((error) {
      if (error is mpv.LogError) {
        final isAaudioOutputError =
            error.prefix.toLowerCase().contains('ao/aaudio') &&
            error.level.toString().toLowerCase().contains('error') &&
            AppSettings.instance.audioOutputDriver == 'aaudio';
        final current = currentItem;
        final normalizedMessage = error.message.toLowerCase();
        final isRecoverableDiscoverNetworkDrop =
            error.level.toString().toLowerCase().contains('error') &&
            (normalizedMessage.contains('stream ends prematurely') ||
                normalizedMessage.contains('unexpected eof while reading')) &&
            current?.streamUrl != null &&
            current?.lyricsVideoId != null;
        AppLogger.warning(
          'Playback engine emitted an mpv log error',
          category: 'media',
          component: 'persistent_player',
          fields: {
            'prefix': error.prefix,
            'level': error.level.toString(),
            'engine_message': error.message,
            'queue_index': _currentIndex,
            'audio_output_recovery_triggered': isAaudioOutputError,
            'stream_recovery_triggered': isRecoverableDiscoverNetworkDrop,
          },
        );
        if (isAaudioOutputError) {
          unawaited(_fallbackAfterAudioOutputError(cause: error.message));
        } else if (isRecoverableDiscoverNetworkDrop) {
          // FFmpeg can report truncated HTTP ranges and TLS EOFs as log
          // errors before media_kit emits an EndFileError. Route them through
          // the one-retry alternate Discover resolver path.
          unawaited(_handlePlaybackError(error.message));
        }
        return;
      }
      if (error is mpv.EndFileError &&
          error.isAudioOutputError &&
          AppSettings.instance.audioOutputDriver == 'aaudio') {
        unawaited(_fallbackAfterAudioOutputError(cause: error.message));
        return;
      }
      AppLogger.warning(
        'Playback engine reported a file playback error',
        category: 'media',
        component: 'persistent_player',
        fields: {
          'error_present': error.message.isNotEmpty,
          'queue_index': _currentIndex,
        },
      );
      unawaited(_handlePlaybackError(error.message));
    });
    // Do not publish every decoder position/duration tick over the platform
    // channel. Android's media session extrapolates position from playback
    // state; syncing on track and play-state changes is sufficient.
  }

  static final PersistentAudioPlayer instance = PersistentAudioPlayer._();
  static const MethodChannel _mediaChannel = MethodChannel('pocketlink/media');
  static const MethodChannel _discoverChannel = MethodChannel('pocketlink/saf');
  final StreamController<double> _systemMediaVolumeController =
      StreamController<double>.broadcast();
  double _systemMediaVolume = 100;
  int _systemMediaVolumeRequest = 0;

  late final AudioEngineAdapter _engine;
  late final mpv.PlayerApi player;
  late final Future<void> _engineReady;

  double get systemMediaVolume => _systemMediaVolume;
  Stream<double> get systemMediaVolumeStream =>
      _systemMediaVolumeController.stream;


  Future<void> _initializeEngine() async {
    await AppSettings.instance.load();
    final requested = AppSettings.instance.audioOutputDriver;
    try {
      await _configureAudioOutputDriver(requested);
      await player.setRawProperty(
        'speed',
        AppSettings.instance.audioPlaybackRate.toStringAsFixed(2),
      );
    } catch (error) {
      AppLogger.warning(
        'Saved audio output driver could not be initialized; using system output',
        category: 'media',
        component: 'audio_engine',
        fields: {'requested_driver': requested, 'error': error.toString()},
      );
      await AppSettings.instance.setAudioOutputDriver('system');
      await _configureAudioOutputDriver('system');
      await player.setRawProperty(
        'speed',
        AppSettings.instance.audioPlaybackRate.toStringAsFixed(2),
      );
    }
    await _configureStreamRecovery();
  }

  Future<void> _configureStreamRecovery() async {
    const properties = <String, String>{
      'demuxer-lavf-o':
          'reconnect=1,reconnect_streamed=1,reconnect_at_eof=1,reconnect_on_network_error=1,reconnect_delay_max=5',
      'demuxer-max-bytes': '33554432',
      'demuxer-readahead-secs': '20',
    };
    for (final entry in properties.entries) {
      try {
        await player.setRawProperty(entry.key, entry.value);
      } catch (error) {
        AppLogger.warning(
          'Could not configure mpv stream recovery property',
          category: 'media',
          component: 'audio_engine',
          fields: {'property': entry.key, 'error': error.toString()},
        );
      }
    }
  }

  Future<String> _waitForAudioDriver(
    String expected, {
    String? previousDriver,
  }) =>
      _engine.waitForOutputDriver(
        expected: expected,
        previousDriver: previousDriver,
      );

  bool _audioOutputRecoveryInProgress = false;

  Future<void> _fallbackAfterAudioOutputError({String? cause}) async {
    if (_audioOutputRecoveryInProgress ||
        AppSettings.instance.audioOutputDriver != 'aaudio') {
      return;
    }
    _audioOutputRecoveryInProgress = true;
    final wasPlaying = player.state.playback.playWhenReady;
    try {
      await _configureAudioOutputDriver('system');
      await AppSettings.instance.setAudioOutputDriver('system');
      if (player.state.file.path.isNotEmpty) {
        await player.reloadAudio();
      }
      if (wasPlaying && !player.state.playback.playing) {
        await play();
      }
      AppLogger.warning(
        'AAudio output failed during playback; switched to system output',
        category: 'media',
        component: 'audio_engine',
        fields: {
          if (cause != null && cause.isNotEmpty) 'engine_message': cause,
          'queue_index': _currentIndex,
          'playback_was_active': wasPlaying,
        },
      );
    } catch (error) {
      AppLogger.error(
        'Could not recover from an AAudio playback output failure',
        category: 'media',
        component: 'audio_engine',
        error: error,
        fields: {
          if (cause != null && cause.isNotEmpty) 'engine_message': cause,
          'queue_index': _currentIndex,
        },
      );
    } finally {
      _audioOutputRecoveryInProgress = false;
    }
  }

  Future<void> _verifyAudioOutputDriver({String? previousDriver}) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        AppSettings.instance.audioOutputDriver != 'aaudio') {
      return;
    }
    final activeDriver = await _waitForAudioDriver(
      'aaudio',
      previousDriver: previousDriver,
    );
    if (activeDriver == 'aaudio') return;

    try {
      await _configureAudioOutputDriver('system');
      await AppSettings.instance.setAudioOutputDriver('system');
      if (player.state.file.path.isNotEmpty) {
        await player.reloadAudio();
      }
      if (player.state.playback.playWhenReady &&
          !player.state.playback.playing) {
        await play();
      }
      AppLogger.warning(
        'AAudio did not become the active output; reverted to Android AudioTrack',
        category: 'media',
        component: 'audio_engine',
        fields: {'active_driver': activeDriver.isEmpty ? 'unknown' : activeDriver},
      );
    } catch (error) {
      AppLogger.error(
        'Could not recover from an unavailable AAudio output',
        category: 'media',
        component: 'audio_engine',
        error: error,
      );
    }
  }

  Future<void> _configureAudioOutputDriver(String mode) =>
      _engine.configureOutputDriver(mode);

  Future<void> setAudioPlaybackRate(double value) async {
    if (!value.isFinite) throw ArgumentError.value(value, 'value', 'Must be finite');
    final rate = value.clamp(0.5, 2.0).toDouble();
    await _engineReady;
    if (rate != 1.0 && _pacQueueEnabled) {
      await _fallbackPacToMpv(cause: 'PAC does not currently support time stretching.');
    }
    await player.setRawProperty('speed', rate.toStringAsFixed(2));
    await AppSettings.instance.setAudioPlaybackRate(rate);
    if (rate == 1.0 && _canUsePacQueue(_queue)) {
      await _configurePacForQueue(forceRestart: true);
    }
  }

  Future<AudioOutputModeResult> setAudioOutputDriver(String mode) async {
    if (!const {'system', 'aaudio'}.contains(mode)) {
      return const AudioOutputModeResult(
        success: false,
        reason: 'Unsupported audio output mode.',
      );
    }
    if (mode == 'aaudio' &&
        defaultTargetPlatform != TargetPlatform.android) {
      return const AudioOutputModeResult(
        success: false,
        reason: 'AAudio is available only on Android.',
      );
    }
    final previous = AppSettings.instance.audioOutputDriver;
    if (mode == 'aaudio' && _pacQueueEnabled) {
      await _fallbackPacToMpv(cause: 'AAudio output was selected.');
    }
    final output = mode == 'aaudio' ? await AudioOutputStatus.read() : null;
    if (mode == 'aaudio' &&
        output?.androidApi != null &&
        output!.androidApi! < 26) {
      return const AudioOutputModeResult(
        success: false,
        reason: 'AAudio requires Android 8.0 (API 26) or later.',
      );
    }
    await _engineReady;
    final wasPlaying = player.state.playback.playWhenReady;
    final previousOutputDriver = player.state.output.currentAo;
    if (mode == 'aaudio' && _pacQueueEnabled) {
      await _fallbackPacToMpv(cause: 'AAudio output was selected.');
    }
    try {
      await _configureAudioOutputDriver(mode);
      final usePac = defaultTargetPlatform == TargetPlatform.android &&
          mode == 'system' && _music &&
          AppSettings.instance.audioPlaybackRate == 1.0 &&
          _hasLocalPacQueue(_queue);
      _pacQueueEnabled = usePac;
      if (usePac) await player.setAudioDriver('null');
      if (player.state.file.path.isNotEmpty) {
        await player.reloadAudio();
        if (mode == 'aaudio' &&
            await _waitForAudioDriver(
              'aaudio',
              previousDriver: previousOutputDriver,
            ) != 'aaudio') {
          throw StateError(
            'Android did not activate the AAudio output driver.',
          );
        }
      }
      await AppSettings.instance.setAudioOutputDriver(mode);
      if (usePac) await _startPacForCurrentItem(force: true);
      if (wasPlaying && !player.state.playback.playing) {
        await play();
      }
      return AudioOutputModeResult(
        success: true,
        reason: player.state.file.path.isEmpty
            ? 'Mode saved. It will be applied when the next track starts.'
            : mode == 'aaudio'
                ? 'AAudio output is active. Exclusive low-latency access remains device-dependent.'
                : usePac
                    ? 'PocketLink Audio Core output is active.'
                    : 'Android AudioTrack output selected.',
      );
    } catch (error) {
      _pacQueueEnabled = false;
      await _stopPacSessionOnly();
      try {
        await _configureAudioOutputDriver(previous);
        if (player.state.file.path.isNotEmpty) {
          await player.reloadAudio();
        }
      } catch (_) {
        // Preserve the original failure; the engine may need a new track.
      }
      if (wasPlaying && !player.state.playback.playing) {
        await play();
      }
      return AudioOutputModeResult(success: false, reason: error.toString());
    }
  }

  Future<void> refreshSystemMediaVolume() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final result = await _mediaChannel.invokeMapMethod<String, dynamic>(
        'getSystemMediaVolume',
      );
      final volume = result?['volume'];
      if (volume is num) _publishSystemMediaVolume(volume.toDouble());
    } on PlatformException {
      // Playback remains available if the optional native volume bridge is unavailable.
    } on MissingPluginException {
      // Non-Android and test environments do not register the native bridge.
    }
  }

  Future<void> setSystemMediaVolume(double value) async {
    final normalized = value.clamp(0.0, 100.0).toDouble();
    if (defaultTargetPlatform != TargetPlatform.android) {
      await player.setVolume(normalized);
      return;
    }

    // Update the slider immediately while Android applies the stream volume.
    // Ignore stale method-channel replies when the user is still dragging.
    final request = ++_systemMediaVolumeRequest;
    _publishSystemMediaVolume(normalized);
    try {
      final result = await _mediaChannel.invokeMapMethod<String, dynamic>(
        'setSystemMediaVolume',
        {'volume': normalized},
      );
      final volume = result?['volume'];
      if (request == _systemMediaVolumeRequest && volume is num) {
        _publishSystemMediaVolume(volume.toDouble());
      }
    } on PlatformException {
      await refreshSystemMediaVolume();
    } on MissingPluginException {
      await refreshSystemMediaVolume();
    }
  }

  void _publishSystemMediaVolume(double value) {
    _systemMediaVolume = value.clamp(0.0, 100.0).toDouble();
    if (!_systemMediaVolumeController.isClosed) {
      _systemMediaVolumeController.add(_systemMediaVolume);
    }
  }
  StreamSubscription<mpv.Playlist>? _playlistSubscription;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<bool>? _pacPlayingSubscription;
  StreamSubscription<bool>? _completedSubscription;
  StreamSubscription<mpv.PlayerError>? _errorSubscription;
  bool _nativeSessionStarted = false;
  Timer? _sleepTimer;

  List<MediaQueueItem> _queue = const [];
  ServerApi? _api;
  int _currentIndex = 0;
  bool _active = false;
  bool _music = false;
  bool _selectionLoading = false;
  MediaQueueItem? _pendingSelectionItem;
  bool _miniPlayerDismissed = false;
  int? _pendingTrackDirection;
  DateTime? _pendingTrackDirectionAt;
  int _queueSession = 0;
  String? _lastRecordedTrackKey;
  String? _lastCompletedPlaybackKey;
  String? _lastPlaylistSignature;
  int? _lastPlaylistIndex;
  int _playbackTransition = 0;
  Future<void> _queueMutationTail = Future<void>.value();
  final Set<String> _retriedDiscoverTracks = <String>{};
  bool _retryingDiscoverPlayback = false;
  int _trackSelectionGeneration = 0;
  int _storageFailureStreak = 0;
  Timer? _storageFailureResetTimer;
  bool _refreshingStoragePlayback = false;
  String? _storagePlaybackIssue;
  bool _pacQueueEnabled = false;
  bool _pacActive = false;
  int _pacSessionId = 0;
  String? _pacTrackKey;
  String? _pacStartingTrackKey;
  int _pacSampleRateHz = 0;
  int _pacChannelCount = 0;
  int _pacEncodingCode = 0;
  bool _pacIsDop = false;
  String _pacOutputEncodingLabel = '';

  List<MediaQueueItem> get queue => _queue;
  int get queueSession => _queueSession;

  String? get _currentPlaybackKey {
    final item = currentItem;
    if (item == null || _queue.isEmpty) return null;
    return '$_queueSession:$_currentIndex:${item.stableTrackId}';
  }

  bool _canUsePacQueue(List<MediaQueueItem> queue) =>
      defaultTargetPlatform == TargetPlatform.android &&
      AppSettings.instance.audioOutputDriver == 'system' &&
      AppSettings.instance.audioPlaybackRate == 1.0 &&
      _hasLocalPacQueue(queue);

  bool _hasLocalPacQueue(List<MediaQueueItem> queue) =>
      queue.isNotEmpty &&
      queue.every((item) =>
          item.localPath != null && item.localPath!.trim().isNotEmpty);

  Future<void> _stopPacSessionOnly() async {
    _pacSessionId++;
    _pacActive = false;
    _pacTrackKey = null;
    _pacStartingTrackKey = null;
    _pacSampleRateHz = 0;
    _pacChannelCount = 0;
    _pacEncodingCode = 0;
    _pacIsDop = false;
    _pacOutputEncodingLabel = '';
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _mediaChannel.invokeMethod<void>('pacStop');
    } on PlatformException {
      // The PAC session may already have failed or completed.
    } on MissingPluginException {
      // Non-Android test targets do not register the PAC channel.
    }
  }

  Future<void> _startPacForCurrentItem({bool force = false}) async {
    if (!_pacQueueEnabled) return;
    final item = currentItem;
    final source = item?.localPath?.trim();
    final key = _currentPlaybackKey;
    if (source == null || source.isEmpty || key == null) {
      await _fallbackPacToMpv(cause: 'Current queue item has no local PAC source.');
      return;
    }
    if (!force && ((_pacActive && _pacTrackKey == key) ||
        _pacStartingTrackKey == key)) {
      return;
    }

    final sessionId = ++_pacSessionId;
    _pacStartingTrackKey = key;
    _pacActive = false;
    _pacIsDop = false;
    final startupWatch = Stopwatch()..start();
    var outputDetectionMs = 0;
    var nativeStartMs = 0;
    try {
      var preferDop = false;
      final sourceIdentity = source.toLowerCase() + ' ' + item!.path.toLowerCase();
      if (sourceIdentity.contains('.dsf') ||
          sourceIdentity.contains('.dff') ||
          sourceIdentity.contains('.wv')) {
        final outputWatch = Stopwatch()..start();
        final output = await AudioOutputStatus.read();
        outputWatch.stop();
        outputDetectionMs = outputWatch.elapsedMilliseconds;
        final profile = output?.preferredMixerProfile;
        preferDop = output?.androidApi != null &&
            output!.androidApi! >= 34 &&
            output.expectedIsUsbDac &&
            profile?.mixerBehavior == 1 &&
            profile?.encoding == '24-bit packed PCM' &&
            const {176400, 352800}.contains(profile?.sampleRateHz) &&
            const {1, 2}.contains(profile?.channelCount);
      }
      if (sessionId != _pacSessionId) return;
      final nativeWatch = Stopwatch()..start();
      final info = await _mediaChannel.invokeMapMethod<String, dynamic>(
        'pacStart',
        {'source': source, 'sessionId': sessionId, 'preferDop': preferDop},
      );
      nativeWatch.stop();
      nativeStartMs = nativeWatch.elapsedMilliseconds;
      if (sessionId != _pacSessionId) return;
      _pacActive = true;
      _pacTrackKey = key;
      _pacSampleRateHz =
          (info?['outputSampleRateHz'] as num?)?.toInt() ??
              (info?['sampleRateHz'] as num?)?.toInt() ??
              0;
      _pacChannelCount =
          (info?['outputChannelCount'] as num?)?.toInt() ??
              (info?['channelCount'] as num?)?.toInt() ??
              0;
      _pacEncodingCode =
          (info?['outputEncodingCode'] as num?)?.toInt() ??
              (info?['encodingCode'] as num?)?.toInt() ??
              0;
      _pacOutputEncodingLabel =
          info?['outputEncodingLabel'] as String? ?? '';
      _pacIsDop = info?['isDopCarrier'] == true;
      final dspSettings = AppSettings.instance;
      if (!_pacIsDop && dspSettings.pacDspCustomEqEnabled) {
        await _mediaChannel.invokeMethod<void>(
          'pacSetDspSettings',
          {'settings': _pacDspNativeSettings(dspSettings)},
        );
      } else if (!_pacIsDop && dspSettings.pacDspPreset != 0) {
        await _mediaChannel.invokeMethod<void>(
          'pacSetDspPreset',
          {'preset': dspSettings.pacDspPreset},
        );
      }
      if (!_pacIsDop && dspSettings.pacReplayGainEnabled) {
        await _mediaChannel.invokeMethod<void>(
          'pacSetReplayGain',
          {'enabled': true},
        );
      }
      startupWatch.stop();
      AppLogger.event(
        'pac.startup.completed',
        category: 'media',
        component: 'pac_engine',
        fields: {
          'duration_ms': startupWatch.elapsedMilliseconds,
          'output_detection_ms': outputDetectionMs,
          'pac_start_round_trip_ms': nativeStartMs,
          'dop_requested': preferDop,
          'dop_active': _pacIsDop,
          'queue_index': _currentIndex,
        },
      );
      if (!player.state.playback.playing) {
        await _mediaChannel.invokeMethod<void>('pacPause');
      }
    } catch (error) {
      startupWatch.stop();
      if (sessionId == _pacSessionId) {
        AppLogger.warning(
          'PAC startup failed',
          category: 'media',
          component: 'pac_engine',
          fields: {
            'duration_ms': startupWatch.elapsedMilliseconds,
            'output_detection_ms': outputDetectionMs,
            'pac_start_round_trip_ms': nativeStartMs,
            'failure_type': error.runtimeType.toString(),
            'queue_index': _currentIndex,
          },
        );
        await _fallbackPacToMpv(cause: error.toString());
      }
    } finally {
      if (_pacSessionId == sessionId && _pacStartingTrackKey == key) {
        _pacStartingTrackKey = null;
      }
    }
  }

  Future<void> _fallbackPacToMpv({String? cause}) async {
    if (!_pacQueueEnabled && !_pacActive) return;
    final wasPlaying = player.state.playback.playWhenReady;
    final position = player.state.playback.position;
    _pacQueueEnabled = false;
    await _stopPacSessionOnly();
    try {
      await _configureAudioOutputDriver(AppSettings.instance.audioOutputDriver);
      if (player.state.file.path.isNotEmpty) {
        await player.reloadAudio();
        if (position > Duration.zero) await seek(position);
      }
      if (wasPlaying && !player.state.playback.playing) {
        await play();
      }
    } catch (error) {
      AppLogger.warning(
        'PAC playback failed; MPV fallback could not be fully restored',
        category: 'media',
        component: 'pac_engine',
        fields: {'error': error.toString(), if (cause != null) 'pac_error': cause},
      );
    }
    if (cause != null) {
      AppLogger.warning(
        'PAC playback failed; switched to MPV fallback',
        category: 'media',
        component: 'pac_engine',
        fields: {'error': cause, 'queue_index': _currentIndex},
      );
    }
  }

  Future<void> _configurePacForQueue({bool forceRestart = false}) async {
    if (!_canUsePacQueue(_queue)) {
      _pacQueueEnabled = false;
      await _stopPacSessionOnly();
      await _configureAudioOutputDriver(AppSettings.instance.audioOutputDriver);
      return;
    }
    _pacQueueEnabled = true;
    await player.setAudioDriver('null');
    if (forceRestart || !_pacActive) {
      await _startPacForCurrentItem(force: forceRestart);
    }
  }

  Future<void> setPacReplayGainEnabled(bool enabled) async {
    await AppSettings.instance.setPacReplayGainEnabled(enabled);
    if (!_pacActive || _pacIsDop) return;
    try {
      await _mediaChannel.invokeMethod<void>(
        'pacSetReplayGain',
        {'enabled': enabled},
      );
    } on PlatformException catch (error) {
      AppLogger.warning(
        'PAC ReplayGain could not be applied',
        category: 'media',
        component: 'pac_engine',
        fields: {'enabled': enabled, 'error': error.message ?? error.code},
      );
      rethrow;
    }
  }

  Future<void> setPacDspPreset(int preset) async {
    await AppSettings.instance.setPacDspPreset(preset);
    if (!_pacActive || _pacIsDop) return;
    try {
      await _mediaChannel.invokeMethod<void>(
        'pacSetDspPreset',
        {'preset': preset},
      );
    } on PlatformException catch (error) {
      AppLogger.warning(
        'PAC DSP preset could not be applied',
        category: 'media',
        component: 'pac_engine',
        fields: {'preset': preset, 'error': error.message ?? error.code},
      );
      rethrow;
    }
  }

  List<double> _pacDspNativeSettings(AppSettings settings) => [
        ...settings.pacDspEqBands,
        settings.pacDspCrossfeedMix,
        settings.pacDspStereoWidth,
        settings.pacDspBassDb,
        settings.pacDspTrebleDb,
        settings.pacDspCompressorEnabled ? 1.0 : 0.0,
        settings.pacDspCompressorThresholdDb,
        settings.pacDspCompressorRatio,
        settings.pacDspCompressorKneeDb,
        settings.pacDspCompressorAttackMs,
        settings.pacDspCompressorReleaseMs,
        settings.pacDspLimiterEnabled ? 1.0 : 0.0,
      ];

  Future<void> setPacDspEqBands(
    List<double> gainsDb, {
    double crossfeedMix = 0.0,
    double stereoWidth = 1.0,
    double bassDb = 0.0,
    double trebleDb = 0.0,
    bool compressorEnabled = false,
    double compressorThresholdDb = -12.0,
    double compressorRatio = 3.0,
    double compressorKneeDb = 6.0,
    double compressorAttackMs = 8.0,
    double compressorReleaseMs = 120.0,
    bool limiterEnabled = false,
  }) async {
    await AppSettings.instance.setPacDspEqBands(
      gainsDb,
      crossfeedMix: crossfeedMix,
      stereoWidth: stereoWidth,
      bassDb: bassDb,
      trebleDb: trebleDb,
      compressorEnabled: compressorEnabled,
      compressorThresholdDb: compressorThresholdDb,
      compressorRatio: compressorRatio,
      compressorKneeDb: compressorKneeDb,
      compressorAttackMs: compressorAttackMs,
      compressorReleaseMs: compressorReleaseMs,
      limiterEnabled: limiterEnabled,
    );
    if (!_pacActive || _pacIsDop) return;
    try {
      await _mediaChannel.invokeMethod<void>(
        'pacSetDspSettings',
        {'settings': _pacDspNativeSettings(AppSettings.instance)},
      );
    } on PlatformException catch (error) {
      AppLogger.warning(
        'PAC custom DSP settings could not be applied',
        category: 'media',
        component: 'pac_engine',
        fields: {'error': error.message ?? error.code},
      );
      rethrow;
    }
  }

  Future<void> _resumePacSession() async {
    if (!_pacActive) return;
    try {
      await _mediaChannel.invokeMethod<void>('pacResume');
    } on PlatformException {
      await _fallbackPacToMpv(cause: 'PAC resume command failed.');
    }
  }

  Future<void> _pausePacSession() async {
    if (!_pacActive) return;
    try {
      await _mediaChannel.invokeMethod<void>('pacPause');
    } on PlatformException {
      await _fallbackPacToMpv(cause: 'PAC pause command failed.');
    }
  }

  Future<void> play() async {
    if (_pacQueueEnabled && !_pacActive) {
      await _startPacForCurrentItem(force: true);
    }
    await player.play();
    if (_pacActive) {
      try {
        await _mediaChannel.invokeMethod<void>('pacResume');
      } on PlatformException {
        await _fallbackPacToMpv(cause: 'PAC resume command failed.');
      }
    }
  }

  Future<void> pause() async {
    if (_pacActive) {
      try {
        await _mediaChannel.invokeMethod<void>('pacPause');
      } on PlatformException {
        await _fallbackPacToMpv(cause: 'PAC pause command failed.');
      }
    }
    await player.pause();
  }

  Future<void> seek(Duration position) async {
    await player.seek(position);
    if (_pacQueueEnabled && !_pacActive) {
      await _startPacForCurrentItem(force: true);
    }
    if (_pacActive) {
      try {
        await _mediaChannel.invokeMethod<void>(
          'pacSeek',
          {'positionMs': position.inMilliseconds},
        );
      } on PlatformException {
        await _fallbackPacToMpv(cause: 'PAC seek command failed.');
      }
    }
  }

  Future<void> stopPlayback() async {
    _pacQueueEnabled = false;
    await _stopPacSessionOnly();
    await player.stop();
  }

  Future<void> setPlaybackRate(double rate) async {
    if (!rate.isFinite || rate <= 0) {
      throw ArgumentError.value(rate, 'rate', 'Must be a positive finite value.');
    }
    if (rate != 1.0 && _pacQueueEnabled) {
      await _fallbackPacToMpv(cause: 'PAC does not currently support time stretching.');
    }
    await player.setRate(rate);
    if (rate == 1.0 && _canUsePacQueue(_queue)) {
      await _configurePacForQueue(forceRestart: true);
    }
  }

  Future<void> _playFromCurrentPosition() async {
    if (_lastCompletedPlaybackKey == _currentPlaybackKey) {
      // Explicit Play after completion means replay the current item; app
      // lifecycle restoration is handled separately by the stream guard.
      await seek(Duration.zero);
      _lastCompletedPlaybackKey = null;
    }
    await play();
  }

  Future<void> _serializeQueueMutation(Future<void> Function() operation) {
    final pending = _queueMutationTail.then((_) => operation());
    _queueMutationTail = pending.catchError((Object _) {});
    return pending;
  }
  ServerApi? get api => _api;
  int get currentIndex => _currentIndex;
  bool get isActive => _active;
  bool get isMusic => _music;
  bool get isSelectionLoading => _selectionLoading;
  MediaQueueItem? get pendingSelectionItem => _pendingSelectionItem;
  MediaQueueItem? get presentationItem => _pendingSelectionItem ?? currentItem;
  String? get storagePlaybackIssue => _storagePlaybackIssue;

  /// Reserves a new selection and invalidates older resolver work.
  /// [pendingItem] is presentation-only; it never enters the engine queue.
  /// The active queue remains playable until a resolved source is opened.
  int beginQueueSelection({MediaQueueItem? pendingItem}) {
    final session = ++_queueSession;
    _pendingSelectionItem = pendingItem;
    _selectionLoading = true;
    notifyListeners();
    return session;
  }

  void failQueueSelection(int session) {
    if (session != _queueSession || !_selectionLoading) return;
    _selectionLoading = false;
    _pendingSelectionItem = null;
    notifyListeners();
  }
  bool get isMiniPlayerDismissed => _miniPlayerDismissed;
  bool get shouldShowMiniPlayer =>
      _music && _active && currentItem != null && !_miniPlayerDismissed;
  bool get isPlaying => player.state.playback.playWhenReady;
  bool get isPacActive => _pacActive;
  int get pacSampleRateHz => _pacSampleRateHz;
  int get pacChannelCount => _pacChannelCount;
  int get pacEncodingCode => _pacEncodingCode;
  String get pacOutputEncodingLabel => _pacOutputEncodingLabel;

  Future<Map<String, dynamic>?> readPacOutputStatus() async {
    if (!_pacActive) return null;
    try {
      return await _mediaChannel.invokeMapMethod<String, dynamic>(
        'getPacOutputStatus',
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
  bool get isPacDopActive => _pacIsDop;
  bool get hasSleepTimer => _sleepTimer?.isActive ?? false;

  /// Pauses playback after [duration], even if the Now Playing screen is closed.
  void schedulePauseAfter(Duration duration) {
    _sleepTimer?.cancel();
    _sleepTimer = Timer(duration, () {
      _sleepTimer = null;
      unawaited(pause());
    });
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
  }

  MediaQueueItem? get currentItem =>
      _queue.isEmpty ? null : _queue[_currentIndex.clamp(0, _queue.length - 1).toInt()];

  void _recordCurrentTrackIfNeeded() {
    final current = currentItem;
    final api = _api;
    if (!player.state.playback.playWhenReady || !_active || !_music || api == null ||
        current == null || current.isDiscover ||
        current.localPath != null || current.streamUrl != null) {
      return;
    }
    final key = '$_queueSession:$_playbackTransition:${current.stableTrackId}';
    if (_lastRecordedTrackKey == key) return;
    _lastRecordedTrackKey = key;
    unawaited(HomeActivityStore.instance.recordTrack(
      serverUrl: api.baseUrl,
      title: current.title,
      path: current.path,
      volume: current.volume,
    ));
  }

  /// Legacy widget compatibility; the app-level overlay owns the live bar.
  bool get showMiniPlayer => false;

  Future<void> openQueue({
    ServerApi? api,
    required List<MediaQueueItem> queue,
    required int initialIndex,
    required bool isMusic,
    int? expectedSession,
  }) async {
    if (queue.isEmpty) return;
    final session = expectedSession ?? ++_queueSession;
    if (session != _queueSession) return;
    if (api == null && queue.any((item) => item.streamUrl == null && item.localPath == null)) {
      throw StateError('A server connection is required for server-hosted media.');
    }
    _api = api;
    _lastRecordedTrackKey = null;
    _lastCompletedPlaybackKey = null;
    _lastPlaylistSignature = null;
    _lastPlaylistIndex = null;
    _playbackTransition = 0;
    _queue = List.unmodifiable(queue);
    _pendingSelectionItem = null;
    _retriedDiscoverTracks.clear();
    _retryingDiscoverPlayback = false;
    _storageFailureStreak = 0;
    _storagePlaybackIssue = null;
    _currentIndex = initialIndex.clamp(0, _queue.length - 1).toInt();
    _music = isMusic;
    _active = true;
    _miniPlayerDismissed = false;
    _selectionLoading = true;
    notifyListeners();

    final tracks = _queue.map((item) => mpv.Media(
      item.localPath ?? item.streamUrl ?? api!.mediaStreamUrl(item.path, volume: item.volume),
      httpHeaders: item.localPath != null
          ? const {}
          : item.streamUrl != null
              ? item.httpHeaders
              : api!.mediaHeaders,
      extras: {'title': item.title, if (item.artist != null) 'artist': item.artist},
    )).toList(growable: false);
    try {
      await _serializeQueueMutation(() async {
        if (session != _queueSession) return;
        await _engineReady;
        await _stopPacSessionOnly();
        _pacQueueEnabled = isMusic && _canUsePacQueue(_queue);
        if (_pacQueueEnabled) {
          await player.setAudioDriver('null');
        } else {
          await _configureAudioOutputDriver(AppSettings.instance.audioOutputDriver);
        }
        final previousOutputDriver = player.state.output.currentAo;
        await player.openAll(tracks, index: _currentIndex, play: true);
        if (_pacQueueEnabled) await _startPacForCurrentItem();
        await _verifyAudioOutputDriver(previousDriver: previousOutputDriver);
      });
    } catch (_) {
      if (_pacQueueEnabled) await _fallbackPacToMpv(cause: 'MPV could not open the PAC shadow queue.');
      if (session == _queueSession) {
        _selectionLoading = false;
        notifyListeners();
      }
      rethrow;
    }
    if (session != _queueSession) {
      // The serialized newer queue open replaces this stale source. Do not
      // pause the shared player here: that would interrupt the new selection.
      return;
    }
    _selectionLoading = false;
    notifyListeners();
    await _syncMediaSession(start: true);
  }

  Future<void> _handlePlaybackError(String message) async {
    final item = currentItem;
    if (item == null) return;
    if (_pacActive) {
      await AppLogger.warning(
        'MPV shadow playback reported an error while PAC output remains active',
        category: 'media',
        component: 'pac_engine',
        fields: {'message': message, 'queue_index': _currentIndex},
      );
      return;
    }
    _api?.cancelPendingMetadataRequests(
      reason: 'Playback failed; prioritizing audio recovery',
    );
    final isServerDiscoverSource = item.isDiscover &&
        item.streamUrl == null &&
        item.lyricsVideoId != null;
    final session = _queueSession;
    final retryGuard = DiscoverRetryGuard(
      queueSession: session,
      queueIndex: _currentIndex,
      playbackTransition: _playbackTransition,
      trackId: item.stableTrackId,
      selectionGeneration: _trackSelectionGeneration,
    );
    final isServerVolumeTrack = item.volume != null &&
        item.volume != 'internal' &&
        item.localPath == null &&
        item.streamUrl == null;
    final normalizedError = message.toLowerCase();
    final isNotFound = normalizedError.contains('404') ||
        normalizedError.contains('not found');
    final isTimeout = normalizedError.contains('timeout') ||
        normalizedError.contains('timed out') ||
        normalizedError.contains('connection');

    if (isServerVolumeTrack && (isNotFound || isTimeout)) {
      _storageFailureResetTimer?.cancel();
      _storageFailureStreak++;
      if (isNotFound) {
        // A stale SAF volume ID must not cause the native playlist to skip
        // through every queued file. Pause, refresh the volume map, and retry
        // this exact queue item only when a replacement ID is found.
        final failedIndex = _currentIndex;
        await pause();
        final recovered = await _refreshStoragePlayback(
          requireRemap: true,
          expectedSession: session,
          expectedIndex: failedIndex,
          expectedItem: item,
        );
        if (recovered || session != _queueSession) return;
        if (!isServerDiscoverSource) {
          _storagePlaybackIssue =
              'Storage volume disconnected or remounted — tap to refresh';
          notifyListeners();
          return;
        }
      }
      if (_storageFailureStreak >= 3 && !isServerDiscoverSource) {
        await pause();
        _storagePlaybackIssue =
            'Storage volume disconnected or remounted — tap to refresh';
        notifyListeners();
        return;
      }
    }

    // Stop automatic advancement while either a provider stream or a
    // server-hosted Discover match is recovered through the provider.
    if ((item.streamUrl != null || isServerDiscoverSource) &&
        item.lyricsVideoId != null) {
      await pause();
    }
    await AppLogger.error(
      'Native media playback failed',
      category: 'media',
      component: 'audio_player',
      error: message,
      fields: {
        'source': item.sourceLabel,
        'title': item.title,
        'codec': item.streamCodec ?? 'unknown',
        'resolver': item.streamResolver ?? 'unknown',
        'bitrate_bps': item.streamBitrateBps ?? 0,
        'queue_index': _currentIndex,
        'queue_length': _queue.length,
      },
    );
    if ((item.streamUrl == null && !isServerDiscoverSource) ||
        item.lyricsVideoId == null ||
        _retryingDiscoverPlayback) return;

    final retryKey = '$_queueSession:${item.lyricsVideoId}:${isServerDiscoverSource ? "server-fallback" : "provider-retry"}';
    if (!_retriedDiscoverTracks.add(retryKey)) return;
    _retryingDiscoverPlayback = true;
    try {
      final currentResolver = (item.streamResolver ?? '').toLowerCase();
      final settings = AppSettings.instance;
      final alternateProfile = isServerDiscoverSource
          ? settings.discoverResolverProfile
          : currentResolver.startsWith('newpipe')
              ? 'player_api_first'
              : 'newpipe_first';
      final resolved = await _discoverChannel.invokeMapMethod<String, dynamic>(
        'discoverResolve',
        {
          'videoId': item.lyricsVideoId,
          'quality': settings.discoverAudioQuality,
          'resolverProfile': alternateProfile,
          'region': settings.discoverRegion,
        },
      );
      if (!_isDiscoverRetryCurrent(retryGuard)) {
        await _logDiscardedDiscoverRetry();
        return;
      }
      if (resolved == null || (resolved['url']?.toString().isEmpty ?? true)) {
        await AppLogger.warning(
          'Discover alternate resolver returned no playable stream',
          category: 'media',
          component: 'discover_resolver',
          fields: {'queue_index': _currentIndex},
        );
        return;
      }

      final resolvedHeaders = (resolved['headers'] as Map?)
              ?.entries
              .where((entry) => entry.key != null && entry.value != null)
              .map((entry) => MapEntry(entry.key.toString(), entry.value.toString()))
              .toList(growable: false) ??
          const <MapEntry<String, String>>[];
      final retryHeaders = <String, String>{
        for (final entry in resolvedHeaders) entry.key: entry.value,
      };
      final userAgentKey = retryHeaders.keys.cast<String?>().firstWhere(
        (key) => key?.toLowerCase() == 'user-agent',
        orElse: () => null,
      );
      final hasAccept = retryHeaders.keys.any(
        (key) => key.toLowerCase() == 'accept',
      );
      final userAgent = userAgentKey == null
          ? resolved['userAgent']?.toString()
          : retryHeaders.remove(userAgentKey);
      retryHeaders['User-Agent'] = sanitizeDiscoverUserAgent(userAgent);
      if (!hasAccept) retryHeaders['Accept'] = '*/*';

      final retryItem = MediaQueueItem(
        title: item.title,
        path: item.path,
        volume: item.volume,
        localPath: item.localPath,
        size: item.size,
        streamUrl: resolved['url']?.toString(),
        artist: item.artist,
        artworkUrl: item.artworkUrl,
        lyricsVideoId: item.lyricsVideoId,
        durationText: item.durationText,
        streamCodec: resolved['codec']?.toString(),
        streamResolver: resolved['resolver']?.toString(),
        streamBitrateBps: (resolved['bitrateBps'] as num?)?.toInt(),
        httpHeaders: retryHeaders,
      );
      var retryIndex = -1;
      await _serializeQueueMutation(() async {
        if (!_isDiscoverRetryCurrent(retryGuard)) return;
        final updated = _queue.toList();
        retryIndex = retryGuard.queueIndex;
        if (retryIndex >= updated.length ||
            updated[retryIndex].stableTrackId != retryGuard.trackId ||
            updated[retryIndex].streamUrl != item.streamUrl ||
            session != _queueSession) {
          retryIndex = -1;
          return;
        }
        updated[retryIndex] = updated[retryIndex].mergeMetadata(retryItem);
        _queue = List.unmodifiable(updated);
        _currentIndex = retryIndex;
        final api = _api;
        final media = _queue.map((queued) => mpv.Media(
          queued.localPath ?? queued.streamUrl ??
              api!.mediaStreamUrl(queued.path, volume: queued.volume),
          httpHeaders: queued.localPath != null
              ? const {}
              : queued.streamUrl != null
                  ? queued.httpHeaders
                  : api!.mediaHeaders,
          extras: {
            'title': queued.title,
            if (queued.artist != null) 'artist': queued.artist,
          },
        )).toList(growable: false);
        await player.openAll(media, index: retryIndex, play: true);
      });
      if (session != _queueSession) return;
      if (retryIndex < 0) {
        await AppLogger.warning(
          'Discover retry discarded because the failed queue item changed',
          category: 'media',
          component: 'discover_resolver',
          fields: {'queue_index': _currentIndex},
        );
        return;
      }
      await AppLogger.info(
        isServerDiscoverSource
            ? 'PocketLink server playback failed; recovered with provider stream'
            : 'Discover playback retried with alternate resolver',
        category: 'media',
        component: 'discover_resolver',
        fields: {
          'resolver': retryItem.streamResolver ?? 'unknown',
          'codec': retryItem.streamCodec ?? 'unknown',
          'bitrate_bps': retryItem.streamBitrateBps ?? 0,
          'fallback_from': isServerDiscoverSource ? 'pocketlink_server' : 'provider',
          'queue_index': retryIndex,
        },
      );
    } catch (error, stackTrace) {
      await AppLogger.error(
        'Discover alternate resolver retry failed',
        category: 'media',
        component: 'discover_resolver',
        error: error,
        stackTrace: stackTrace,
        fields: {'queue_index': _currentIndex},
      );
    } finally {
      _retryingDiscoverPlayback = false;
    }
  }

  bool _isDiscoverRetryCurrent(DiscoverRetryGuard guard) => guard.matches(
        queueSession: _queueSession,
        queueIndex: _currentIndex,
        playbackTransition: _playbackTransition,
        trackId: currentItem?.stableTrackId,
        selectionGeneration: _trackSelectionGeneration,
      );

  Future<void> _logDiscardedDiscoverRetry() => AppLogger.warning(
        'Discover retry discarded because playback selection changed',
        category: 'media',
        component: 'discover_resolver',
        fields: {'queue_index': _currentIndex},
      );

  /// Re-resolves a remounted USB/OTG volume and retries the current queue item.
  Future<bool> refreshStoragePlayback() =>
      _refreshStoragePlayback();

  Future<bool> _refreshStoragePlayback({
    bool requireRemap = false,
    int? expectedSession,
    int? expectedIndex,
    MediaQueueItem? expectedItem,
  }) async {
    final session = expectedSession ?? _queueSession;
    final index = expectedIndex ?? _currentIndex;
    final item = expectedItem ?? (index == _currentIndex ? currentItem : null);
    final api = _api;
    if (item == null || api == null || item.volume == null ||
        item.volume == 'internal' || _refreshingStoragePlayback ||
        session != _queueSession || index != _currentIndex) {
      return false;
    }

    _refreshingStoragePlayback = true;
    final position = player.state.playback.position;
    try {
      final replacementId = await api.resolveStorageVolumeId(item.volume!);
      if (session != _queueSession || index != _currentIndex) return false;
      if (replacementId == null ||
          (requireRemap && replacementId == item.volume)) {
        return false;
      }

      final replacement = item.mergeMetadata(MediaQueueItem(
        title: item.title,
        path: item.path,
        volume: replacementId,
      ));
      await _serializeQueueMutation(() async {
        if (session != _queueSession || index != _currentIndex) return;
        final updated = _queue.toList();
        updated[index] = replacement;
        _queue = List.unmodifiable(updated);
        final media = _queue.map((queued) => mpv.Media(
          queued.localPath ?? queued.streamUrl ??
              api.mediaStreamUrl(queued.path, volume: queued.volume),
          httpHeaders: queued.localPath != null
              ? const {}
              : queued.streamUrl != null
                  ? queued.httpHeaders
                  : api.mediaHeaders,
          extras: {
            'title': queued.title,
            if (queued.artist != null) 'artist': queued.artist,
          },
        )).toList(growable: false);
        await player.openAll(media, index: index, play: true);
        if (position > Duration.zero) await seek(position);
        await play();
      });
      if (session != _queueSession) return false;
      _storageFailureResetTimer?.cancel();
      _storageFailureStreak = 0;
      _storagePlaybackIssue = null;
      notifyListeners();
      await AppLogger.info(
        'Storage volume remapped for active playback',
        category: 'media',
        component: 'audio_player',
        fields: {'queue_index': index, 'volume_changed': replacementId != item.volume},
      );
      return true;
    } catch (error) {
      await AppLogger.warning(
        'Storage volume playback recovery failed',
        category: 'media',
        component: 'audio_player',
        fields: {'failure_type': error.runtimeType.toString(), 'queue_index': index},
      );
      return false;
    } finally {
      _refreshingStoragePlayback = false;
    }
  }

  /// Adds an original server/local media item to the active queue.
  Future<void> enqueue(
    MediaQueueItem item, {
    bool playNext = false,
    bool insertAtStart = false,
    int? expectedSession,
  }) async {
    final requestedSession = expectedSession ?? _queueSession;
    await _serializeQueueMutation(() async {
      if (!_active || requestedSession != _queueSession ||
          (item.localPath == null && item.streamUrl == null && _api == null)) {
        return;
      }
      final api = _api;
      final session = requestedSession;
      final media = mpv.Media(
        item.localPath ?? item.streamUrl ?? api!.mediaStreamUrl(item.path, volume: item.volume),
        httpHeaders: item.localPath != null
            ? const {}
            : item.streamUrl != null
                ? item.httpHeaders
                : api!.mediaHeaders,
        extras: {'title': item.title, if (item.artist != null) 'artist': item.artist},
      );
      final oldLength = _queue.length;
      await player.add(media);
      if (session != _queueSession) return;
      final updated = _queue.toList();
      if (insertAtStart && oldLength > 0) {
        await player.move(oldLength, 0);
        updated.insert(0, item);
        // player.move emits a playlist update; the playlist subscription above
        // is the sole owner of _currentIndex and already applies this shift.
      } else if (playNext && oldLength > 0) {
        final target = (_currentIndex + 1).clamp(0, oldLength).toInt();
        if (target < oldLength) await player.move(oldLength, target);
        updated.insert(target, item);
      } else {
        updated.add(item);
      }
      _queue = List.unmodifiable(updated);
      if (_pacQueueEnabled && !_canUsePacQueue(_queue)) {
        await _fallbackPacToMpv(cause: 'Queue now contains a non-local source.');
      }
      notifyListeners();
    });
  }

  void dismissMiniPlayer() {
    if (_miniPlayerDismissed) return;
    // Hiding the mini-player is independent of transport state; playback
    // continues in the background and can be reopened from the Music entry.
    _miniPlayerDismissed = true;
    notifyListeners();
  }

  Future<void> closePlayerScreen({required bool isVideo}) async {
    // Keep the queue and position when a player surface closes.
    // Pause video when its surface closes; audio continues in the background.
    if (isVideo && player.state.playback.playWhenReady) await pause();
  }

  Future<void> togglePlayback() async {
    if (player.state.playback.playWhenReady) {
      await pause();
    } else {
      await _playFromCurrentPosition();
    }
    notifyListeners();
  }

  void _recordTrackChangeDirection(int direction) {
    _pendingTrackDirection = direction;
    _pendingTrackDirectionAt = DateTime.now();
  }

  /// Returns the direction of a recent explicit skip request, if any.
  /// Used by the UI's track-change animation; it does not affect playback.
  int? takePendingTrackDirection() {
    final direction = _pendingTrackDirection;
    final requestedAt = _pendingTrackDirectionAt;
    _pendingTrackDirection = null;
    _pendingTrackDirectionAt = null;
    if (requestedAt == null ||
        DateTime.now().difference(requestedAt) > const Duration(seconds: 2)) {
      return null;
    }
    return direction;
  }

  Future<void> skipToNext() => _serializeQueueMutation(() async {
        if (!_active || _queue.isEmpty) return;
        _storageFailureResetTimer?.cancel();
        _storageFailureStreak = 0;
        _storagePlaybackIssue = null;
        _recordTrackChangeDirection(1);
        _trackSelectionGeneration++;
        await player.next();
      });

  Future<void> skipToPrevious() => _serializeQueueMutation(() async {
        if (!_active || _queue.isEmpty) return;
        _recordTrackChangeDirection(-1);
        _trackSelectionGeneration++;
        await player.previous();
      });

  Future<void> dismiss() async {
    cancelSleepTimer();
    _pacQueueEnabled = false;
    await _stopPacSessionOnly();
    await stopPlayback();
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _mediaChannel.invokeMethod<void>('mediaStop');
      } on PlatformException {
        // Keep the player independent from optional Android notification controls.
      } on MissingPluginException {
        // Desktop and test builds do not register the Android media service.
      }
    }
    _nativeSessionStarted = false;
    _active = false;
    _music = false;
    _miniPlayerDismissed = false;
    _queue = const [];
    _currentIndex = 0;
    _api = null;
    _lastRecordedTrackKey = null;
    _lastCompletedPlaybackKey = null;
    _lastPlaylistSignature = null;
    _lastPlaylistIndex = null;
    _playbackTransition = 0;
    _storageFailureResetTimer?.cancel();
    _storageFailureStreak = 0;
    _storagePlaybackIssue = null;
    notifyListeners();
  }


  Future<void> _handleMediaCommand(MethodCall call) async {
    if ((call.method == 'pacFailed' || call.method == 'pacCompleted') &&
        call.arguments is Map) {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final sessionId = (args['sessionId'] as num?)?.toInt();
      if (sessionId != _pacSessionId) return;
      if (call.method == 'pacCompleted') {
        _pacActive = false;
        _pacTrackKey = null;
        notifyListeners();
      } else {
        await _fallbackPacToMpv(
          cause: args['message']?.toString() ?? 'PAC renderer reported an error.',
        );
      }
      return;
    }
    if (call.method == 'audioOutputChanged') {
      AudioOutputStatus.publishFromPlatform(call.arguments);
      return;
    }
    if (call.method == 'systemMediaVolumeChanged' && call.arguments is Map) {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      final volume = args['volume'];
      if (volume is num) _publishSystemMediaVolume(volume.toDouble());
      return;
    }
    if (call.method != 'mediaCommand' || call.arguments is! Map) return;
    final args = Map<Object?, Object?>.from(call.arguments as Map);
    final action = args['action']?.toString();
    switch (action) {
      case 'io.github.augztn.pocketlink.media.PLAY':
        await _playFromCurrentPosition();
        break;
      case 'io.github.augztn.pocketlink.media.PAUSE':
        await pause();
        break;
      case 'io.github.augztn.pocketlink.media.NEXT':
        await skipToNext();
        break;
      case 'io.github.augztn.pocketlink.media.PREVIOUS':
        await skipToPrevious();
        break;
      case 'io.github.augztn.pocketlink.media.SEEK':
        final position = args['position'];
        if (position is num) await seek(Duration(milliseconds: position.toInt()));
        break;
      case 'io.github.augztn.pocketlink.media.STOP':
        await dismiss();
        break;
    }
    await _syncMediaSession();
  }

  Future<void> _syncMediaSession({bool start = false}) async {
    if (defaultTargetPlatform != TargetPlatform.android || !_active || !_music) return;
    final track = currentItem;
    if (track == null) return;
    final args = <String, Object>{
      'title': track.title.replaceAll(RegExp(r'\.[^.]+$'), ''),
      'artist': track.artist ?? 'PocketLink music library',
      'playing': player.state.playback.playWhenReady,
      'positionMs': player.state.playback.position.inMilliseconds,
      'durationMs': player.state.playback.duration.inMilliseconds,
    };
    try {
      await _mediaChannel.invokeMethod<void>(
        start || !_nativeSessionStarted ? 'mediaStart' : 'mediaUpdate',
        args,
      );
      _nativeSessionStarted = true;
    } on PlatformException {
      // Keep playback independent from optional Android notification controls.
    } on MissingPluginException {
      // Allows Flutter tests and non-Android targets to run without the plugin.
    }
  }

  @override
  void dispose() {
    cancelSleepTimer();
    unawaited(_playlistSubscription?.cancel());
    unawaited(_playingSubscription?.cancel());
    unawaited(_pacPlayingSubscription?.cancel());
    unawaited(_completedSubscription?.cancel());
    unawaited(_errorSubscription?.cancel());
    _storageFailureResetTimer?.cancel();
    _mediaChannel.setMethodCallHandler(null);
    unawaited(_systemMediaVolumeController.close());
    unawaited(_stopPacSessionOnly());
    unawaited(player.dispose());
    super.dispose();
  }
}
