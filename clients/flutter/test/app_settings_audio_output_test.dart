import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocketlink_client/core/settings/app_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings audio output driver', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('persists the selected system and AAudio modes', () async {
      final settings = AppSettings.instance;
      await settings.setAudioOutputDriver('system');
      await settings.setAudioOutputDriver('aaudio');

      expect(settings.audioOutputDriver, 'aaudio');
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('settings_audio_output_driver'), 'aaudio');

      await settings.setAudioOutputDriver('system');
      expect(settings.audioOutputDriver, 'system');
      expect(preferences.getString('settings_audio_output_driver'), 'system');
    });

    test('rejects unsupported output modes', () async {
      await expectLater(
        AppSettings.instance.setAudioOutputDriver('direct_usb'),
        throwsArgumentError,
      );
    });
  });
}
