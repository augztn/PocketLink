import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart' show FontLoader;

import 'app_settings_migrations.dart';

part 'app_settings_appearance.dart';
part 'app_settings_media.dart';
part 'app_settings_navigation.dart';

double _pacDspRequiredHeadroom(
  List<double> gainsDb,
  double crossfeedMix,
  double stereoWidth, {
  double bassDb = 0.0,
  double trebleDb = 0.0,
}) {
  final eqBoost = gainsDb.fold<double>(
    0.0,
    (sum, gain) => sum + (gain > 0 ? gain : 0.0),
  );
  final spatialGain =
      (1.0 + crossfeedMix * 0.5) * (stereoWidth > 1.0 ? stereoWidth : 1.0);
  return eqBoost +
      (bassDb > 0 ? bassDb : 0.0) +
      (trebleDb > 0 ? trebleDb : 0.0) +
      20.0 * math.log(spatialGain) / math.ln10;
}

List<double>? _decodeStoredPacEqBands(String? raw) {
  if (raw == null) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List ||
        decoded.length != 10 ||
        decoded.any(
          (value) =>
              value is! num ||
              !value.toDouble().isFinite ||
              value < -12 ||
              value > 12,
        )) {
      return null;
    }
    return decoded
        .map((value) => (value as num).toDouble())
        .toList(growable: false);
  } on FormatException {
    return null;
  }
}

List<String>? _decodeStoredStringList(String? raw) {
  if (raw == null) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List || decoded.any((value) => value is! String)) {
      return null;
    }
    return List<String>.from(decoded);
  } on FormatException {
    return null;
  }
}

class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  void _notifySettingsChanged() => notifyListeners();

  static const _storage = FlutterSecureStorage();
  static const _themeKey = 'settings_theme_mode';
  static const _downloadKey = 'settings_download_directory';
  static const _quickActionsKey = 'settings_home_quick_actions';
  static const _libraryKey = 'settings_home_library';
  static const _recentKey = 'settings_home_recent';
  static const _liquidGlassKey = 'settings_use_liquid_glass';
  static const _progressiveBlurKey = 'settings_progressive_blur_enabled';
  static const _animationsEnabledKey = 'settings_animations_enabled';
  static const _batterySaverEnabledKey = 'settings_battery_saver_enabled';
  static const _pageTransitionsEnabledKey = 'settings_page_transitions_enabled';
  static const _lyricsAnimationsEnabledKey = 'settings_lyrics_animations_enabled';
  static const _animationSpeedKey = 'settings_animation_speed';
  static const _accentColorKey = 'settings_accent_color';
  static const _blurStrengthKey = 'settings_blur_strength';
  static const _glassBlurStrengthKey = 'settings_glass_blur_strength';
  static const _sharedBlurStrengthKey = 'settings_shared_blur_strength';
  static const _glassElementBlurEnabledKey = 'settings_glass_element_blur_enabled';
  static const _glassBlurQualityKey = 'settings_glass_blur_quality';
  static const _glassCornerRadiusScaleKey = 'settings_glass_corner_radius_scale';
  static const _thumbnailCornerRadiusKey = 'settings_thumbnail_corner_radius';
  static const _lyricsTextSizeKey = 'settings_lyrics_text_size';
  static const _lyricsLineSpacingKey = 'settings_lyrics_line_spacing';
  static const _lyricsMotionStyleKey = 'settings_lyrics_motion_style';
  static const _lyricsGlowKey = 'settings_lyrics_glow';
  static const _lyricsBloomKey = 'settings_lyrics_bloom';
  static const _lyricsSoftLightKey = 'settings_lyrics_soft_light';
  static const _lyricsInactiveBlurKey = 'settings_lyrics_inactive_blur';
  static const _customFontPathKey = 'settings_custom_font_path';
  static const _customFontFamilyKey = 'settings_custom_font_family';
  static const _customFontNameKey = 'settings_custom_font_name';
  static const _navigationOrderKey = 'settings_navigation_order';
  static const _navigationVisibilityKey = 'settings_navigation_visibility';
  static const _homeSearchKey = 'settings_home_search';
  static const _homeTransfersKey = 'settings_home_transfers';
  static const _homeStorageOverviewKey = 'settings_home_storage_overview';
  static const _homeSectionOrderKey = 'settings_home_section_order';
  static const _playlistLayoutStyleKey = 'settings_playlist_layout_style';
  static const _musicButtonShortcutsKey = AppSettingsMigrations.musicButtonShortcutsKey;
  static const _legacyFloatingShortcutsKey = AppSettingsMigrations.legacyFloatingShortcutsKey;
  static const _musicButtonSwipeEnabledKey = 'settings_music_button_swipe_enabled';
  static const _musicButtonSwipeLeftActionKey = 'settings_music_button_swipe_left_action';
  static const _musicButtonSwipeRightActionKey = 'settings_music_button_swipe_right_action';
  static const _musicButtonLongPressEnabledKey = 'settings_music_button_long_press_enabled';
  static const _nowPlayingMiniPlayerKey = 'settings_now_playing_mini_player';
  static const _nowPlayingPlayerStyleKey = 'settings_now_playing_player_style';
  static const _nowPlayingGesturesKey = 'settings_now_playing_gestures';
  static const _nowPlayingStatsForNerdsKey = 'settings_now_playing_stats_for_nerds';
  static const _downloadConcurrencyKey = 'settings_download_concurrency';
  static const _downloadWifiOnlyKey = 'settings_download_wifi_only';
  static const _downloadAutoResumeKey = 'settings_download_auto_resume';
  static const _videoControlsTimeoutKey = 'settings_video_controls_timeout';
  static const _videoSeekSecondsKey = 'settings_video_seek_seconds';
  static const _videoDefaultSpeedKey = 'settings_video_default_speed';
  static const _videoFitModeKey = 'settings_video_fit_mode';
  static const _videoGesturesKey = 'settings_video_gestures';
  static const _videoPinchZoomKey = 'settings_video_pinch_zoom';
  static const _videoTapToggleKey = 'settings_video_tap_toggle';
  static const _videoSubtitleFontSizeKey = 'settings_video_subtitle_font_size';
  static const _videoSubtitleBackgroundKey = 'settings_video_subtitle_background';
  static const _videoAutoFullscreenKey = 'settings_video_auto_fullscreen';
  static const _videoFullscreenOrientationKey = 'settings_video_fullscreen_orientation';
  static const _discoverEnabledKey = 'settings_discover_enabled';
  static const _showDiscoverOnWelcomeKey = 'settings_show_discover_on_welcome';
  static const _discoverLocalLosslessKey = 'settings_discover_local_lossless';
  static const _discoverLyricsKey = 'settings_discover_lyrics';
  static const _discoverAutoQueueKey = 'settings_discover_auto_queue';
  static const _discoverArtworkKey = 'settings_discover_artwork';
  static const _discoverSpotlightKey = 'settings_discover_spotlight';
  static const _discoverArtistGridKey = 'settings_discover_artist_grid';
  static const _discoverMotionKey = 'settings_discover_motion';
  static const _discoverMotionSpeedKey = 'settings_discover_motion_speed';
  static const _discoverAudioQualityKey = 'settings_discover_audio_quality';
  static const _audioOutputDriverKey = 'settings_audio_output_driver';
  static const _audioPlaybackRateKey = 'settings_audio_playback_rate';
  static const _pacReplayGainEnabledKey = 'settings_pac_replay_gain_enabled';
  static const _pacDspPresetKey = 'settings_pac_dsp_preset';
  static const _pacDspEqBandsKey = 'settings_pac_dsp_eq_bands';
  static const _pacDspCustomEqEnabledKey = 'settings_pac_dsp_custom_eq_enabled';
  static const _pacDspCrossfeedMixKey = 'settings_pac_dsp_crossfeed_mix';
  static const _pacDspStereoWidthKey = 'settings_pac_dsp_stereo_width';
  static const _pacDspBassKey = 'settings_pac_dsp_bass_db';
  static const _pacDspTrebleKey = 'settings_pac_dsp_treble_db';
  static const _pacDspCompressorEnabledKey = 'settings_pac_dsp_compressor_enabled';
  static const _pacDspCompressorThresholdKey = 'settings_pac_dsp_compressor_threshold_db';
  static const _pacDspCompressorRatioKey = 'settings_pac_dsp_compressor_ratio';
  static const _pacDspCompressorKneeKey = 'settings_pac_dsp_compressor_knee_db';
  static const _pacDspCompressorAttackKey = 'settings_pac_dsp_compressor_attack_ms';
  static const _pacDspCompressorReleaseKey = 'settings_pac_dsp_compressor_release_ms';
  static const _pacDspLimiterEnabledKey = 'settings_pac_dsp_limiter_enabled';
  static const _discoverResolverProfileKey = 'settings_discover_resolver_profile';
  static const _discoverRegionKey = 'settings_discover_region';
  static const discoverRegions = <String, String>{
    'IN': 'India',
    'US': 'United States',
    'GB': 'United Kingdom',
    'CA': 'Canada',
    'AU': 'Australia',
    'JP': 'Japan',
    'KR': 'South Korea',
    'DE': 'Germany',
    'FR': 'France',
    'BR': 'Brazil',
    'MX': 'Mexico',
    'ID': 'Indonesia',
    'PH': 'Philippines',
    'SG': 'Singapore',
    'MY': 'Malaysia',
    'TH': 'Thailand',
    'AE': 'United Arab Emirates',
    'SA': 'Saudi Arabia',
    'ZA': 'South Africa',
    'NG': 'Nigeria',
  };
  static const accentColorValues = <int>[
    0xFF536DFE,
    0xFF8B5CF6,
    0xFFEC4899,
    0xFFEF4444,
    0xFFF97316,
    0xFF22C55E,
    0xFF14B8A6,
    0xFF06B6D4,
  ];
  static const homeSectionDefaults = <String>['quick', 'continue', 'recent', 'storage', 'transfers', 'search'];
  static const navigationDefaults = <String>['home', 'explore', 'files', 'browse'];
  static const musicButtonShortcutDefaults =
      AppSettingsMigrations.musicButtonShortcutDefaults;
  static const musicButtonShortcutDestinations =
      AppSettingsMigrations.musicButtonShortcutDestinations;

  ThemeMode _themeMode = ThemeMode.system;
  bool _amoled = false;
  String? _downloadDirectory;
  bool _showQuickActions = true;
  bool _showLibrary = true;
  bool _showRecentFiles = true;
  bool _showGlobalSearch = true;
  bool _showActiveTransfers = true;
  bool _showStorageOverview = true;
  List<String> _homeSectionOrder = List.of(homeSectionDefaults);
  String _playlistLayoutStyle = 'list';
  bool _useLiquidGlass = true;
  bool _progressiveBlurEnabled = true;
  bool _animationsEnabled = true;
  bool _batterySaverEnabled = false;
  bool _pageTransitionsEnabled = true;
  bool _lyricsAnimationsEnabled = true;
  double _animationSpeed = 1.0;
  int _accentColorValue = 0xFF536DFE;
  double _blurStrength = 25.0;
  double _glassBlurStrength = 25.0;
  bool _glassElementBlurEnabled = true;
  String _glassBlurQuality = 'high';
  double _glassCornerRadiusScale = 1.0;
  double _thumbnailCornerRadius = 10.0;
  double _lyricsTextSize = 31.0;
  double _lyricsLineSpacing = 1.22;
  String _lyricsMotionStyle = 'motion';
  bool _lyricsGlow = false;
  bool _lyricsBloom = false;
  bool _lyricsSoftLight = false;
  double _lyricsInactiveBlur = 1.7;
  String? _customFontPath;
  String? _customFontFamily;
  String? _customFontName;
  static final Set<String> _loadedCustomFontFamilies = <String>{};
  bool _loaded = false;
  List<String> _navigationOrder = List.of(navigationDefaults);
  Set<String> _visibleNavigationItems = Set.of(navigationDefaults);
  Future<void> _navigationWrite = Future<void>.value();
  bool _musicButtonSwipeEnabled = true;
  String _musicButtonSwipeLeftAction = 'next';
  String _musicButtonSwipeRightAction = 'previous';
  bool _musicButtonLongPressEnabled = true;
  List<String> _musicButtonShortcuts = List.of(musicButtonShortcutDefaults);
  Future<void> _musicButtonShortcutsWrite = Future<void>.value();
  bool _showMiniPlayer = true;
  String _nowPlayingPlayerStyle = 'pocketlink';
  bool _enableNowPlayingGestures = true;
  bool _showStatsForNerds = true;
  int _downloadConcurrency = 2;
  bool _downloadWifiOnly = false;
  bool _downloadAutoResume = true;
  double _videoControlsTimeoutSeconds = 3.5;
  int _videoSeekSeconds = 10;
  double _videoDefaultSpeed = 1.0;
  String _videoFitMode = 'contain';
  bool _videoGesturesEnabled = true;
  bool _videoPinchZoomEnabled = true;
  bool _videoTapToTogglePlayback = false;
  double _videoSubtitleFontSize = 20;
  bool _videoSubtitleBackground = true;
  bool _videoAutoFullscreen = false;
  String _videoFullscreenOrientation = 'landscape';
  bool _discoverEnabled = true;
  bool _showDiscoverOnWelcome = true;
  bool _discoverLocalLossless = true;
  bool _discoverLyrics = true;
  bool _discoverAutoQueue = true;
  bool _discoverArtwork = true;
  bool _discoverSpotlight = true;
  bool _discoverArtistGrid = false;
  bool _discoverMotion = true;
  String _discoverMotionSpeed = 'normal';
  String _discoverAudioQuality = 'best_available';
  String _audioOutputDriver = 'system';
  double _audioPlaybackRate = 1.0;
  bool _pacReplayGainEnabled = false;
  int _pacDspPreset = 0;
  List<double> _pacDspEqBands = List<double>.filled(10, 0.0);
  bool _pacDspCustomEqEnabled = false;
  double _pacDspCrossfeedMix = 0.0;
  double _pacDspStereoWidth = 1.0;
  double _pacDspBassDb = 0.0;
  double _pacDspTrebleDb = 0.0;
  bool _pacDspCompressorEnabled = false;
  double _pacDspCompressorThresholdDb = -12.0;
  double _pacDspCompressorRatio = 3.0;
  double _pacDspCompressorKneeDb = 6.0;
  double _pacDspCompressorAttackMs = 8.0;
  double _pacDspCompressorReleaseMs = 120.0;
  bool _pacDspLimiterEnabled = false;
  String _discoverResolverProfile = 'automatic';
  String _discoverRegion = 'IN';

  ThemeMode get themeMode => _themeMode;
  bool get amoled => _amoled;
  String? get downloadDirectory => _downloadDirectory;
  bool get showQuickActions => _showQuickActions;
  bool get showLibrary => _showLibrary;
  bool get showRecentFiles => _showRecentFiles;
  bool get showGlobalSearch => _showGlobalSearch;
  bool get showActiveTransfers => _showActiveTransfers;
  bool get showStorageOverview => _showStorageOverview;
  List<String> get homeSectionOrder => List.unmodifiable(_homeSectionOrder);
  String get playlistLayoutStyle => _playlistLayoutStyle;
  bool get useLiquidGlass => _useLiquidGlass;
  bool get progressiveBlurEnabled => _progressiveBlurEnabled;
  bool get animationsEnabled => _animationsEnabled;
  bool get batterySaverEnabled => _batterySaverEnabled;
  bool get pageTransitionsEnabled => _pageTransitionsEnabled;
  bool get lyricsAnimationsEnabled => _lyricsAnimationsEnabled;
  double get animationSpeed => _animationSpeed;
  int get accentColorValue => _accentColorValue;
  double get blurStrength => _blurStrength;
  double get glassBlurStrength => _glassBlurStrength;
  bool get glassElementBlurEnabled => _glassElementBlurEnabled;
  String get glassBlurQuality => _glassBlurQuality;
  double get glassCornerRadiusScale => _glassCornerRadiusScale;
  double get thumbnailCornerRadius => _thumbnailCornerRadius;
  double get lyricsTextSize => _lyricsTextSize;
  double get lyricsLineSpacing => _lyricsLineSpacing;
  String get lyricsMotionStyle => _lyricsMotionStyle;
  bool get lyricsGlow => _lyricsGlow;
  bool get lyricsBloom => _lyricsBloom;
  bool get lyricsSoftLight => _lyricsSoftLight;
  double get lyricsInactiveBlur => _lyricsInactiveBlur;
  String? get customFontPath => _customFontPath;
  String? get customFontFamily => _customFontFamily;
  String? get customFontName => _customFontName;
  double get animationTimeDilation => _animationsEnabled ? 1.0 / _animationSpeed : 0.01;
  List<String> get navigationOrder => List.unmodifiable(_navigationOrder);
  Set<String> get visibleNavigationItems => Set.unmodifiable(_visibleNavigationItems);
  bool get navigationLayoutIsDefault => _navigationOrder.join(',') == navigationDefaults.join(',') && _visibleNavigationItems.length == navigationDefaults.length;
  List<String> get musicButtonShortcuts => List.unmodifiable(_musicButtonShortcuts);
  bool get musicButtonSwipeEnabled => _musicButtonSwipeEnabled;
  String get musicButtonSwipeLeftAction => _musicButtonSwipeLeftAction;
  String get musicButtonSwipeRightAction => _musicButtonSwipeRightAction;
  bool get musicButtonLongPressEnabled => _musicButtonLongPressEnabled;
  bool get showMiniPlayer => _showMiniPlayer;
  String get nowPlayingPlayerStyle => _nowPlayingPlayerStyle;
  bool get enableNowPlayingGestures => _enableNowPlayingGestures;
  bool get showStatsForNerds => _showStatsForNerds;
  int get downloadConcurrency => _downloadConcurrency;
  bool get downloadWifiOnly => _downloadWifiOnly;
  bool get downloadAutoResume => _downloadAutoResume;
  double get videoControlsTimeoutSeconds => _videoControlsTimeoutSeconds;
  int get videoSeekSeconds => _videoSeekSeconds;
  double get videoDefaultSpeed => _videoDefaultSpeed;
  String get videoFitMode => _videoFitMode;
  bool get videoGesturesEnabled => _videoGesturesEnabled;
  bool get videoPinchZoomEnabled => _videoPinchZoomEnabled;
  bool get videoTapToTogglePlayback => _videoTapToTogglePlayback;
  double get videoSubtitleFontSize => _videoSubtitleFontSize;
  bool get videoSubtitleBackground => _videoSubtitleBackground;
  bool get videoAutoFullscreen => _videoAutoFullscreen;
  String get videoFullscreenOrientation => _videoFullscreenOrientation;
  bool get discoverEnabled => _discoverEnabled;
  bool get showDiscoverOnWelcome => _showDiscoverOnWelcome;
  bool get discoverLocalLossless => _discoverLocalLossless;
  bool get discoverLyrics => _discoverLyrics;
  bool get discoverAutoQueue => _discoverAutoQueue;
  bool get discoverArtwork => _discoverArtwork;
  bool get discoverSpotlight => _discoverSpotlight;
  bool get discoverArtistGrid => _discoverArtistGrid;
  bool get discoverMotion => _discoverMotion;
  String get discoverMotionSpeed => _discoverMotionSpeed;
  int get discoverMotionDurationMs => switch (_discoverMotionSpeed) {
        'fast' => 850,
        'slow' => 1450,
        _ => 1150,
      };
  int get discoverShelfDurationMs =>
      (520 * discoverMotionDurationMs / 1150).round();
  String get discoverAudioQuality => _discoverAudioQuality;
  String get audioOutputDriver => _audioOutputDriver;
  double get audioPlaybackRate => _audioPlaybackRate;
  bool get pacReplayGainEnabled => _pacReplayGainEnabled;
  int get pacDspPreset => _pacDspPreset;
  List<double> get pacDspEqBands => List.unmodifiable(_pacDspEqBands);
  bool get pacDspCustomEqEnabled => _pacDspCustomEqEnabled;
  double get pacDspCrossfeedMix => _pacDspCrossfeedMix;
  double get pacDspStereoWidth => _pacDspStereoWidth;
  double get pacDspBassDb => _pacDspBassDb;
  double get pacDspTrebleDb => _pacDspTrebleDb;
  bool get pacDspCompressorEnabled => _pacDspCompressorEnabled;
  double get pacDspCompressorThresholdDb => _pacDspCompressorThresholdDb;
  double get pacDspCompressorRatio => _pacDspCompressorRatio;
  double get pacDspCompressorKneeDb => _pacDspCompressorKneeDb;
  double get pacDspCompressorAttackMs => _pacDspCompressorAttackMs;
  double get pacDspCompressorReleaseMs => _pacDspCompressorReleaseMs;
  bool get pacDspLimiterEnabled => _pacDspLimiterEnabled;
  String get discoverResolverProfile => _discoverResolverProfile;
  String get discoverRegion => _discoverRegion;

  Future<void> reloadPreferences() async {
    _loaded = false;
    await load();
  }

  Future<void> load() async {
    if (_loaded) return;
    _homeSectionOrder = List.of(homeSectionDefaults);
    _navigationOrder = List.of(navigationDefaults);
    _visibleNavigationItems = Set.of(navigationDefaults);
    _pageTransitionsEnabled = true;
    _lyricsAnimationsEnabled = true;
    _blurStrength = 25.0;
    _glassBlurStrength = 25.0;
    _glassElementBlurEnabled = true;
    _glassBlurQuality = 'high';
    _lyricsGlow = false;
    _lyricsBloom = false;
    _lyricsSoftLight = false;
    _lyricsInactiveBlur = 1.7;
    try {
      final preferences = await SharedPreferences.getInstance();
      _useLiquidGlass = preferences.getBool(_liquidGlassKey) ?? true;
      _progressiveBlurEnabled = preferences.getBool(_progressiveBlurKey) ?? true;
      _animationsEnabled = preferences.getBool(_animationsEnabledKey) ?? true;
      _batterySaverEnabled = preferences.getBool(_batterySaverEnabledKey) ?? false;
      _pageTransitionsEnabled = preferences.getBool(_pageTransitionsEnabledKey) ?? true;
      _lyricsAnimationsEnabled = preferences.getBool(_lyricsAnimationsEnabledKey) ?? true;
      final storedAnimationSpeed = preferences.getDouble(_animationSpeedKey) ?? 1.0;
      _animationSpeed = storedAnimationSpeed.isFinite
          ? storedAnimationSpeed.clamp(0.5, 2.0).toDouble()
          : 1.0;
      final storedAccentColor = preferences.getInt(_accentColorKey);
      _accentColorValue = accentColorValues.contains(storedAccentColor)
          ? storedAccentColor!
          : accentColorValues.first;
      final storedBlurStrength = preferences.getDouble(_blurStrengthKey) ?? 24.0;
      final legacyBlurStrength = storedBlurStrength.isFinite
          ? storedBlurStrength.clamp(0.0, 32.0).toDouble()
          : 24.0;
      final storedGlassBlurStrength = preferences.getDouble(_glassBlurStrengthKey) ?? 20.0;
      final legacyGlassBlurStrength = storedGlassBlurStrength.isFinite
          ? storedGlassBlurStrength.clamp(0.0, 32.0).toDouble()
          : 20.0;
      final storedSharedBlurStrength = preferences.getDouble(_sharedBlurStrengthKey);
      final hasLegacyBlurPreference = preferences.containsKey(_blurStrengthKey) ||
          preferences.containsKey(_glassBlurStrengthKey);
      final sharedBlurStrength = storedSharedBlurStrength != null &&
              storedSharedBlurStrength.isFinite
          ? storedSharedBlurStrength.clamp(0.0, 50.0).toDouble()
          : hasLegacyBlurPreference
              ? (legacyBlurStrength + legacyGlassBlurStrength) / 2
              : 25.0;
      _blurStrength = sharedBlurStrength;
      _glassBlurStrength = sharedBlurStrength;
      if (storedSharedBlurStrength == null ||
          !storedSharedBlurStrength.isFinite) {
        await Future.wait([
          preferences.setDouble(_sharedBlurStrengthKey, sharedBlurStrength),
          preferences.setDouble(_blurStrengthKey, sharedBlurStrength),
          preferences.setDouble(_glassBlurStrengthKey, sharedBlurStrength),
        ]);
      }
      _glassElementBlurEnabled = preferences.getBool(_glassElementBlurEnabledKey) ?? true;
      final storedGlassBlurQuality = preferences.getString(_glassBlurQualityKey);
      _glassBlurQuality = const {'low', 'high'}.contains(storedGlassBlurQuality)
          ? storedGlassBlurQuality!
          : 'high';
      final storedGlassCornerScale = preferences.getDouble(_glassCornerRadiusScaleKey) ?? 1.0;
      _glassCornerRadiusScale = storedGlassCornerScale.isFinite
          ? storedGlassCornerScale.clamp(0.75, 1.25).toDouble()
          : 1.0;
      final storedCornerRadius = preferences.getDouble(_thumbnailCornerRadiusKey) ?? 10.0;
      _thumbnailCornerRadius = storedCornerRadius.isFinite
          ? storedCornerRadius.clamp(0.0, 45.0).toDouble()
          : 10.0;
      final storedLyricsTextSize = preferences.getDouble(_lyricsTextSizeKey) ?? 31.0;
      _lyricsTextSize = storedLyricsTextSize.isFinite
          ? storedLyricsTextSize.clamp(14.0, 44.0).toDouble()
          : 31.0;
      final storedLyricsLineSpacing = preferences.getDouble(_lyricsLineSpacingKey) ?? 1.22;
      _lyricsLineSpacing = storedLyricsLineSpacing.isFinite
          ? storedLyricsLineSpacing.clamp(0.8, 2.0).toDouble()
          : 1.22;
      final storedLyricsMotionStyle = preferences.getString(_lyricsMotionStyleKey) ?? 'motion';
      _lyricsMotionStyle = const {'motion', 'legacy', 'boring', 'plain'}.contains(storedLyricsMotionStyle)
          ? storedLyricsMotionStyle
          : 'motion';
      _lyricsGlow = preferences.getBool(_lyricsGlowKey) ?? false;
      _lyricsBloom = preferences.getBool(_lyricsBloomKey) ?? false;
      _lyricsSoftLight = preferences.getBool(_lyricsSoftLightKey) ?? false;
      final storedLyricsInactiveBlur = preferences.getDouble(_lyricsInactiveBlurKey) ?? 1.7;
      _lyricsInactiveBlur = storedLyricsInactiveBlur.isFinite
          ? storedLyricsInactiveBlur.clamp(0.0, 4.0).toDouble()
          : 1.7;
      final storedFontPath = preferences.getString(_customFontPathKey);
      final storedFontFamily = preferences.getString(_customFontFamilyKey);
      final storedFontName = preferences.getString(_customFontNameKey);
      if (storedFontPath != null && storedFontFamily != null && storedFontName != null) {
        try {
          await _loadCustomFontFile(storedFontPath, storedFontFamily);
          _customFontPath = storedFontPath;
          _customFontFamily = storedFontFamily;
          _customFontName = storedFontName;
        } catch (_) {
          await preferences.remove(_customFontPathKey);
          await preferences.remove(_customFontFamilyKey);
          await preferences.remove(_customFontNameKey);
        }
      }
      _showMiniPlayer = preferences.getBool(_nowPlayingMiniPlayerKey) ?? true;
      final storedPlayerStyle = preferences.getString(_nowPlayingPlayerStyleKey) ?? 'pocketlink';
      _nowPlayingPlayerStyle = const {'pocketlink', 'poster', 'lyrics'}.contains(storedPlayerStyle)
          ? storedPlayerStyle
          : 'pocketlink';
      _enableNowPlayingGestures = preferences.getBool(_nowPlayingGesturesKey) ?? true;
      _showStatsForNerds = preferences.getBool(_nowPlayingStatsForNerdsKey) ?? true;
      _audioOutputDriver = const {'system', 'aaudio'}
          .contains(preferences.getString(_audioOutputDriverKey))
          ? preferences.getString(_audioOutputDriverKey)!
          : 'system';
      _pacDspPreset =
          const {0, 1, 2, 3}.contains(preferences.getInt(_pacDspPresetKey))
              ? preferences.getInt(_pacDspPresetKey)!
              : 0;
      final storedPacEqBands = _decodeStoredPacEqBands(
        preferences.getString(_pacDspEqBandsKey),
      );
      _pacDspEqBands =
          storedPacEqBands ?? List<double>.filled(10, 0.0);
      _pacDspCustomEqEnabled =
          storedPacEqBands != null &&
          (preferences.getBool(_pacDspCustomEqEnabledKey) ?? false);
      final storedCrossfeedMix =
          preferences.getDouble(_pacDspCrossfeedMixKey) ?? 0.0;
      _pacDspCrossfeedMix = storedCrossfeedMix.isFinite
          ? storedCrossfeedMix.clamp(0.0, 1.0).toDouble()
          : 0.0;
      final storedStereoWidth =
          preferences.getDouble(_pacDspStereoWidthKey) ?? 1.0;
      _pacDspStereoWidth = storedStereoWidth.isFinite
          ? storedStereoWidth.clamp(0.0, 1.6).toDouble()
          : 1.0;
      final storedBassDb = preferences.getDouble(_pacDspBassKey) ?? 0.0;
      _pacDspBassDb = storedBassDb.isFinite
          ? storedBassDb.clamp(-12.0, 12.0).toDouble()
          : 0.0;
      final storedTrebleDb = preferences.getDouble(_pacDspTrebleKey) ?? 0.0;
      _pacDspTrebleDb = storedTrebleDb.isFinite
          ? storedTrebleDb.clamp(-12.0, 12.0).toDouble()
          : 0.0;
      _pacDspCompressorEnabled =
          preferences.getBool(_pacDspCompressorEnabledKey) ?? false;
      final storedCompressorThresholdDb =
          preferences.getDouble(_pacDspCompressorThresholdKey) ?? -12.0;
      _pacDspCompressorThresholdDb = storedCompressorThresholdDb.isFinite
          ? storedCompressorThresholdDb.clamp(-60.0, 0.0).toDouble()
          : -12.0;
      final storedCompressorRatio =
          preferences.getDouble(_pacDspCompressorRatioKey) ?? 3.0;
      _pacDspCompressorRatio = storedCompressorRatio.isFinite
          ? storedCompressorRatio.clamp(1.0, 20.0).toDouble()
          : 3.0;
      final storedCompressorKneeDb =
          preferences.getDouble(_pacDspCompressorKneeKey) ?? 6.0;
      _pacDspCompressorKneeDb = storedCompressorKneeDb.isFinite
          ? storedCompressorKneeDb.clamp(0.0, 24.0).toDouble()
          : 6.0;
      final storedCompressorAttackMs =
          preferences.getDouble(_pacDspCompressorAttackKey) ?? 8.0;
      _pacDspCompressorAttackMs = storedCompressorAttackMs.isFinite
          ? storedCompressorAttackMs.clamp(1.0, 100.0).toDouble()
          : 8.0;
      final storedCompressorReleaseMs =
          preferences.getDouble(_pacDspCompressorReleaseKey) ?? 120.0;
      _pacDspCompressorReleaseMs = storedCompressorReleaseMs.isFinite
          ? storedCompressorReleaseMs.clamp(10.0, 1000.0).toDouble()
          : 120.0;
      _pacDspLimiterEnabled =
          preferences.getBool(_pacDspLimiterEnabledKey) ?? false;
      _pacReplayGainEnabled =
          preferences.getBool(_pacReplayGainEnabledKey) ?? false;
      if (_pacDspCustomEqEnabled &&
          _pacDspRequiredHeadroom(
                _pacDspEqBands,
                _pacDspCrossfeedMix,
                _pacDspStereoWidth,
                bassDb: _pacDspBassDb,
                trebleDb: _pacDspTrebleDb,
              ) >
              18.0) {
        _pacDspCustomEqEnabled = false;
      }
      final storedAudioPlaybackRate = preferences.getDouble(_audioPlaybackRateKey) ?? 1.0;
      _audioPlaybackRate = storedAudioPlaybackRate.isFinite
          ? storedAudioPlaybackRate.clamp(0.5, 2.0).toDouble()
          : 1.0;
      _downloadConcurrency = const {1, 2, 3, 5}.contains(preferences.getInt(_downloadConcurrencyKey))
          ? preferences.getInt(_downloadConcurrencyKey)!
          : 2;
      _downloadWifiOnly = preferences.getBool(_downloadWifiOnlyKey) ?? false;
      _downloadAutoResume = preferences.getBool(_downloadAutoResumeKey) ?? true;
      final controlsTimeout = preferences.get(_videoControlsTimeoutKey);
      _videoControlsTimeoutSeconds = controlsTimeout is num ? controlsTimeout.toDouble() : 3.5;
      _videoSeekSeconds = preferences.getInt(_videoSeekSecondsKey) ?? 10;
      _videoDefaultSpeed = preferences.getDouble(_videoDefaultSpeedKey) ?? 1.0;
      _videoFitMode = preferences.getString(_videoFitModeKey) ?? 'contain';
      _videoGesturesEnabled = preferences.getBool(_videoGesturesKey) ?? true;
      _videoPinchZoomEnabled = preferences.getBool(_videoPinchZoomKey) ?? true;
      _videoTapToTogglePlayback = preferences.getBool(_videoTapToggleKey) ?? false;
      _videoSubtitleFontSize = preferences.getDouble(_videoSubtitleFontSizeKey) ?? 20;
      _videoSubtitleBackground = preferences.getBool(_videoSubtitleBackgroundKey) ?? true;
      _videoAutoFullscreen = preferences.getBool(_videoAutoFullscreenKey) ?? false;
      _videoFullscreenOrientation = preferences.getString(_videoFullscreenOrientationKey) ?? 'landscape';
      _discoverEnabled = preferences.getBool(_discoverEnabledKey) ?? true;
      _showDiscoverOnWelcome = preferences.getBool(_showDiscoverOnWelcomeKey) ?? true;
      _discoverLocalLossless = preferences.getBool(_discoverLocalLosslessKey) ?? true;
      _discoverLyrics = preferences.getBool(_discoverLyricsKey) ?? true;
      _discoverAutoQueue = preferences.getBool(_discoverAutoQueueKey) ?? true;
      _discoverArtwork = preferences.getBool(_discoverArtworkKey) ?? true;
      _discoverSpotlight = preferences.getBool(_discoverSpotlightKey) ?? true;
      _discoverArtistGrid = preferences.getBool(_discoverArtistGridKey) ?? false;
      _discoverMotion = preferences.getBool(_discoverMotionKey) ?? true;
      _discoverMotionSpeed = const {'fast', 'normal', 'slow'}
              .contains(preferences.getString(_discoverMotionSpeedKey))
          ? preferences.getString(_discoverMotionSpeedKey)!
          : 'normal';
      _discoverAudioQuality = const {'best_available', 'balanced', 'data_saver'}
          .contains(preferences.getString(_discoverAudioQualityKey))
          ? preferences.getString(_discoverAudioQualityKey)!
          : 'best_available';
      _discoverResolverProfile = const {'automatic', 'newpipe_first', 'player_api_first'}
          .contains(preferences.getString(_discoverResolverProfileKey))
          ? preferences.getString(_discoverResolverProfileKey)!
          : 'automatic';
      final storedRegion = preferences.getString(_discoverRegionKey);
      _discoverRegion = discoverRegions.containsKey(storedRegion) ? storedRegion! : 'IN';
      _musicButtonSwipeEnabled = preferences.getBool(_musicButtonSwipeEnabledKey) ?? true;
      _musicButtonSwipeLeftAction = _validMusicSwipeAction(preferences.getString(_musicButtonSwipeLeftActionKey), 'next');
      _musicButtonSwipeRightAction = _validMusicSwipeAction(preferences.getString(_musicButtonSwipeRightActionKey), 'previous');
      _musicButtonLongPressEnabled = preferences.getBool(_musicButtonLongPressEnabledKey) ?? true;
      _musicButtonShortcuts =
          await AppSettingsMigrations.migrateMusicButtonShortcuts(preferences);
      _showGlobalSearch = preferences.getBool(_homeSearchKey) ?? true;
      _showActiveTransfers = preferences.getBool(_homeTransfersKey) ?? true;
      _showStorageOverview = preferences.getBool(_homeStorageOverviewKey) ?? true;
      final storedPlaylistLayout = preferences.getString(_playlistLayoutStyleKey);
      _playlistLayoutStyle = const {'list', 'grid', 'flow', 'minimal'}.contains(storedPlaylistLayout)
          ? storedPlaylistLayout!
          : 'list';
      final sectionValues = _decodeStoredStringList(
        preferences.getString(_homeSectionOrderKey),
      );
      if (sectionValues != null &&
          sectionValues.isNotEmpty &&
          sectionValues.toSet().length == sectionValues.length &&
          sectionValues.every(homeSectionDefaults.contains)) {
        // Preserve an existing custom order when adding a new Home section.
        _homeSectionOrder = [
          ...sectionValues,
          ...homeSectionDefaults.where((id) => !sectionValues.contains(id)),
        ];
        if (_homeSectionOrder.length != sectionValues.length) {
          await preferences.setString(
            _homeSectionOrderKey,
            jsonEncode(_homeSectionOrder),
          );
        }
      }

      final navigationValues = _decodeStoredStringList(
        preferences.getString(_navigationOrderKey),
      );
      if (navigationValues != null &&
          navigationValues.length == navigationDefaults.length &&
          navigationValues.toSet().length == navigationDefaults.length &&
          navigationValues.toSet().containsAll(navigationDefaults)) {
        _navigationOrder = navigationValues;
      }

      final visibilityValues = _decodeStoredStringList(
        preferences.getString(_navigationVisibilityKey),
      );
      if (visibilityValues != null) {
        final values = visibilityValues.toSet();
        if (values.contains('home') &&
            values.length >= 2 &&
            values.every(navigationDefaults.contains)) {
          _visibleNavigationItems = values;
        }
      }
    } catch (_) {
      // Keep the default glass appearance if preferences are unavailable.
    }
    try {
      final values = await Future.wait([
        _storage.read(key: _themeKey),
        _storage.read(key: _downloadKey),
        _storage.read(key: _quickActionsKey),
        _storage.read(key: _libraryKey),
        _storage.read(key: _recentKey),
      ]);
      _themeMode = switch (values[0]) {
        'light' => ThemeMode.light,
        'dark' || 'amoled' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      _amoled = values[0] == 'amoled';
      _downloadDirectory = values[1];
      _showQuickActions = values[2] != 'false';
      _showLibrary = values[3] != 'false';
      _showRecentFiles = values[4] != 'false';
    } catch (_) {
      // Keep safe defaults when secure settings storage is unavailable.
    }
    _loaded = true;
    notifyListeners();
  }

  static Future<void> _loadCustomFontFile(String path, String family) async {
    if (_loadedCustomFontFamilies.contains(family)) return;
    final file = File(path);
    if (!await file.exists()) throw const FileSystemException('Custom font file is missing');
    final bytes = await file.readAsBytes();
    if (bytes.length < 4 || bytes.length > 20 * 1024 * 1024) {
      throw const FormatException('Custom font must be between 4 bytes and 20 MB');
    }
    final signature = String.fromCharCodes(bytes.take(4));
    final isTrueType = bytes[0] == 0 && bytes[1] == 1 && bytes[2] == 0 && bytes[3] == 0;
    if (!isTrueType && signature != 'OTTO') {
      throw const FormatException('Unsupported font file. Select a valid TTF or OTF font.');
    }
    final loader = FontLoader(family)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
    _loadedCustomFontFamilies.add(family);
  }

  static String _validMusicSwipeAction(String? action, String fallback) =>
      const {'next', 'previous', 'none'}.contains(action) ? action! : fallback;

  Future<void> setAudioPlaybackRate(double value) async {
    if (!value.isFinite) throw ArgumentError.value(value, 'value', 'Must be finite');
    final rate = value.clamp(0.5, 2.0).toDouble();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble(_audioPlaybackRateKey, rate);
    _audioPlaybackRate = rate;
    notifyListeners();
  }


}
