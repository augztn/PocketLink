import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/audio_output_status.dart';

void main() {
  group('AudioEngineOutputStatus', () {
    test('reports the PCM format sent by the audio output driver', () {
      const output = AudioEngineOutputStatus(
        driver: 'audiotrack',
        device: 'auto',
        sampleFormat: 'flt',
        sampleRateHz: 48000,
        channelCount: 2,
      );
      expect(output.driver, 'audiotrack');
      expect(output.formatLabel, 'flt / 48 kHz / 2 ch');
    });

    test('reports unavailable output properties without inventing a format', () {
      const output = AudioEngineOutputStatus();
      expect(output.formatLabel, 'Unavailable');
    });
  });

  group('CastOutputDevice', () {
    test('parses discovered Cast routes and selection state', () {
      final device = CastOutputDevice.fromMap({
        'id': 'cast-route-1',
        'name': 'Living Room speaker',
        'description': 'Google Cast speaker',
        'selected': true,
      });
      expect(device.id, 'cast-route-1');
      expect(device.name, 'Living Room speaker');
      expect(device.description, 'Google Cast speaker');
      expect(device.selected, isTrue);
    });
  });

  group('AudioOutputStatus', () {
    test('parses USB DAC capabilities and bit-perfect mixer profiles', () {
      final status = AudioOutputStatus.fromMap({
        'connected': true,
        'deviceName': 'USB DAC',
        'route': 'USB',
        'isUsbDac': true,
        'deviceId': 12,
        'expectedDeviceName': 'USB DAC',
        'expectedDeviceId': 12,
        'expectedRoute': 'USB',
        'expectedIsUsbDac': true,
        'usbDacAvailable': true,
        'usbDacCandidateName': 'USB DAC',
        'usbDacCandidateId': 12,
        'sampleRatesHz': [44100, 48000, 96000, 192000],
        'bitDepths': [16, 24, 32],
        'bitPerfectProfiles': [
          {'sampleRateHz': 96000, 'bitDepth': 24, 'encoding': '24-bit packed PCM', 'channelCount': 2},
          {'sampleRateHz': 192000, 'bitDepth': 24, 'encoding': '24-bit packed PCM', 'channelCount': 2},
        ],
        'preferredMixerProfile': {'sampleRateHz': 96000, 'bitDepth': 24, 'encoding': '24-bit packed PCM', 'channelCount': 2, 'mixerBehavior': 1},
        'systemMixerRateHz': 48000,
        'androidApi': 35,
      });

      expect(status.connected, isTrue);
      expect(status.isUsbDac, isTrue);
      expect(status.deviceId, 12);
      expect(status.expectedDeviceName, 'USB DAC');
      expect(status.expectedDeviceId, 12);
      expect(status.expectedIsUsbDac, isTrue);
      expect(status.usbDacAvailable, isTrue);
      expect(status.usbDacCandidateName, 'USB DAC');
      expect(status.usbDacCandidateId, 12);
      expect(status.isBitPerfectPreferenceSet, isTrue);
      expect(status.supportsBitPerfect(sampleRateHz: 96000, encoding: '24-bit packed PCM', channelCount: 2), isTrue);
      expect(status.supportsBitPerfect(sampleRateHz: 44100, encoding: '24-bit packed PCM', channelCount: 2), isFalse);
      expect(status.deviceName, 'USB DAC');
      expect(status.sampleRateLabel, '44.1 kHz, 48 kHz, 96 kHz, 192 kHz');
      expect(status.bitDepthLabel, '16-bit, 24-bit, 32-bit');
      expect(
        status.bitPerfectProfileLabel,
        '24-bit packed PCM / 96 kHz / 2 ch, 24-bit packed PCM / 192 kHz / 2 ch',
      );
      expect(status.systemMixerRateHz, 48000);
    });

    test('asks for a USB DAC before reporting mixer profile availability', () {
      final noUsb = AudioOutputStatus.fromMap({
        'connected': true,
        'isUsbDac': false,
        'bitPerfectProfiles': [],
        'androidApi': 35,
      });
      expect(noUsb.bitPerfectProfileLabel, 'Connect a USB DAC to inspect mixer profiles');
    });

    test('distinguishes unavailable mixer API from no supported profiles', () {
      final oldAndroid = AudioOutputStatus.fromMap({
        'connected': true,
        'bitPerfectProfiles': null,
        'androidApi': 33,
      });
      final noProfiles = AudioOutputStatus.fromMap({
        'connected': true,
        'isUsbDac': true,
        'bitPerfectProfiles': [],
        'androidApi': 35,
      });

      expect(
        oldAndroid.bitPerfectProfileLabel,
        'Not exposed by this Android version',
      );
      expect(
        noProfiles.bitPerfectProfileLabel,
        'No bit-perfect mixer profile reported',
      );
    });

    test('ignores invalid capability entries', () {
      final status = AudioOutputStatus.fromMap({
        'connected': true,
        'sampleRatesHz': [44100, -1, '96000'],
        'bitDepths': [16, 0, '24'],
        'bitPerfectProfiles': [
          {'sampleRateHz': 96000, 'bitDepth': 24},
          {'sampleRateHz': 0, 'bitDepth': 16},
        ],
      });

      expect(status.sampleRatesHz, [44100]);
      expect(status.bitDepths, [16]);
      expect(status.bitPerfectProfiles, hasLength(1));
    });

    test('parses connected outputs and active route state', () {
      final status = AudioOutputStatus.fromMap({
        'outputDevices': [
          {'id': 2, 'name': 'Phone speaker', 'route': 'Phone speaker', 'type': 2, 'active': true, 'routeConfirmed': true},
          {'id': 8, 'name': 'USB DAC', 'route': 'USB', 'type': 11, 'isUsb': true, 'active': false, 'routeConfirmed': false},
        ],
      });

      expect(status.outputDevices, hasLength(2));
      expect(status.outputDevices.first.name, 'Phone speaker');
      expect(status.outputDevices.first.active, isTrue);
      expect(status.outputDevices.first.routeConfirmed, isTrue);
      expect(status.outputDevices.last.isUsb, isTrue);
      expect(status.outputDevices.last.active, isFalse);
      expect(status.outputDevices.last.routeConfirmed, isFalse);
    });

    test('keeps a Cast session separate from the active Android audio route', () {
      final status = AudioOutputStatus.fromMap({
        'route': 'Phone speaker',
        'expectedRoute': 'Phone speaker',
        'castConnected': true,
        'castDeviceName': 'Living Room',
      });
      expect(status.castConnected, isTrue);
      expect(status.castDeviceName, 'Living Room');
      expect(status.route, 'Phone speaker');
      expect(status.expectedRoute, 'Phone speaker');
    });

    test('keeps a connected USB DAC separate from the selected media route', () {
      final status = AudioOutputStatus.fromMap({
        'connected': true,
        'deviceName': 'Phone speaker',
        'route': 'Phone speaker',
        'isUsbDac': false,
        'usbDacAvailable': true,
        'usbDacCandidateName': 'External DAC',
        'usbDacCandidateId': 23,
        'expectedRoute': null,
        'expectedIsUsbDac': false,
        'androidApi': 32,
      });

      expect(status.usbDacAvailable, isTrue);
      expect(status.usbDacCandidateName, 'External DAC');
      expect(status.isUsbDac, isFalse);
      expect(status.expectedIsUsbDac, isFalse);
      expect(
        status.bitPerfectProfileLabel,
        'USB DAC detected; active media route is not confirmed',
      );
    });
  });
}
