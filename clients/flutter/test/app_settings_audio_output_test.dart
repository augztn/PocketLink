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

    test('persists PAC DSP presets and rejects unsupported values', () async {
      final settings = AppSettings.instance;
      await settings.setPacDspPreset(2);
      expect(settings.pacDspPreset, 2);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getInt('settings_pac_dsp_preset'), 2);

      await expectLater(settings.setPacDspPreset(9), throwsArgumentError);
      await settings.setPacDspPreset(0);
    });

    test('rejects unsupported output modes', () async {
      await expectLater(
        AppSettings.instance.setAudioOutputDriver('direct_usb'),
        throwsArgumentError,
      );
    });
  });
}
