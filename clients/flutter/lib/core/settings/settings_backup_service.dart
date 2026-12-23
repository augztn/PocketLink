import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:shared_preferences/shared_preferences.dart';

/// Portable backup for non-sensitive client preferences only.
///
/// Server profiles, credentials, tokens, filesystem grants and device-specific
/// paths are deliberately excluded.
class SettingsBackupService {
  SettingsBackupService._();

  static const _schemaVersion = 3;
  static const _appId = 'pocketlink';
  static const _maxBackupBytes = 1024 * 1024;

  static const _booleanKeys = <String>{
    'settings_use_liquid_glass',
    'settings_animations_enabled',
    'settings_page_transitions_enabled',
    'settings_lyrics_animations_enabled',
    'settings_lyrics_glow',
    'settings_lyrics_bloom',
    'settings_lyrics_soft_light',
    'settings_progressive_blur',
    'settings_download_wifi_only',
    'settings_download_auto_resume',
    'settings_video_gestures',
    'settings_video_pinch_zoom',
    'settings_video_tap_toggle',
    'settings_video_subtitle_background',
    'settings_video_auto_fullscreen',
    'settings_music_button_swipe_enabled',
    'settings_music_button_long_press_enabled',
    'settings_now_playing_mini_player',
    'settings_now_playing_gestures',
    'settings_now_playing_stats_for_nerds',
    'settings_home_search',
    'settings_home_transfers',
    'settings_discover_enabled',
    'settings_discover_local_lossless',
    'settings_discover_lyrics',
    'settings_discover_auto_queue',
    'settings_discover_artwork',
    'settings_discover_spotlight',
    'settings_discover_artist_grid',
  };

  static const _integerKeys = <String>{
    'settings_download_concurrency',
    'settings_accent_color',
    'settings_video_seek_seconds',
  };

  static const _numberKeys = <String>{
    'settings_video_controls_timeout',
    'settings_video_default_speed',
    'settings_video_subtitle_font_size',
    'settings_animation_speed',
    'settings_blur_strength',
    'settings_glass_blur_strength',
    'settings_glass_corner_radius_scale',
    'settings_thumbnail_corner_radius',
    'settings_lyrics_text_size',
    'settings_lyrics_line_spacing',
    'settings_lyrics_inactive_blur',
  };

  static const _stringKeys = <String>{
    'settings_home_section_order',
    'settings_navigation_order',
    'settings_navigation_visibility',
    'settings_music_button_shortcuts',
    'settings_music_button_swipe_left_action',
    'settings_music_button_swipe_right_action',
    'settings_now_playing_scrubber_style',
    'settings_now_playing_theme',
    'settings_now_playing_player_style',
    'settings_video_fit_mode',
    'settings_video_fullscreen_orientation',
    'settings_lyrics_motion_style',
    'settings_discover_audio_quality',
    'settings_discover_resolver_profile',
    'settings_discover_region',
  };

  static Set<String> get _allowedKeys =>
      {..._booleanKeys, ..._integerKeys, ..._numberKeys, ..._stringKeys};

  static Object? _canonicalize(Object? value) {
    if (value is Map<String, dynamic>) {
      final keys = value.keys.toList()..sort();
      return <String, Object?>{
        for (final key in keys) key: _canonicalize(value[key]),
      };
    }
    if (value is List) {
      return value.map(_canonicalize).toList(growable: false);
    }
    return value;
  }

  static String _checksum(Map<String, dynamic> payload) {
    final canonical = jsonEncode(_canonicalize(payload));
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  static bool _isSha256Digest(String value) =>
      value.length == 64 &&
      value.codeUnits.every((unit) =>
          (unit >= 48 && unit <= 57) || (unit >= 97 && unit <= 102));

  static bool _isValidSetting(String key, Object? value) {
    if (_booleanKeys.contains(key)) return value is bool;
    if (key == 'settings_download_concurrency') return value is int && const {1, 2, 3, 5}.contains(value);
    if (key == 'settings_accent_color') return value is int && const {0xFF536DFE, 0xFF8B5CF6, 0xFFEC4899, 0xFFEF4444, 0xFFF97316, 0xFF22C55E, 0xFF14B8A6, 0xFF06B6D4}.contains(value);
    if (key == 'settings_video_seek_seconds') return value is int && const {5, 10, 15, 30}.contains(value);
    if (key == 'settings_now_playing_player_style') return value is String && const {'pocketlink', 'poster', 'lyrics'}.contains(value);
    if (key == 'settings_video_controls_timeout') return value is num && const [0.0, 2.0, 3.0, 3.5, 4.0, 5.0, 6.0, 8.0, 10.0, 12.0].contains(value);

    if (key == 'settings_video_subtitle_font_size') return value is double && value >= 14 && value <= 32;
    if (key == 'settings_animation_speed') return value is double && value >= 0.5 && value <= 2.0;
    if (key == 'settings_blur_strength' || key == 'settings_glass_blur_strength') return value is double && value >= 0 && value <= 32;
    if (key == 'settings_glass_corner_radius_scale') return value is double && value >= 0.75 && value <= 1.25;
    if (key == 'settings_thumbnail_corner_radius') return value is double && value >= 0 && value <= 45;
    if (key == 'settings_lyrics_text_size') return value is double && value >= 14 && value <= 44;
    if (key == 'settings_lyrics_line_spacing') return value is double && value >= 0.8 && value <= 2.0;
    if (key == 'settings_lyrics_inactive_blur') return value is double && value >= 0 && value <= 4;
    if (key == 'settings_video_default_speed') return value is double && const [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0, 4.0].contains(value);
    if (value is! String || value.length > 16384) return false;

    if (key == 'settings_music_button_swipe_left_action' ||
        key == 'settings_music_button_swipe_right_action') {
      return const {'next', 'previous', 'none'}.contains(value);
    }
    if (key == 'settings_now_playing_scrubber_style') {
      return const {'apple', 'wavy', 'classic', 'waveform'}.contains(value);
    }
    if (key == 'settings_now_playing_theme') {
      return const {'apple', 'blur', 'blurCard', 'gradient'}.contains(value);
    }
    if (key == 'settings_video_fit_mode') return const {'contain', 'cover', 'fill'}.contains(value);
    if (key == 'settings_video_fullscreen_orientation') {
      return const {'landscape', 'portrait', 'auto'}.contains(value);
    }
    if (key == 'settings_lyrics_motion_style') {
      return const {'motion', 'legacy', 'boring', 'plain'}.contains(value);
    }
    if (key == 'settings_discover_audio_quality') {
      return const {'best_available', 'balanced', 'data_saver'}.contains(value);
    }
    if (key == 'settings_discover_resolver_profile') {
      return const {'automatic', 'newpipe_first', 'player_api_first'}.contains(value);
    }
    if (key == 'settings_discover_region') {
      return const {
        'IN', 'US', 'GB', 'CA', 'AU', 'JP', 'KR', 'DE', 'FR', 'BR',
        'MX', 'ID', 'PH', 'SG', 'MY', 'TH', 'AE', 'SA', 'ZA', 'NG',
      }.contains(value);
    }

    if (const {
      'settings_home_section_order',
      'settings_navigation_order',
      'settings_navigation_visibility',
      'settings_music_button_shortcuts',
    }.contains(key)) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is! List || decoded.any((item) => item is! String)) return false;
        final items = decoded.cast<String>();
        if (items.toSet().length != items.length) return false;
        if (key == 'settings_home_section_order') {
          return items.length == 5 && items.toSet().containsAll(
            const {'search', 'quick', 'transfers', 'continue', 'recent'},
          );
        }
        if (key == 'settings_navigation_order') {
          return items.length == 4 && items.toSet().containsAll(
            const {'home', 'explore', 'files', 'browse'},
          );
        }
        if (key == 'settings_navigation_visibility') {
          return items.length >= 2 && items.contains('home') &&
              items.every((item) => const {'home', 'explore', 'files', 'browse'}.contains(item));
        }
        const destinations = {
          'explore', 'files', 'music', 'videos', 'photos',
          'documents', 'favorites', 'upload', 'search',
        };
        return items.isNotEmpty && items.every(destinations.contains);
      } on FormatException {
        return false;
      }
    }
    return false;
  }

  static Future<Uint8List> exportBackup() async {
    final preferences = await SharedPreferences.getInstance();
    final settings = <String, Object>{};
    for (final key in _allowedKeys) {
      final value = preferences.get(key);
      if (value != null) settings[key] = value;
    }
    final payload = <String, dynamic>{
      'app': _appId,
      'schemaVersion': _schemaVersion,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': settings,
    };
    payload['integrity'] = <String, String>{
      'algorithm': 'SHA-256',
      'digest': _checksum(payload),
    };
    final bytes = Uint8List.fromList(utf8.encode(
      const JsonEncoder.withIndent('  ').convert(payload),
    ));
    if (bytes.length > _maxBackupBytes) {
      throw const FormatException('Settings backup is unexpectedly large.');
    }
    return bytes;
  }

  /// Validates the complete document before changing any stored preference.
  /// If a write fails, restores the previous values before returning the error.
  static Future<int> importBackup(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > _maxBackupBytes) {
      throw const FormatException('Invalid settings backup size.');
    }

    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: false));
    if (decoded is! Map<String, dynamic> ||
        decoded['app'] != _appId ||
        decoded['schemaVersion'] is! int ||
        !const {1, 2, 3}.contains(decoded['schemaVersion']) ||
        decoded['createdAt'] is! String ||
        DateTime.tryParse(decoded['createdAt'] as String) == null ||
        decoded['settings'] is! Map<String, dynamic>) {
      throw const FormatException('This is not a supported PocketLink settings backup.');
    }

    final schemaVersion = decoded['schemaVersion'] as int;
    if (schemaVersion >= 3) {
      final integrity = decoded['integrity'];
      if (integrity is! Map<String, dynamic> ||
          integrity['algorithm'] != 'SHA-256' ||
          integrity['digest'] is! String ||
          integrity['digest'] is! String) {
        throw const FormatException('The settings backup has no valid integrity metadata.');
      }
      final digest = integrity['digest'] as String;
      if (!_isSha256Digest(digest)) {
        throw const FormatException('The settings backup has no valid integrity metadata.');
      }
      final payload = Map<String, dynamic>.from(decoded)..remove('integrity');
      if (_checksum(payload) != digest) {
        throw const FormatException('The settings backup failed its SHA-256 integrity check.');
      }
    }

    final incoming = decoded['settings'] as Map<String, dynamic>;
    if (incoming.length > _allowedKeys.length ||
        incoming.keys.any((key) => !_allowedKeys.contains(key))) {
      throw const FormatException('The backup contains unsupported settings.');
    }

    for (final entry in incoming.entries) {
      final value = entry.value;
      if (!_isValidSetting(entry.key, value)) {
        throw FormatException('Invalid value for ${entry.key}.');
      }
    }

    final preferences = await SharedPreferences.getInstance();
    final previous = <String, Object?>{
      for (final key in _allowedKeys) key: preferences.get(key),
    };

    try {
      for (final key in _allowedKeys) {
        final value = incoming[key];
        if (value == null) {
          await preferences.remove(key);
          continue;
        }
        final success = switch (value) {
          bool v => await preferences.setBool(key, v),
          int v => await preferences.setInt(key, v),
          double v => await preferences.setDouble(key, v),
          String v => await preferences.setString(key, v),
          _ => false,
        };
        if (!success) throw StateError('Could not restore $key.');
      }
    } catch (_) {
      for (final entry in previous.entries) {
        final value = entry.value;
        if (value == null) {
          await preferences.remove(entry.key);
        } else {
          switch (value) {
            case bool v:
              await preferences.setBool(entry.key, v);
              break;
            case int v:
              await preferences.setInt(entry.key, v);
              break;
            case double v:
              await preferences.setDouble(entry.key, v);
              break;
            case String v:
              await preferences.setString(entry.key, v);
              break;
            case List<String> v:
              await preferences.setStringList(entry.key, v);
              break;
          }
        }
      }
      rethrow;
    }
    return incoming.length;
  }
}
).hasMatch(integrity['digest'] as String)) {
        throw const FormatException('The settings backup has no valid integrity metadata.');
      }
      final payload = Map<String, dynamic>.from(decoded)..remove('integrity');
      if (_checksum(payload) != integrity['digest']) {
        throw const FormatException('The settings backup failed its SHA-256 integrity check.');
      }
    }

    final incoming = decoded['settings'] as Map<String, dynamic>;
    if (incoming.length > _allowedKeys.length ||
        incoming.keys.any((key) => !_allowedKeys.contains(key))) {
      throw const FormatException('The backup contains unsupported settings.');
    }

    for (final entry in incoming.entries) {
      final value = entry.value;
      if (!_isValidSetting(entry.key, value)) {
        throw FormatException('Invalid value for ${entry.key}.');
      }
    }

    final preferences = await SharedPreferences.getInstance();
    final previous = <String, Object?>{
      for (final key in _allowedKeys) key: preferences.get(key),
    };

    try {
      for (final key in _allowedKeys) {
        final value = incoming[key];
        if (value == null) {
          await preferences.remove(key);
          continue;
        }
        final success = switch (value) {
          bool v => await preferences.setBool(key, v),
          int v => await preferences.setInt(key, v),
          double v => await preferences.setDouble(key, v),
          String v => await preferences.setString(key, v),
          _ => false,
        };
        if (!success) throw StateError('Could not restore $key.');
      }
    } catch (_) {
      for (final entry in previous.entries) {
        final value = entry.value;
        if (value == null) {
          await preferences.remove(entry.key);
        } else {
          switch (value) {
            case bool v:
              await preferences.setBool(entry.key, v);
              break;
            case int v:
              await preferences.setInt(entry.key, v);
              break;
            case double v:
              await preferences.setDouble(entry.key, v);
              break;
            case String v:
              await preferences.setString(entry.key, v);
              break;
            case List<String> v:
              await preferences.setStringList(entry.key, v);
              break;
          }
        }
      }
      rethrow;
    }
    return incoming.length;
  }
}
