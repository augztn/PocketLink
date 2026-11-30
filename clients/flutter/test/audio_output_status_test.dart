import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/audio_output_status.dart';

void main() {
  group('AudioOutputStatus', () {
    test('publishes native USB hot-plug updates to Audio Lab listeners', () async {
      final update = AudioOutputStatus.changes.first;
      AudioOutputStatus.publishFromPlatform({
        'connected': true,
        'deviceName': 'USB DAC',
        'route': 'USB',
        'isUsbDac': true,
        'usbDacAvailable': true,
      });

      expect((await update).usbDacAvailable, isTrue);
    });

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

    test('parses USB DAC identity and USB Audio Class descriptors', () {
      final status = AudioOutputStatus.fromMap({
        'connected': true,
        'usbDacAvailable': true,
        'usbDescriptorDetails': {
          'manufacturer': 'Example Audio',
          'vendorId': 0x1234,
          'productId': 0xabcd,
          'uacVersion': '2.0',
          'audioInterfaceCount': 2,
          'streamingInterfaceCount': 1,
          'streamingEndpointCount': 2,
          'maxPowerMa': 500,
        },
      });
      expect(status.usbManufacturer, 'Example Audio');
      expect(status.usbVendorId, 0x1234);
      expect(status.usbProductId, 0xabcd);
      expect(status.usbUacVersion, '2.0');
      expect(status.usbAudioInterfaceCount, 2);
      expect(status.usbStreamingInterfaceCount, 1);
      expect(status.usbStreamingEndpointCount, 2);
      expect(status.usbMaxPowerMa, 500);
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
