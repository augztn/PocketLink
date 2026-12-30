import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketlink_client/core/settings/app_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
  });

  test('first-screen Discover visibility defaults on and persists', () async {
    final settings = AppSettings.instance;
    expect(settings.showDiscoverOnWelcome, isTrue);

    await settings.setShowDiscoverOnWelcome(false);
    expect(settings.showDiscoverOnWelcome, isFalse);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('settings_show_discover_on_welcome'), isFalse);

    await settings.reloadPreferences();
    expect(settings.showDiscoverOnWelcome, isFalse);
    await settings.setShowDiscoverOnWelcome(true);
    expect(settings.showDiscoverOnWelcome, isTrue);
  });

  test('Discover preferences persist and reload', () async {
    final settings = AppSettings.instance;
    expect(settings.discoverArtistGrid, isFalse);
    await settings.setDiscoverOptions(
      enabled: false,
      localLossless: false,
      lyrics: false,
      autoQueue: false,
      artwork: false,
      spotlight: false,
      artistGrid: false,
    );
    await settings.setDiscoverPlaybackOptions(
      audioQuality: 'data_saver',
      resolverProfile: 'player_api_first',
      region: 'JP',
    );

    final preferences = await SharedPreferences.getInstance();
    expect(settings.discoverEnabled, isFalse);
    expect(settings.discoverLocalLossless, isFalse);
    expect(settings.discoverLyrics, isFalse);
    expect(settings.discoverAutoQueue, isFalse);
    expect(settings.discoverArtwork, isFalse);
    expect(settings.discoverSpotlight, isFalse);
    expect(settings.discoverArtistGrid, isFalse);
    expect(settings.discoverAudioQuality, 'data_saver');
    expect(settings.discoverResolverProfile, 'player_api_first');
    expect(settings.discoverRegion, 'JP');
    expect(preferences.getBool('settings_discover_enabled'), isFalse);
    expect(preferences.getBool('settings_discover_spotlight'), isFalse);
    expect(preferences.getBool('settings_discover_artist_grid'), isFalse);
    expect(preferences.getString('settings_discover_audio_quality'), 'data_saver');
    expect(preferences.getString('settings_discover_resolver_profile'), 'player_api_first');
    expect(preferences.getString('settings_discover_region'), 'JP');

    await settings.reloadPreferences();
    expect(settings.discoverEnabled, isFalse);
    expect(settings.discoverLocalLossless, isFalse);
    expect(settings.discoverLyrics, isFalse);
    expect(settings.discoverAutoQueue, isFalse);
    expect(settings.discoverArtwork, isFalse);
    expect(settings.discoverSpotlight, isFalse);
    expect(settings.discoverArtistGrid, isFalse);
    expect(settings.discoverAudioQuality, 'data_saver');
    expect(settings.discoverResolverProfile, 'player_api_first');
    expect(settings.discoverRegion, 'JP');
    await expectLater(
      settings.setDiscoverPlaybackOptions(audioQuality: 'lossless'),
      throwsArgumentError,
    );
    await expectLater(
      settings.setDiscoverPlaybackOptions(resolverProfile: 'fake'),
      throwsArgumentError,
    );
    await expectLater(
      settings.setDiscoverPlaybackOptions(region: 'ZZ'),
      throwsArgumentError,
    );
  });

  test('battery saver preference defaults off and persists', () async {
    final settings = AppSettings.instance;
    expect(settings.batterySaverEnabled, isFalse);

    await settings.setBatterySaverEnabled(true);
    expect(settings.batterySaverEnabled, isTrue);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('settings_battery_saver_enabled'), isTrue);

    await settings.reloadPreferences();
    expect(settings.batterySaverEnabled, isTrue);
    await settings.setBatterySaverEnabled(false);
    expect(settings.batterySaverEnabled, isFalse);
  });

  test('Liquid Glass defaults on and explicit preference persists', () async {
    final settings = AppSettings.instance;
    expect(settings.useLiquidGlass, isTrue);

    await settings.setUseLiquidGlass(false);

    final preferences = await SharedPreferences.getInstance();
    expect(settings.useLiquidGlass, isFalse);
    expect(preferences.getBool('settings_use_liquid_glass'), isFalse);

    await settings.setUseLiquidGlass(true);
    expect(settings.useLiquidGlass, isTrue);
    expect(preferences.getBool('settings_use_liquid_glass'), isTrue);
  });


  test('explicitly disabled Liquid Glass remains disabled after reload', () async {
    SharedPreferences.setMockInitialValues({
      'settings_use_liquid_glass': false,
    });
    await AppSettings.instance.reloadPreferences();
    expect(AppSettings.instance.useLiquidGlass, isFalse);
  });

  test('customisation motion, blur and lyrics effects persist and validate', () async {
    final settings = AppSettings.instance;

    await settings.setPageTransitionsEnabled(false);
    await settings.setLyricsAnimationsEnabled(false);
    await settings.setGlassBlurStrength(12);
    await settings.setLyricsOptions(
      glow: true,
      bloom: true,
      softLight: true,
      inactiveBlur: 2.5,
    );

    final preferences = await SharedPreferences.getInstance();
    expect(settings.pageTransitionsEnabled, isFalse);
    expect(settings.lyricsAnimationsEnabled, isFalse);
    expect(settings.glassBlurStrength, 12);
    expect(settings.blurStrength, 12);
    expect(settings.lyricsGlow, isTrue);
    expect(settings.lyricsBloom, isTrue);
    expect(settings.lyricsSoftLight, isTrue);
    expect(settings.lyricsInactiveBlur, 2.5);
    expect(preferences.getBool('settings_page_transitions_enabled'), isFalse);
    expect(preferences.getBool('settings_lyrics_animations_enabled'), isFalse);
    expect(preferences.getDouble('settings_glass_blur_strength'), 12);
    expect(preferences.getDouble('settings_blur_strength'), 12);
    expect(preferences.getDouble('settings_shared_blur_strength'), 12);
    expect(preferences.getBool('settings_lyrics_glow'), isTrue);
    expect(preferences.getBool('settings_lyrics_bloom'), isTrue);
    expect(preferences.getBool('settings_lyrics_soft_light'), isTrue);
    expect(preferences.getDouble('settings_lyrics_inactive_blur'), 2.5);

    await settings.reloadPreferences();
    expect(settings.pageTransitionsEnabled, isFalse);
    expect(settings.lyricsAnimationsEnabled, isFalse);
    expect(settings.glassBlurStrength, 12);
    expect(settings.blurStrength, 12);
    expect(settings.lyricsGlow, isTrue);
    expect(settings.lyricsBloom, isTrue);
    expect(settings.lyricsSoftLight, isTrue);
    expect(settings.lyricsInactiveBlur, 2.5);

    await expectLater(settings.setGlassBlurStrength(51), throwsArgumentError);
    await expectLater(settings.setLyricsOptions(inactiveBlur: 4.1), throwsArgumentError);
  });

  test('imported playlist layout styles default, persist and validate', () async {
    final settings = AppSettings.instance;
    expect(settings.playlistLayoutStyle, 'list');

    await settings.setPlaylistLayoutStyle('grid');
    await settings.setPlaylistLayoutStyle('flow');

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('settings_playlist_layout_style'), 'flow');

    await settings.reloadPreferences();
    expect(settings.playlistLayoutStyle, 'flow');

    await settings.setPlaylistLayoutStyle('minimal');
    await settings.reloadPreferences();
    expect(settings.playlistLayoutStyle, 'minimal');
    await settings.setPlaylistLayoutStyle('list');
    await settings.reloadPreferences();
    expect(settings.playlistLayoutStyle, 'list');
    await settings.setPlaylistLayoutStyle('grid');
    await settings.reloadPreferences();
    expect(settings.playlistLayoutStyle, 'grid');

    await expectLater(settings.setPlaylistLayoutStyle('tiles'), throwsArgumentError);
  });

  test('unsupported stored playlist layout falls back to List', () async {
    SharedPreferences.setMockInitialValues({
      'settings_playlist_layout_style': 'unsupported',
    });
    await AppSettings.instance.reloadPreferences();
    expect(AppSettings.instance.playlistLayoutStyle, 'list');
  });

  test('shared blur strength defaults to 25 and accepts the 0–50 range', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    final settings = AppSettings.instance;
    expect(settings.blurStrength, 25);
    expect(settings.glassBlurStrength, 25);

    await settings.setBlurStrength(50);
    expect(settings.blurStrength, 50);
    expect(settings.glassBlurStrength, 50);
    await expectLater(settings.setBlurStrength(51), throwsArgumentError);
  });

  test('legacy blur strengths migrate to one shared value', () async {
    SharedPreferences.setMockInitialValues({
      'settings_blur_strength': 28.0,
      'settings_glass_blur_strength': 16.0,
    });
    await AppSettings.instance.reloadPreferences();

    final settings = AppSettings.instance;
    expect(settings.blurStrength, 22);
    expect(settings.glassBlurStrength, 22);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getDouble('settings_shared_blur_strength'), 22);
    expect(preferences.getDouble('settings_blur_strength'), 22);
    expect(preferences.getDouble('settings_glass_blur_strength'), 22);
  });

  test('glass element blur and quality profile persist and validate', () async {
    final settings = AppSettings.instance;
    expect(settings.glassElementBlurEnabled, isTrue);
    expect(settings.glassBlurQuality, 'high');

    await settings.setGlassElementBlurEnabled(false);
    await settings.setGlassBlurQuality('low');

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('settings_glass_element_blur_enabled'), isFalse);
    expect(preferences.getString('settings_glass_blur_quality'), 'low');

    await settings.reloadPreferences();
    expect(settings.glassElementBlurEnabled, isFalse);
    expect(settings.glassBlurQuality, 'low');

    await expectLater(settings.setGlassBlurQuality('medium'), throwsArgumentError);
  });

  test('Now Playing style defaults to PocketLink and persists', () async {
    final settings = AppSettings.instance;
    expect(settings.nowPlayingPlayerStyle, 'pocketlink');

    await settings.setNowPlayingPlayerStyle('poster');
    expect(settings.nowPlayingPlayerStyle, 'poster');

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('settings_now_playing_player_style'), 'poster');

    await settings.reloadPreferences();
    expect(settings.nowPlayingPlayerStyle, 'poster');
    await settings.setNowPlayingPlayerStyle('lyrics');
    expect(settings.nowPlayingPlayerStyle, 'lyrics');

    await expectLater(
      settings.setNowPlayingPlayerStyle('not-a-style'),
      throwsArgumentError,
    );
  });

  test('media settings persist, validate and reset through the facade', () async {
    final settings = AppSettings.instance;

    await settings.setDownloadOptions(concurrency: 3, wifiOnly: true, autoResume: false);
    await settings.setNowPlayingOptions(miniPlayer: false, gestures: false, statsForNerds: false);
    await settings.setVideoPlayerOptions(
      controlsTimeoutSeconds: 5,
      seekSeconds: 15,
      defaultSpeed: 1.5,
      fitMode: 'cover',
      gesturesEnabled: false,
      pinchZoomEnabled: false,
      tapToTogglePlayback: true,
      subtitleFontSize: 24,
      subtitleBackground: false,
      autoFullscreen: true,
      fullscreenOrientation: 'portrait',
    );

    final preferences = await SharedPreferences.getInstance();
    expect(settings.downloadConcurrency, 3);
    expect(settings.downloadWifiOnly, isTrue);
    expect(settings.downloadAutoResume, isFalse);
    expect(settings.showMiniPlayer, isFalse);
    expect(settings.enableNowPlayingGestures, isFalse);
    expect(settings.showStatsForNerds, isFalse);
    expect(settings.videoControlsTimeoutSeconds, 5);
    expect(settings.videoSeekSeconds, 15);
    expect(settings.videoDefaultSpeed, 1.5);
    expect(settings.videoFitMode, 'cover');
    expect(settings.videoGesturesEnabled, isFalse);
    expect(settings.videoPinchZoomEnabled, isFalse);
    expect(settings.videoTapToTogglePlayback, isTrue);
    expect(settings.videoSubtitleFontSize, 24);
    expect(settings.videoSubtitleBackground, isFalse);
    expect(settings.videoAutoFullscreen, isTrue);
    expect(settings.videoFullscreenOrientation, 'portrait');
    expect(preferences.getInt('settings_download_concurrency'), 3);
    expect(preferences.getString('settings_video_fit_mode'), 'cover');

    await expectLater(settings.setDownloadOptions(concurrency: 4), throwsArgumentError);

    await settings.resetNowPlayingOptions();
    await settings.resetVideoPlayerOptions();
    expect(settings.showMiniPlayer, isTrue);
    expect(settings.enableNowPlayingGestures, isTrue);
    expect(settings.showStatsForNerds, isTrue);
    expect(settings.videoSeekSeconds, 10);
    expect(settings.videoDefaultSpeed, 1);
    expect(settings.videoFitMode, 'contain');
    expect(settings.videoFullscreenOrientation, 'landscape');
    expect(preferences.getInt('settings_video_seek_seconds'), isNull);
  });
  test('Audio Lab playback rate defaults, persists and validates', () async {
    final settings = AppSettings.instance;
    expect(settings.audioPlaybackRate, 1.0);

    await settings.setAudioPlaybackRate(1.35);
    expect(settings.audioPlaybackRate, 1.35);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getDouble('settings_audio_playback_rate'), 1.35);

    await settings.reloadPreferences();
    expect(settings.audioPlaybackRate, 1.35);

    await settings.setAudioPlaybackRate(3.0);
    expect(settings.audioPlaybackRate, 2.0);
    await expectLater(
      settings.setAudioPlaybackRate(double.nan),
      throwsArgumentError,
    );
  });

}
