import 'dart:async';

import 'package:flutter/services.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart' as mpv;

/// Snapshot of Android's connected audio-output capabilities.
///
/// These are device capabilities, not proof of the format currently emitted
/// by mpv_audio_kit or of a bit-perfect active playback route.
class AudioOutputStatus {
  const AudioOutputStatus({
    required this.connected,
    required this.deviceName,
    required this.route,
    required this.isUsbDac,
    required this.deviceId,
    required this.expectedDeviceName,
    required this.expectedDeviceId,
    required this.expectedRoute,
    required this.expectedIsUsbDac,
    required this.usbDacAvailable,
    required this.usbDacCandidateName,
    required this.usbDacCandidateId,
    this.usbManufacturer,
    this.usbVendorId,
    this.usbProductId,
    this.usbUacVersion,
    this.usbAudioInterfaceCount,
    this.usbStreamingInterfaceCount,
    this.usbStreamingEndpointCount,
    this.usbMaxPowerMa,
    required this.sampleRatesHz,
    required this.bitDepths,
    required this.encodings,
    required this.channelCounts,
    required this.bitPerfectProfiles,
    required this.preferredMixerProfile,
    required this.systemMixerRateHz,
    required this.androidApi,
    this.outputDevices = const <AudioOutputDevice>[],
    this.castConnected = false,
    this.castDeviceName,
  });

  static const MethodChannel _channel = MethodChannel('pocketlink/media');
  static final StreamController<AudioOutputStatus> _changes =
      StreamController<AudioOutputStatus>.broadcast();

  /// Native device callbacks publish hot-plug and route changes here.
  static Stream<AudioOutputStatus> get changes => _changes.stream;

  static void publishFromPlatform(Object? raw) {
    if (raw is Map) {
      _changes.add(AudioOutputStatus.fromMap(Map<String, dynamic>.from(raw)));
    }
  }

  final bool connected;
  final String? deviceName;
  final String? route;
  final bool isUsbDac;
  final int? deviceId;
  final String? expectedDeviceName;
  final int? expectedDeviceId;
  final String? expectedRoute;
  final bool expectedIsUsbDac;

  /// A physically enumerated USB audio sink; this does not mean media is routed to it.
  final bool usbDacAvailable;
  final String? usbDacCandidateName;
  final int? usbDacCandidateId;
  final String? usbManufacturer;
  final int? usbVendorId;
  final int? usbProductId;
  final String? usbUacVersion;
  final int? usbAudioInterfaceCount;
  final int? usbStreamingInterfaceCount;
  final int? usbStreamingEndpointCount;
  final int? usbMaxPowerMa;

  final List<int> sampleRatesHz;
  final List<int> bitDepths;
  final List<String> encodings;
  final List<int> channelCounts;

  /// Null means Android is too old to expose mixer profiles; an empty list
  /// means the API is available but reports no bit-perfect profile.
  final List<AudioOutputFormat>? bitPerfectProfiles;
  final AudioOutputFormat? preferredMixerProfile;
  final int? systemMixerRateHz;
  final int? androidApi;
  final List<AudioOutputDevice> outputDevices;
  final bool castConnected;
  final String? castDeviceName;

  static Future<bool> startCastDiscovery() async {
    try {
      return await _channel.invokeMethod<bool>('startCastDiscovery') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<List<CastOutputDevice>> readCastDevices() async {
    try {
      final raw = await _channel.invokeListMethod<Object?>('getCastDevices');
      return raw
              ?.whereType<Map>()
              .map((item) => CastOutputDevice.fromMap(
                    Map<String, dynamic>.from(item),
                  ))
              .toList(growable: false) ??
          const <CastOutputDevice>[];
    } on PlatformException {
      return const <CastOutputDevice>[];
    } on MissingPluginException {
      return const <CastOutputDevice>[];
    }
  }

  static Future<bool> selectCastDevice(String id) async {
    try {
      return await _channel.invokeMethod<bool>(
            'selectCastDevice',
            {'id': id},
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> stopCastDiscovery() async {
    try {
      await _channel.invokeMethod<bool>('stopCastDiscovery');
    } on PlatformException {
      // Discovery is optional; closing the picker must remain safe.
    } on MissingPluginException {
      // Cast support is Android-only.
    }
  }

  static Future<bool> openSystemMediaOutputPicker() async {
    try {
      return await _channel.invokeMethod<bool>('openSystemMediaOutputPicker') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<AudioOutputStatus?> refresh() async {
    final status = await read();
    if (status != null) _changes.add(status);
    return status;
  }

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
    AudioOutputFormat? parseProfile(Object? raw) {
      if (raw is! Map) return null;
      final rate = (raw['sampleRateHz'] as num?)?.toInt();
      final bits = (raw['bitDepth'] as num?)?.toInt();
      if (rate == null || bits == null || rate <= 0 || bits <= 0) return null;
      return AudioOutputFormat(
        sampleRateHz: rate,
        bitDepth: bits,
        encoding: raw['encoding'] is String ? raw['encoding'] as String : null,
        channelCount: (raw['channelCount'] as num?)?.toInt(),
        mixerBehavior: (raw['mixerBehavior'] as num?)?.toInt(),
      );
    }
    final profilesRaw = map['bitPerfectProfiles'];
    final usbDetails = _usbDetails(map);
    final profiles = profilesRaw is List
        ? profilesRaw.map(parseProfile).whereType<AudioOutputFormat>().toList()
        : null;
    return AudioOutputStatus(
      connected: map['connected'] == true,
      deviceName: (map['deviceName'] as String?)?.trim(),
      route: (map['route'] as String?)?.trim(),
      isUsbDac: map['isUsbDac'] == true,
      deviceId: (map['deviceId'] as num?)?.toInt(),
      expectedDeviceName: (map['expectedDeviceName'] as String?)?.trim(),
      expectedDeviceId: (map['expectedDeviceId'] as num?)?.toInt(),
      expectedRoute: (map['expectedRoute'] as String?)?.trim(),
      expectedIsUsbDac: map['expectedIsUsbDac'] == true,
      usbDacAvailable: map['usbDacAvailable'] == true,
      usbDacCandidateName: (map['usbDacCandidateName'] as String?)?.trim(),
      usbDacCandidateId: (map['usbDacCandidateId'] as num?)?.toInt(),
      usbManufacturer: usbDetails?['manufacturer'] as String?,
      usbVendorId: (usbDetails?['vendorId'] as num?)?.toInt(),
      usbProductId: (usbDetails?['productId'] as num?)?.toInt(),
      usbUacVersion: usbDetails?['uacVersion'] as String?,
      usbAudioInterfaceCount: (usbDetails?['audioInterfaceCount'] as num?)?.toInt(),
      usbStreamingInterfaceCount: (usbDetails?['streamingInterfaceCount'] as num?)?.toInt(),
      usbStreamingEndpointCount: (usbDetails?['streamingEndpointCount'] as num?)?.toInt(),
      usbMaxPowerMa: (usbDetails?['maxPowerMa'] as num?)?.toInt(),
      sampleRatesHz: ints(map['sampleRatesHz']),
      bitDepths: ints(map['bitDepths']),
      encodings: map['encodings'] is List
          ? (map['encodings'] as List).whereType<String>().toList()
          : const <String>[],
      channelCounts: ints(map['channelCounts']),
      bitPerfectProfiles: profiles,
      preferredMixerProfile: parseProfile(map['preferredMixerProfile']),
      systemMixerRateHz: (map['systemMixerRateHz'] as num?)?.toInt(),
      androidApi: (map['androidApi'] as num?)?.toInt(),
      castConnected: map['castConnected'] == true,
      castDeviceName: (map['castDeviceName'] as String?)?.trim(),
      outputDevices: map['outputDevices'] is List
          ? (map['outputDevices'] as List)
              .whereType<Map>()
              .map((item) => AudioOutputDevice.fromMap(Map<String, dynamic>.from(item)))
              .toList(growable: false)
          : const <AudioOutputDevice>[],
    );
  }

  static Map<String, dynamic>? _usbDetails(Map<String, dynamic> map) =>
      map['usbDescriptorDetails'] is Map
          ? Map<String, dynamic>.from(map['usbDescriptorDetails'] as Map)
          : null;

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

  bool get isBitPerfectPreferenceSet =>
      preferredMixerProfile?.mixerBehavior == 1;

  bool supportsBitPerfect({
    required int sampleRateHz,
    required String encoding,
    required int channelCount,
  }) =>
      bitPerfectProfiles?.any((profile) =>
          profile.sampleRateHz == sampleRateHz &&
          profile.encoding == encoding &&
          profile.channelCount == channelCount) == true;

  static Future<AudioOutputModeResult> setBitPerfectPreference({
    required int deviceId,
    required int sampleRateHz,
    required String encoding,
    required int channelCount,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'setAudioBitPerfectPreference',
        {
          'deviceId': deviceId,
          'sampleRateHz': sampleRateHz,
          'encoding': encoding,
          'channelCount': channelCount,
        },
      );
      return AudioOutputModeResult.fromMap(raw ?? const {});
    } on PlatformException catch (error) {
      return AudioOutputModeResult(
        success: false,
        reason: error.message ?? 'Android rejected the audio mode request.',
      );
    } on MissingPluginException {
      return const AudioOutputModeResult(
        success: false,
        reason: 'Native audio output control is unavailable.',
      );
    }
  }

  static Future<AudioOutputModeResult> clearBitPerfectPreference({
    required int deviceId,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'clearAudioBitPerfectPreference',
        {'deviceId': deviceId},
      );
      return AudioOutputModeResult.fromMap(raw ?? const {});
    } on PlatformException catch (error) {
      return AudioOutputModeResult(
        success: false,
        reason: error.message ?? 'Could not clear the audio mode.',
      );
    } on MissingPluginException {
      return const AudioOutputModeResult(
        success: false,
        reason: 'Native audio output control is unavailable.',
      );
    }
  }

  String get bitPerfectProfileLabel {
    final profiles = bitPerfectProfiles;
    if (usbDacAvailable && !isUsbDac) {
      return 'USB DAC detected; active media route is not confirmed';
    }
    if (profiles == null && androidApi != null && androidApi! < 34) {
      return 'Not exposed by this Android version';
    }
    if (!connected && profiles == null) {
      return 'Not exposed by this Android version';
    }
    if (!isUsbDac) return 'Connect a USB DAC to inspect mixer profiles';
    if (profiles == null) return 'Not exposed by this Android version';
    if (profiles.isEmpty) return 'No bit-perfect mixer profile reported';
    return profiles.map((format) {
      final encoding = format.encoding ?? '${format.bitDepth}-bit PCM';
      final channels = format.channelCount == null ? '' : ' / ${format.channelCount} ch';
      return '$encoding / ${_rateLabel(format.sampleRateHz)}$channels';
    }).join(', ');
  }

  static String _rateLabel(int hz) =>
      hz >= 1000 && hz % 1000 == 0
          ? '${hz ~/ 1000} kHz'
          : '${(hz / 1000).toStringAsFixed(1)} kHz';
}

/// Actual PCM parameters reported by mpv's audio output stage.
///
/// This is the format sent by the selected audio-output driver. It is not a
/// claim about the USB DAC's post-HAL negotiated hardware format.
class AudioEngineOutputStatus {
  const AudioEngineOutputStatus({
    this.driver,
    this.device,
    this.sampleFormat,
    this.sampleRateHz,
    this.channelCount,
  });

  final String? driver;
  final String? device;
  final String? sampleFormat;
  final int? sampleRateHz;
  final int? channelCount;

  String get formatLabel {
    if (sampleFormat == null && sampleRateHz == null && channelCount == null) {
      return 'Unavailable';
    }
    final parts = <String>[
      if (sampleFormat != null) sampleFormat!,
      if (sampleRateHz != null)
        sampleRateHz! >= 1000
            ? '${(sampleRateHz! / 1000).toStringAsFixed(sampleRateHz! % 1000 == 0 ? 0 : 1)} kHz'
            : '${sampleRateHz} Hz',
      if (channelCount != null) '${channelCount} ch',
    ];
    return parts.join(' / ');
  }

  static Future<AudioEngineOutputStatus> readFromMpvPlayer(
    mpv.PlayerApi player,
  ) async {
    final output = player.state.output;
    final params = output.audioOutParams;
    return AudioEngineOutputStatus(
      driver: output.currentAo.isEmpty ? null : output.currentAo,
      device: output.audioDevice.name.isEmpty
          ? null
          : output.audioDevice.name,
      sampleFormat: params.format?.mpvValue,
      sampleRateHz: params.sampleRate,
      channelCount: params.channelCount,
    );
  }
}

class AudioOutputFormat {
  const AudioOutputFormat({
    required this.sampleRateHz,
    required this.bitDepth,
    this.encoding,
    this.channelCount,
    this.mixerBehavior,
  });

  final int sampleRateHz;
  final int bitDepth;
  final String? encoding;
  final int? channelCount;
  final int? mixerBehavior;
}

class AudioOutputModeResult {
  const AudioOutputModeResult({
    required this.success,
    this.preferenceVerified = false,
    this.reason = '',
  });

  final bool success;
  final bool preferenceVerified;
  final String reason;

  factory AudioOutputModeResult.fromMap(Map<String, dynamic> map) =>
      AudioOutputModeResult(
        success: map['success'] == true,
        preferenceVerified: map['preferenceVerified'] == true,
        reason: map['reason'] is String
            ? map['reason'] as String
            : 'Audio output request completed.',
      );
}


/// A Google Cast route discovered by Android's Cast framework.
class CastOutputDevice {
  const CastOutputDevice({
    required this.id,
    required this.name,
    required this.description,
    required this.selected,
  });

  final String id;
  final String name;
  final String description;
  final bool selected;

  factory CastOutputDevice.fromMap(Map<String, dynamic> map) =>
      CastOutputDevice(
        id: map['id'] as String? ?? '',
        name: map['name'] as String? ?? 'Cast device',
        description: map['description'] as String? ?? '',
        selected: map['selected'] == true,
      );
}

/// An Android-reported audio sink. The active flag is based on Android's
/// media-route prediction and is not proof of the physical DAC signal path.
class AudioOutputDevice {
  const AudioOutputDevice({
    required this.id,
    required this.name,
    required this.route,
    required this.type,
    required this.isUsb,
    required this.active,
    required this.routeConfirmed,
  });

  final int id;
  final String name;
  final String route;
  final int type;
  final bool isUsb;
  final bool active;
  final bool routeConfirmed;

  factory AudioOutputDevice.fromMap(Map<String, dynamic> map) => AudioOutputDevice(
        id: (map['id'] as num?)?.toInt() ?? -1,
        name: (map['name'] as String?)?.trim().isNotEmpty == true
            ? (map['name'] as String).trim()
            : 'Audio output',
        route: map['route'] as String? ?? 'Other',
        type: (map['type'] as num?)?.toInt() ?? -1,
        isUsb: map['isUsb'] == true,
        active: map['active'] == true,
        routeConfirmed: map['routeConfirmed'] == true,
      );
}