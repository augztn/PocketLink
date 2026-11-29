import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/audio_playback_format.dart';

void main() {
  group('AudioPlaybackFormat', () {
    test('recognizes lossless hi-res source and retained 24-bit float decode', () {
      final format = AudioPlaybackFormat.inspect(
        sourceCodec: 'FLAC',
        sourceExtension: 'flac',
        sourceBitDepth: 24,
        sourceSampleRateHz: 96000,
        sourceChannels: 2,
        decoderSampleFormat: 'flt',
        decoderSampleRateHz: 96000,
        decoderChannels: 2,
      );

      expect(format.lossless, isTrue);
      expect(format.isHiResSource, isTrue);
      expect(format.decoderPrecisionBits, 24);
      expect(format.losslessLabel, 'Lossless source');
      expect(format.decoderPrecisionLabel, 'Source precision retained by the decoder');
      expect(
        format.outputStageLabel(
          outputSampleFormat: 'flt',
          outputSampleRateHz: 48000,
          outputChannels: 2,
        ),
        'Resampled before Android audio HAL',
      );
      expect(
        format.outputStageLabel(
          outputSampleFormat: 'flt',
          outputSampleRateHz: 96000,
          outputChannels: 2,
        ),
        'Source precision and sample rate preserved to Android audio HAL',
      );
    });

    test('reports precision reduction and resampling instead of bit-perfect claims', () {
      final format = AudioPlaybackFormat.inspect(
        sourceCodec: 'FLAC',
        sourceBitDepth: 24,
        sourceSampleRateHz: 96000,
        sourceChannels: 2,
        decoderSampleFormat: 's16',
        decoderSampleRateHz: 48000,
        decoderChannels: 2,
      );

      expect(format.decoderPrecisionLabel, contains('Reduced'));
    });

    test('recognizes lossy codecs and leaves ambiguous containers unknown', () {
      final mp3 = AudioPlaybackFormat.inspect(
        sourceCodec: 'MP3',
        sourceBitDepth: 24,
        sourceSampleRateHz: 96000,
        decoderSampleFormat: 'flt',
        decoderSampleRateHz: 96000,
      );
      expect(mp3.lossless, isFalse);
      expect(mp3.isHiResSource, isFalse);
      expect(mp3.decoderPrecisionLabel, contains('Lossy source'));
      final unknownWave = AudioPlaybackFormat.inspect(
        sourceExtension: 'wav',
        sourceBitDepth: 24,
        sourceSampleRateHz: 96000,
      );
      expect(unknownWave.lossless, isNull);
      expect(unknownWave.isHiResSource, isNull);
      expect(
        AudioPlaybackFormat.inspect(sourceExtension: 'm4a').lossless,
        isNull,
      );
      expect(
        AudioPlaybackFormat.inspect(sourceExtension: 'ogg').lossless,
        isNull,
      );
      expect(
        AudioPlaybackFormat.inspect(sourceExtension: 'wma').lossless,
        isNull,
      );
      expect(AudioPlaybackFormat.inspect(sourceCodec: 'WMA').lossless, isNull);
      expect(AudioPlaybackFormat.inspect(sourceCodec: 'audio/raw').lossless, isTrue);
      expect(
        AudioPlaybackFormat.inspect(sourceCodec: 'ALAC').lossless,
        isTrue,
      );
    });

    test('allows Android bit-perfect request only for matching lossless integer PCM', () {
      final format = AudioPlaybackFormat.inspect(
        sourceCodec: 'FLAC',
        sourceBitDepth: 24,
        sourceSampleRateHz: 96000,
        sourceChannels: 2,
        decoderSampleFormat: 's24',
        decoderSampleRateHz: 96000,
        decoderChannels: 2,
      );
      expect(format.androidPcmEncoding, '24-bit packed PCM');
      expect(
        format.canRequestBitPerfectWith(
          outputSampleFormat: 's24',
          outputSampleRateHz: 96000,
          outputChannels: 2,
        ),
        isTrue,
      );
      final resampled = AudioPlaybackFormat.inspect(
        sourceCodec: 'FLAC',
        sourceBitDepth: 24,
        sourceSampleRateHz: 96000,
        sourceChannels: 2,
        decoderSampleFormat: 's24',
        decoderSampleRateHz: 48000,
        decoderChannels: 2,
      );
      expect(
        resampled.canRequestBitPerfectWith(
          outputSampleFormat: 's24',
          outputSampleRateHz: 48000,
          outputChannels: 2,
        ),
        isFalse,
      );
      expect(
        format.canRequestBitPerfectWith(
          outputSampleFormat: 'flt',
          outputSampleRateHz: 96000,
          outputChannels: 2,
        ),
        isFalse,
      );
      expect(
        format.canRequestBitPerfectWith(
          outputSampleFormat: 's24',
          outputSampleRateHz: 96000,
          outputChannels: 2,
          playbackRate: 1.25,
        ),
        isFalse,
      );
      expect(
        format.canRequestBitPerfectWith(
          outputSampleFormat: 's24',
          outputSampleRateHz: 96000,
          outputChannels: 2,
          playerVolume: 80,
        ),
        isFalse,
      );
      final unknownChannels = AudioPlaybackFormat.inspect(
        sourceCodec: 'FLAC', sourceBitDepth: 24, sourceSampleRateHz: 96000,
        sourceChannels: 2, decoderSampleFormat: 's24', decoderSampleRateHz: 96000,
      );
      expect(unknownChannels.decoderPrecisionLabel, contains('channel layout unavailable'));
    });

    test('does not infer unknown source or decoder properties', () {
      final format = AudioPlaybackFormat.inspect(
        sourceExtension: 'unknown',
        decoderSampleFormat: 'unknown',
      );

      expect(format.lossless, isNull);
      expect(format.isHiResSource, isNull);
      expect(format.decoderPrecisionBits, isNull);
      expect(format.decoderPrecisionLabel, contains('Unverified'));
    });
  });
}
