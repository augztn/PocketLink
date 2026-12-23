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
      await expectLater(
        settings.setPacDspEqBands(gains, crossfeedMix: 1.1),
        throwsArgumentError,
      );
      await expectLater(
        settings.setPacDspEqBands(gains, stereoWidth: 2.0),
        throwsArgumentError,
      );
      await settings.setPacDspPreset(0);
    });

    test('persists validated custom PAC EQ bands', () async {
      final settings = AppSettings.instance;
      final gains = <double>[2, 1.5, 1, 0.5, 0, -0.5, -1, -1.5, -2, -2.5];
      await settings.setPacDspEqBands(
        gains,
        crossfeedMix: 0.25,
        stereoWidth: 1.2,
      );

      expect(settings.pacDspCustomEqEnabled, isTrue);
      expect(settings.pacDspEqBands, gains);
      expect(settings.pacDspCrossfeedMix, 0.25);
      expect(settings.pacDspStereoWidth, 1.2);
      final preferences = await SharedPreferences.getInstance();
      expect(
        preferences.getString('settings_pac_dsp_eq_bands'),
        '[2.0,1.5,1.0,0.5,0.0,-0.5,-1.0,-1.5,-2.0,-2.5]',
      );
      expect(
        preferences.getBool('settings_pac_dsp_custom_eq_enabled'),
        isTrue,
      );
      expect(preferences.getDouble('settings_pac_dsp_crossfeed_mix'), 0.25);
      expect(preferences.getDouble('settings_pac_dsp_stereo_width'), 1.2);
      await expectLater(
        settings.setPacDspEqBands(List<double>.filled(9, 0)),
        throwsArgumentError,
      );
      await expectLater(
        settings.setPacDspEqBands([13, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        throwsArgumentError,
      );
      await expectLater(
        settings.setPacDspEqBands(List<double>.filled(10, 2.0)),
        throwsArgumentError,
      );
      await settings.setPacDspPreset(0);
      expect(settings.pacDspCustomEqEnabled, isFalse);
    });

    test('rejects unsupported output modes', () async {
      await expectLater(
        AppSettings.instance.setAudioOutputDriver('direct_usb'),
        throwsArgumentError,
      );
    });
  });
}
