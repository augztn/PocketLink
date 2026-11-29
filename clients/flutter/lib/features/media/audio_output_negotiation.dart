import 'audio_output_status.dart';
import 'audio_playback_format.dart';

/// A conservative recommendation derived from Android's advertised output
/// capabilities. It is not proof that Android selected or delivered this format.
class AudioOutputNegotiation {
  const AudioOutputNegotiation({
    required this.available,
    required this.sampleRateHz,
    required this.bitDepth,
    required this.encoding,
    required this.channelCount,
    required this.exactSourceMatch,
    required this.exactBitPerfectProfile,
    required this.explanation,
  });

  final bool available;
  final int? sampleRateHz;
  final int? bitDepth;
  final String? encoding;
  final int? channelCount;
  final bool exactSourceMatch;
  final bool exactBitPerfectProfile;
  final String explanation;

  String get formatLabel {
    if (!available) return explanation;
    final bits = encoding ?? (bitDepth == null ? 'precision unknown' : '$bitDepth-bit PCM');
    final rate = sampleRateHz == null
        ? 'sample rate unknown'
        : sampleRateHz! >= 1000
            ? '${(sampleRateHz! / 1000).toStringAsFixed(sampleRateHz! % 1000 == 0 ? 0 : 1)} kHz'
            : '${sampleRateHz} Hz';
    final channels = channelCount == null ? '' : ' / $channelCount ch';
    return '$bits / $rate$channels';
  }

  static AudioOutputNegotiation recommend({
    required AudioPlaybackFormat source,
    required AudioOutputStatus output,
  }) {
    if (!output.connected) {
      return const AudioOutputNegotiation(
        available: false,
        sampleRateHz: null,
        bitDepth: null,
        encoding: null,
        channelCount: null,
        exactSourceMatch: false,
        exactBitPerfectProfile: false,
        explanation: 'No output device capability data is available.',
      );
    }

    final sourceBits = source.sourceBitDepth;
    final sourceRate = source.sourceSampleRateHz;
    final sourceChannels = source.sourceChannels;
    if (sourceBits == null || sourceRate == null || sourceChannels == null) {
      return const AudioOutputNegotiation(
        available: false,
        sampleRateHz: null,
        bitDepth: null,
        encoding: null,
        channelCount: null,
        exactSourceMatch: false,
        exactBitPerfectProfile: false,
        explanation: 'Source precision, sample rate or channel count is unknown.',
      );
    }

    final rates = output.sampleRatesHz.toSet().toList()..sort();
    final depths = output.bitDepths.toSet().toList()..sort();
    final channels = output.channelCounts.toSet().toList()..sort();

    final selectedRate = _nearestSupportedSampleRate(sourceRate, rates);
    var selectedBits = _nearestWithoutUnnecessaryExpansion(sourceBits, depths);
    var selectedEncoding = _integerPcmEncoding(selectedBits);
    final hasFloat32 = output.encodings.contains('32-bit float PCM');
    if (hasFloat32 && sourceBits <= 24 &&
        (selectedBits == null || selectedBits < sourceBits)) {
      selectedBits = 32;
      selectedEncoding = '32-bit float PCM';
    }
    final selectedChannels = channels.contains(sourceChannels)
        ? sourceChannels
        : channels.contains(2)
            ? 2
            : channels.isEmpty
                ? null
                : channels.first;

    final exact = selectedRate == sourceRate &&
        selectedBits == sourceBits &&
        selectedChannels == sourceChannels;
    // A float32 output is not an exact integer-PCM match, even when its
    // wider container can represent the source values. Do not combine that
    // recommendation with an advertised integer bit-perfect mixer profile.
    // A matching advertised mixer profile is not enough: this
    // recommendation must itself preserve the source format exactly.
    final bitPerfect = exact &&
        selectedEncoding != '32-bit float PCM' &&
        output.bitPerfectProfiles?.any((profile) =>
                profile.sampleRateHz == selectedRate &&
                profile.bitDepth == selectedBits &&
                profile.encoding == selectedEncoding &&
                profile.channelCount == selectedChannels) ==
            true;

    final details = <String>[];
    if (selectedRate == null) {
      details.add('sample-rate support was not reported');
    } else if (selectedRate != sourceRate) {
      details.add('sample rate changes from $sourceRate Hz to $selectedRate Hz');
    }
    if (selectedBits == null) {
      details.add('PCM precision support was not reported');
    } else if (selectedBits < sourceBits) {
      details.add('precision is reduced from $sourceBits-bit to $selectedBits-bit');
    } else if (selectedBits > sourceBits) {
      details.add('output container is $selectedBits-bit; source precision remains $sourceBits-bit');
    }
    if (selectedChannels != sourceChannels) {
      details.add('channel layout changes from $sourceChannels to ${selectedChannels ?? 'unknown'}');
    }
    if (details.isEmpty) {
      details.add('source format matches the advertised capability lists');
    }

    return AudioOutputNegotiation(
      available: selectedRate != null || selectedBits != null || selectedChannels != null,
      sampleRateHz: selectedRate,
      bitDepth: selectedBits,
      encoding: selectedEncoding,
      channelCount: selectedChannels,
      exactSourceMatch: exact,
      exactBitPerfectProfile: bitPerfect,
      explanation: 'Capability estimate only: ${details.join('; ')}. Android may still resample or convert the stream.',
    );
  }

  static String? _integerPcmEncoding(int? bits) => switch (bits) {
        8 => '8-bit PCM',
        16 => '16-bit PCM',
        24 => '24-bit packed PCM',
        32 => '32-bit PCM',
        _ => null,
      };

  static int? _nearestSupportedSampleRate(int source, List<int> supported) {
    if (supported.isEmpty) return null;
    if (supported.contains(source)) return source;
    return supported.reduce((best, candidate) {
      final bestDistance = (best - source).abs();
      final candidateDistance = (candidate - source).abs();
      if (candidateDistance < bestDistance) return candidate;
      // On an equal-distance tie, prefer the higher rate to avoid discarding
      // source bandwidth when both conversions are equally distant.
      if (candidateDistance == bestDistance && candidate > best) return candidate;
      return best;
    });
  }

  static int? _nearestWithoutUnnecessaryExpansion(int source, List<int> supported) {
    if (supported.isEmpty) return null;
    if (supported.contains(source)) return source;
    final higher = supported.where((bits) => bits > source).toList();
    if (higher.isNotEmpty) return higher.first;
    return supported.last;
  }
}
