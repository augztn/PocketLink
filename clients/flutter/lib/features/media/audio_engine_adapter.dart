import 'package:flutter/foundation.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart' as mpv;

import 'audio_output_status.dart';

/// Narrow lifecycle/output contract between PocketLink's queue manager and
/// the native playback engine. The UI consumes PlayerApi; backend-specific
/// driver negotiation stays behind this adapter.
abstract interface class AudioEngineAdapter {
  mpv.PlayerApi get player;

  Future<void> configureOutputDriver(String mode);

  Future<String> waitForOutputDriver({
    required String expected,
    String? previousDriver,
  });

  Future<void> dispose();
}

/// Android AAudio/AudioTrack and Linux automatic-output implementation.
final class MpvAudioEngineAdapter implements AudioEngineAdapter {
  MpvAudioEngineAdapter() {
    mpv.MpvAudioKit.ensureInitialized();
    _player = mpv.Player();
  }

  late final mpv.PlayerApi _player;

  @override
  mpv.PlayerApi get player => _player;

  @override
  Future<void> configureOutputDriver(String mode) async {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (mode == 'aaudio' && isAndroid) {
      await _player.setAudioDriver('aaudio');
      await _player.setRawProperty(
        'aaudio-performance-mode',
        'low-latency',
      );
      final output = await AudioOutputStatus.read();
      await _player.setAudioExclusive((output?.androidApi ?? 0) >= 27);
    } else {
      await _player.setAudioExclusive(false);
      await _player.setAudioDriver(isAndroid ? 'audiotrack' : 'auto');
    }
    await _player.setAudioMediaRole(true);
  }

  @override
  Future<String> waitForOutputDriver({
    required String expected,
    String? previousDriver,
  }) async {
    final current = _player.state.output.currentAo;
    if (current == expected) return current;
    try {
      return await _player.stream.currentAo
          .firstWhere(
            (driver) =>
                driver.isNotEmpty &&
                (driver == expected || driver != previousDriver),
          )
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      return _player.state.output.currentAo;
    }
  }

  @override
  Future<void> dispose() => _player.dispose();
}
