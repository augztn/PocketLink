import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/audio_output_negotiation.dart';
import 'package:pocketlink_client/features/media/audio_output_status.dart';
import 'package:pocketlink_client/features/media/audio_playback_format.dart';

void main() {
  AudioPlaybackFormat source(int bits, int rate) => AudioPlaybackFormat.inspect(
        sourceCodec: 'FLAC',
        sourceBitDepth: bits,
        sourceSampleRateHz: rate,
        sourceChannels: 2,
      );

  AudioOutputStatus output({
    required List<int> bits,
    required List<int> rates,
    List<int> channels = const [2],
    List<String> encodings = const [],
    List<AudioOutputFormat>? profiles,
  }) =>
      AudioOutputStatus.fromMap({
        'connected': true,
        'bitDepths': bits,
        'sampleRatesHz': rates,
        'channelCounts': channels,
        'encodings': encodings,
        if (profiles != null)
          'bitPerfectProfiles': profiles
              .map((profile) => {
                    'bitDepth': profile.bitDepth,
                    'sampleRateHz': profile.sampleRateHz,
                    'channelCount': profile.channelCount,
                    'encoding': profile.encoding,
                  })
              .toList(),
      });

  group('AudioOutputNegotiation', () {
    test('preserves 16-bit 44.1 kHz source on a higher-capability DAC', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(16, 44100),
        output: output(bits: [16, 24, 32], rates: [44100, 96000, 192000]),
      );
      expect(result.formatLabel, '16-bit PCM / 44.1 kHz / 2 ch');
      expect(result.exactSourceMatch, isTrue);
    });

    test('preserves 24-bit 96 kHz rather than upconverting to DAC maximum', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(bits: [16, 24, 32], rates: [44100, 96000, 192000]),
      );
      expect(result.formatLabel, '24-bit packed PCM / 96 kHz / 2 ch');
      expect(result.exactSourceMatch, isTrue);
    });

    test('chooses a closer higher rate instead of needlessly downsampling', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 88200),
        output: output(bits: [24], rates: [48000, 96000]),
      );
      expect(result.sampleRateHz, 96000);
      expect(result.explanation, contains('sample rate changes from 88200 Hz to 96000 Hz'));
    });

    test('prefers the higher rate when supported rates are equally distant', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(bits: [24], rates: [48000, 144000]),
      );
      expect(result.sampleRateHz, 144000);
    });

    test('selects the highest available container that can retain source precision', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(bits: [16, 32], rates: [96000]),
      );
      expect(result.bitDepth, 32);
      expect(result.exactSourceMatch, isFalse);
      expect(result.explanation, contains('source precision remains 24-bit'));
    });

    test('uses 32-bit float when it can preserve 24-bit source better than 16-bit PCM', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(
          bits: [16],
          rates: [96000],
          encodings: ['16-bit PCM', '32-bit float PCM'],
        ),
      );
      expect(result.encoding, '32-bit float PCM');
      expect(result.formatLabel, '32-bit float PCM / 96 kHz / 2 ch');
    });

    test('does not claim integer bit-perfect support for float32 fallback', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(
          bits: [16],
          rates: [96000],
          encodings: ['16-bit PCM', '32-bit float PCM'],
          profiles: const [
            AudioOutputFormat(
              sampleRateHz: 96000,
              bitDepth: 24,
              channelCount: 2,
              encoding: '24-bit packed PCM',
            ),
          ],
        ),
      );
      expect(result.encoding, '32-bit float PCM');
      expect(result.exactSourceMatch, isFalse);
      expect(result.exactBitPerfectProfile, isFalse);
    });

    test('reports required reduction when DAC cannot match source', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(32, 192000),
        output: output(bits: [16, 24], rates: [44100, 96000]),
      );
      expect(result.bitDepth, 24);
      expect(result.sampleRateHz, 96000);
      expect(result.explanation, contains('precision is reduced'));
      expect(result.explanation, contains('sample rate changes'));
    });

    test('only marks exact bit-perfect support for an exact advertised profile', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(
          bits: [16, 24, 32],
          rates: [44100, 96000, 192000],
          profiles: const [
            AudioOutputFormat(
              sampleRateHz: 96000,
              bitDepth: 24,
              channelCount: 2,
              encoding: '24-bit packed PCM',
            ),
          ],
        ),
      );
      expect(result.exactBitPerfectProfile, isTrue);
    });

    test('does not claim bit-perfect when the advertised encoding differs', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 96000),
        output: output(
          bits: [24],
          rates: [96000],
          profiles: const [
            AudioOutputFormat(
              sampleRateHz: 96000,
              bitDepth: 24,
              channelCount: 2,
              encoding: '32-bit PCM',
            ),
          ],
        ),
      );
      expect(result.exactSourceMatch, isTrue);
      expect(result.exactBitPerfectProfile, isFalse);
    });

    test('does not claim bit-perfect when recommendation changes sample rate', () {
      final result = AudioOutputNegotiation.recommend(
        source: source(24, 88200),
        output: output(
          bits: [24],
          rates: [96000],
          profiles: const [
            AudioOutputFormat(
              sampleRateHz: 88200,
              bitDepth: 24,
              channelCount: 2,
              encoding: '24-bit packed PCM',
            ),
          ],
        ),
      );
      expect(result.sampleRateHz, 96000);
      expect(result.exactSourceMatch, isFalse);
      expect(result.exactBitPerfectProfile, isFalse);
    });

    test('does not invent a recommendation when source format is unknown', () {
      final result = AudioOutputNegotiation.recommend(
        source: AudioPlaybackFormat.inspect(sourceCodec: 'FLAC'),
        output: output(bits: [16, 24], rates: [44100, 96000]),
      );
      expect(result.available, isFalse);
      expect(result.explanation, contains('unknown'));
    });
  });
}
