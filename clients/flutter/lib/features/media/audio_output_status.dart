import 'package:flutter/services.dart';

/// Snapshot of Android's connected audio-output capabilities.
///
/// These are device capabilities, not proof of the format currently emitted
/// by media_kit or of a bit-perfect active playback route.
class AudioOutputStatus {
  const AudioOutputStatus({
    required this.connected,
    required this.deviceName,
    required this.route,
    required this.isUsbDac,
    required this.sampleRatesHz,
    required this.bitDepths,
    required this.encodings,
    required this.channelCounts,
    required this.bitPerfectProfiles,
    required this.systemMixerRateHz,
    required this.androidApi,
  });

  static const MethodChannel _channel = MethodChannel('pocketlink/media');

  final bool connected;
  final String? deviceName;
  final String? route;
  final bool isUsbDac;
  final List<int> sampleRatesHz;
  final List<int> bitDepths;
  final List<String> encodings;
  final List<int> channelCounts;

  /// Null means Android is too old to expose mixer profiles; an empty list
  /// means the API is available but reports no bit-perfect profile.
  final List<AudioOutputFormat>? bitPerfectProfiles;
  final int? systemMixerRateHz;
  final int? androidApi;

  static Future<AudioOutputStatus?> read() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getAudioOutputStatus',
      );
      if (raw == null) return null;
      return AudioOutputStatus.fromMap(raw);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  factory AudioOutputStatus.fromMap(Map<String, dynamic> map) {
    List<int> ints(Object? value) => value is List
        ? value.whereType<num>().map((item) => item.toInt()).where((item) => item > 0).toList()
        : const <int>[];
    final profilesRaw = map['bitPerfectProfiles'];
    final profiles = profilesRaw is List
        ? profilesRaw.whereType<Map>().map((item) {
            final rate = (item['sampleRateHz'] as num?)?.toInt();
            final bits = (item['bitDepth'] as num?)?.toInt();
            if (rate == null || bits == null || rate <= 0 || bits <= 0) {
              return null;
            }
            return AudioOutputFormat(sampleRateHz: rate, bitDepth: bits);
          }).whereType<AudioOutputFormat>().toList()
        : null;
    return AudioOutputStatus(
      connected: map['connected'] == true,
      deviceName: (map['deviceName'] as String?)?.trim(),
      route: (map['route'] as String?)?.trim(),
      isUsbDac: map['isUsbDac'] == true,
      sampleRatesHz: ints(map['sampleRatesHz']),
      bitDepths: ints(map['bitDepths']),
      encodings: map['encodings'] is List
          ? (map['encodings'] as List).whereType<String>().toList()
          : const <String>[],
      channelCounts: ints(map['channelCounts']),
      bitPerfectProfiles: profiles,
      systemMixerRateHz: (map['systemMixerRateHz'] as num?)?.toInt(),
      androidApi: (map['androidApi'] as num?)?.toInt(),
    );
  }

  String get sampleRateLabel => sampleRatesHz.isEmpty
      ? 'Not reported by Android'
      : sampleRatesHz.map(_rateLabel).join(', ');

  String get bitDepthLabel => bitDepths.isEmpty
      ? 'Not reported by Android'
      : bitDepths.map((bits) => '$bits-bit').join(', ');

  String get encodingLabel => encodings.isEmpty
      ? 'Not reported by Android'
      : encodings.join(', ');

  String get channelCountLabel => channelCounts.isEmpty
      ? 'Not reported by Android'
      : channelCounts.map((channels) => '$channels ch').join(', ');

  String get bitPerfectProfileLabel {
    final profiles = bitPerfectProfiles;
    if (profiles == null) return 'Not exposed by this Android version';
    if (profiles.isEmpty) return 'No bit-perfect mixer profile reported';
    return profiles
        .map((format) => '${format.bitDepth}-bit / ${_rateLabel(format.sampleRateHz)}')
        .join(', ');
  }

  static String _rateLabel(int hz) =>
      hz >= 1000 && hz % 1000 == 0
          ? '${hz ~/ 1000} kHz'
          : '${(hz / 1000).toStringAsFixed(1)} kHz';
}

class AudioOutputFormat {
  const AudioOutputFormat({required this.sampleRateHz, required this.bitDepth});

  final int sampleRateHz;
  final int bitDepth;
}
