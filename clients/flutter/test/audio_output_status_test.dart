import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/audio_output_status.dart';

void main() {
  group('AudioOutputStatus', () {
    test('parses supported rates, depths, channel counts and bit-perfect profiles', () {
      final status = AudioOutputStatus.fromMap({
        'connected': true,
        'deviceName': 'USB DAC',
        'route': 'USB',
        'isUsbDac': true,
        'sampleRatesHz': [44100, 96000],
        'bitDepths': [16, 24, 32],
        'encodings': ['16-bit PCM', '24-bit packed PCM', '32-bit float PCM'],
        'channelCounts': [2, 6],
        'bitPerfectProfiles': [
          {'sampleRateHz': 96000, 'bitDepth': 24},
        ],
        'systemMixerRateHz': 48000,
        'androidApi': 35,
      });

      expect(status.connected, isTrue);
      expect(status.isUsbDac, isTrue);
      expect(status.sampleRateLabel, '44.1 kHz, 96 kHz');
      expect(status.bitDepthLabel, '16-bit, 24-bit, 32-bit');
      expect(status.encodingLabel, '16-bit PCM, 24-bit packed PCM, 32-bit float PCM');
      expect(status.channelCountLabel, '2 ch, 6 ch');
      expect(status.bitPerfectProfileLabel, '24-bit PCM / 96 kHz');
    });

    test('keeps unavailable mixer profiles distinct from an empty profile list', () {
      final unsupported = AudioOutputStatus.fromMap({
        'connected': false,
      });
      final noProfiles = AudioOutputStatus.fromMap({
        'connected': true,
        'isUsbDac': true,
        'bitPerfectProfiles': [],
      });

      expect(unsupported.bitPerfectProfiles, isNull);
      expect(unsupported.bitPerfectProfileLabel, 'Not exposed by this Android version');
      expect(noProfiles.bitPerfectProfiles, isEmpty);
      expect(noProfiles.bitPerfectProfileLabel, 'No bit-perfect mixer profile reported');
    });
  });
}
