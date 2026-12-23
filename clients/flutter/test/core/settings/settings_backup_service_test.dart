import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketlink_client/core/settings/settings_backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'settings_use_liquid_glass': true,
      'settings_progressive_blur': true,
      'settings_page_transitions_enabled': false,
      'settings_lyrics_animations_enabled': false,
      'settings_lyrics_glow': true,
      'settings_lyrics_bloom': true,
      'settings_lyrics_soft_light': true,
      'settings_glass_blur_strength': 13.0,
      'settings_lyrics_inactive_blur': 2.5,
      'settings_discover_enabled': false,
      'settings_discover_artwork': false,
      'settings_discover_spotlight': false,
      'settings_discover_artist_grid': true,
      'settings_discover_audio_quality': 'balanced',
      'settings_discover_resolver_profile': 'player_api_first',
      'settings_discover_region': 'JP',
      'settings_now_playing_player_style': 'poster',
      'saved_server_profiles': '[{"host":"private"}]',
    });
  });

  test('export includes supported preferences and excludes server data', () async {
    final bytes = await SettingsBackupService.exportBackup();
    final payload = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final settings = payload['settings'] as Map<String, dynamic>;

    expect(payload['app'], 'pocketlink');
    expect(payload['schemaVersion'], 3);
    expect((payload['integrity'] as Map<String, dynamic>)['algorithm'], 'SHA-256');
    expect((payload['integrity'] as Map<String, dynamic>)['digest'], matches(RegExp(r'^[0-9a-f]{64}
    expect(settings['settings_page_transitions_enabled'], isFalse);
    expect(settings['settings_lyrics_animations_enabled'], isFalse);
    expect(settings['settings_lyrics_glow'], isTrue);
    expect(settings['settings_lyrics_bloom'], isTrue);
    expect(settings['settings_lyrics_soft_light'], isTrue);
    expect(settings['settings_glass_blur_strength'], 13.0);
    expect(settings['settings_lyrics_inactive_blur'], 2.5);
    expect(settings['settings_discover_enabled'], isFalse);
    expect(settings['settings_discover_artwork'], isFalse);
    expect(settings['settings_discover_spotlight'], isFalse);
    expect(settings['settings_discover_artist_grid'], isTrue);
    expect(settings['settings_discover_audio_quality'], 'balanced');
    expect(settings['settings_discover_resolver_profile'], 'player_api_first');
    expect(settings['settings_discover_region'], 'JP');
    expect(settings['settings_now_playing_player_style'], 'poster');
    expect(settings.containsKey('saved_server_profiles'), isFalse);
  });

  test('import validates then restores supported preferences', () async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'app': 'pocketlink',
      'schemaVersion': 1,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': {
        'settings_use_liquid_glass': false,
        'settings_discover_spotlight': false,
        'settings_discover_artist_grid': true,
        'settings_discover_audio_quality': 'data_saver',
        'settings_discover_resolver_profile': 'newpipe_first',
        'settings_discover_region': 'US',
        'settings_now_playing_player_style': 'lyrics',
      },
    })));

    final restored = await SettingsBackupService.importBackup(bytes);
    final preferences = await SharedPreferences.getInstance();

    expect(restored, 7);
    expect(preferences.getBool('settings_use_liquid_glass'), isFalse);
    expect(preferences.getBool('settings_discover_spotlight'), isFalse);
    expect(preferences.getBool('settings_discover_artist_grid'), isTrue);
    expect(preferences.getString('settings_discover_audio_quality'), 'data_saver');
    expect(preferences.getString('settings_discover_resolver_profile'), 'newpipe_first');
    expect(preferences.getString('settings_discover_region'), 'US');
    expect(preferences.getString('settings_now_playing_player_style'), 'lyrics');
    expect(preferences.getString('saved_server_profiles'), contains('private'));
  });

  test('schema version 2 backups remain importable', () async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'app': 'pocketlink',
      'schemaVersion': 2,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': {'settings_use_liquid_glass': false},
    })));

    final restored = await SettingsBackupService.importBackup(bytes);
    final preferences = await SharedPreferences.getInstance();

    expect(restored, 1);
    expect(preferences.getBool('settings_use_liquid_glass'), isFalse);
  });

  test('schema version 1 backups remain importable', () async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'app': 'pocketlink',
      'schemaVersion': 1,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': {'settings_use_liquid_glass': false},
    })));

    final restored = await SettingsBackupService.importBackup(bytes);
    expect(restored, 1);
  });

  test('tampered schema version 3 backup is rejected before changing preferences', () async {
    final preferences = await SharedPreferences.getInstance();
    final original = preferences.getBool('settings_use_liquid_glass');
    final payload = jsonDecode(utf8.decode(await SettingsBackupService.exportBackup()))
        as Map<String, dynamic>;
    final settings = payload['settings'] as Map<String, dynamic>;
    settings['settings_use_liquid_glass'] = false;
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));

    await expectLater(
      SettingsBackupService.importBackup(bytes),
      throwsA(isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('SHA-256'),
      )),
    );
    expect(preferences.getBool('settings_use_liquid_glass'), original);
  });

  test('invalid backup is rejected without changing preferences', () async {
    final preferences = await SharedPreferences.getInstance();
    final original = preferences.getBool('settings_use_liquid_glass');

    await expectLater(
      SettingsBackupService.importBackup(
        Uint8List.fromList(utf8.encode('{"app":"not-pocketlink"}')),
      ),
      throwsFormatException,
    );

    expect(preferences.getBool('settings_use_liquid_glass'), original);
  });

  test('unknown keys and incorrect value types are rejected', () async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'app': 'pocketlink',
      'schemaVersion': 1,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': {'saved_server_profiles': 'must-not-import'},
    })));

    await expectLater(
      SettingsBackupService.importBackup(bytes),
      throwsFormatException,
    );
  });
}
)));
    expect(settings['settings_page_transitions_enabled'], isFalse);
    expect(settings['settings_lyrics_animations_enabled'], isFalse);
    expect(settings['settings_lyrics_glow'], isTrue);
    expect(settings['settings_lyrics_bloom'], isTrue);
    expect(settings['settings_lyrics_soft_light'], isTrue);
    expect(settings['settings_glass_blur_strength'], 13.0);
    expect(settings['settings_lyrics_inactive_blur'], 2.5);
    expect(settings['settings_discover_enabled'], isFalse);
    expect(settings['settings_discover_artwork'], isFalse);
    expect(settings['settings_discover_spotlight'], isFalse);
    expect(settings['settings_discover_artist_grid'], isTrue);
    expect(settings['settings_discover_audio_quality'], 'balanced');
    expect(settings['settings_discover_resolver_profile'], 'player_api_first');
    expect(settings['settings_discover_region'], 'JP');
    expect(settings['settings_now_playing_player_style'], 'poster');
    expect(settings.containsKey('saved_server_profiles'), isFalse);
  });

  test('import validates then restores supported preferences', () async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'app': 'pocketlink',
      'schemaVersion': 1,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': {
        'settings_use_liquid_glass': false,
        'settings_discover_spotlight': false,
        'settings_discover_artist_grid': true,
        'settings_discover_audio_quality': 'data_saver',
        'settings_discover_resolver_profile': 'newpipe_first',
        'settings_discover_region': 'US',
        'settings_now_playing_player_style': 'lyrics',
      },
    })));

    final restored = await SettingsBackupService.importBackup(bytes);
    final preferences = await SharedPreferences.getInstance();

    expect(restored, 7);
    expect(preferences.getBool('settings_use_liquid_glass'), isFalse);
    expect(preferences.getBool('settings_discover_spotlight'), isFalse);
    expect(preferences.getBool('settings_discover_artist_grid'), isTrue);
    expect(preferences.getString('settings_discover_audio_quality'), 'data_saver');
    expect(preferences.getString('settings_discover_resolver_profile'), 'newpipe_first');
    expect(preferences.getString('settings_discover_region'), 'US');
    expect(preferences.getString('settings_now_playing_player_style'), 'lyrics');
    expect(preferences.getString('saved_server_profiles'), contains('private'));
  });

  test('invalid backup is rejected without changing preferences', () async {
    final preferences = await SharedPreferences.getInstance();
    final original = preferences.getBool('settings_use_liquid_glass');

    await expectLater(
      SettingsBackupService.importBackup(
        Uint8List.fromList(utf8.encode('{"app":"not-pocketlink"}')),
      ),
      throwsFormatException,
    );

    expect(preferences.getBool('settings_use_liquid_glass'), original);
  });

  test('unknown keys and incorrect value types are rejected', () async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'app': 'pocketlink',
      'schemaVersion': 1,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': {'saved_server_profiles': 'must-not-import'},
    })));

    await expectLater(
      SettingsBackupService.importBackup(bytes),
      throwsFormatException,
    );
  });
}
