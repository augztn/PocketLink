/// Source, decoder and output-format diagnostics for the active audio track.
///
/// Decoder output is reported by media_kit's AudioParams. It is not the
/// negotiated Android AudioTrack/DAC format; that requires backend support.
class AudioPlaybackFormat {
  const AudioPlaybackFormat._({
    required this.sourceCodec,
    required this.sourceExtension,
    required this.sourceBitDepth,
    required this.sourceSampleRateHz,
    required this.sourceChannels,
    required this.lossless,
    required this.decoderSampleFormat,
    required this.decoderPrecisionBits,
    required this.decoderSampleRateHz,
    required this.decoderChannels,
  });

  final String? sourceCodec;
  final String? sourceExtension;
  final int? sourceBitDepth;
  final int? sourceSampleRateHz;
  final int? sourceChannels;
  final bool? lossless;
  final String? decoderSampleFormat;
  final int? decoderPrecisionBits;
  final int? decoderSampleRateHz;
  final int? decoderChannels;

  factory AudioPlaybackFormat.inspect({
    String? sourceCodec,
    String? sourceExtension,
    int? sourceBitDepth,
    int? sourceSampleRateHz,
    int? sourceChannels,
    String? decoderSampleFormat,
    int? decoderSampleRateHz,
    int? decoderChannels,
  }) {
    final codec = _normalize(sourceCodec);
    final extension = _normalize(sourceExtension).replaceFirst(RegExp(r'^\.'), '');
    return AudioPlaybackFormat._(
      sourceCodec: _clean(sourceCodec),
      sourceExtension: _clean(sourceExtension),
      sourceBitDepth: _positive(sourceBitDepth),
      sourceSampleRateHz: _positive(sourceSampleRateHz),
      sourceChannels: _positive(sourceChannels),
      lossless: _losslessStatus(codec, extension),
      decoderSampleFormat: _clean(decoderSampleFormat),
      decoderPrecisionBits: _decoderPrecision(decoderSampleFormat),
      decoderSampleRateHz: _positive(decoderSampleRateHz),
      decoderChannels: _positive(decoderChannels),
    );
  }

  bool? get isHiResSource {
    if (sourceBitDepth == null && sourceSampleRateHz == null) return null;
    return (sourceBitDepth ?? 0) > 16 || (sourceSampleRateHz ?? 0) > 48000;
  }

  String get losslessLabel => lossless == null
      ? 'Unknown — source codec not identified'
      : lossless!
          ? 'Lossless source'
          : 'Lossy source';

  String get decoderOutputLabel {
    final format = decoderSampleFormat;
    final rate = decoderSampleRateHz;
    final channels = decoderChannels;
    if (format == null && rate == null && channels == null) return 'Unavailable';
    final parts = <String>[
      if (format != null) format,
      if (rate != null) rate >= 1000
          ? '${(rate / 1000).toStringAsFixed(rate % 1000 == 0 ? 0 : 1)} kHz'
          : '$rate Hz',
      if (channels != null) '$channels ch',
    ];
    return parts.join(' · ');
  }

  String get decoderPrecisionLabel {
    final sourceBits = sourceBitDepth;
    final decoderBits = decoderPrecisionBits;
    if (sourceBits == null || decoderBits == null) {
      return 'Unverified — source or decoder precision unavailable';
    }
    if (decoderBits < sourceBits) {
      return 'Reduced — decoder precision is lower than the source';
    }
    if (sourceSampleRateHz == null || decoderSampleRateHz == null) {
      return 'Unverified — sample-rate data unavailable';
    }
    if (sourceSampleRateHz != decoderSampleRateHz) {
      return 'Resampled — decoder rate differs from the source';
    }
    if (sourceChannels != null &&
        decoderChannels != null &&
        sourceChannels != decoderChannels) {
      return 'Channel layout changed by the decoder';
    }
    return 'Source precision retained by the decoder';
  }

  static int? _decoderPrecision(String? format) {
    final normalized = _normalize(format);
    if (normalized.isEmpty) return null;
    final pcm = RegExp(r'^[su](8|16|24|32|64)(?:p|le|be)?$').firstMatch(normalized);
    if (pcm != null) return int.tryParse(pcm.group(1)!);
    // IEEE float mantissas carry 24 / 53 bits of significand precision.
    if (normalized == 'flt' || normalized == 'float' || normalized == 'float32') return 24;
    if (normalized == 'dbl' || normalized == 'double' || normalized == 'float64') return 53;
    return null;
  }

  static bool? _losslessStatus(String codec, String extension) {
    const losslessTokens = {
      'flac', 'alac', 'ape', 'wavpack', 'wv', 'tta', 'tak', 'shorten',
      'shn', 'trueaudio', 'pcm', 'dsd', 'dsf', 'dff',
    };
    const losslessExtensions = {
      'flac', 'ape', 'wv', 'tta', 'tak', 'shn', 'dsf', 'dff', 'aiff', 'aif',
    };
    const lossyTokens = {
      'mp3', 'mpeg audio layer 3', 'aac', 'he-aac', 'opus', 'vorbis',
      'wma', 'ac3', 'eac3', 'mp2', 'amr', 'speex', 'sbc', 'aptx',
    };
    if (losslessTokens.any(codec.contains)) return true;
    if (lossyTokens.any(codec.contains)) return false;
    if (losslessExtensions.contains(extension)) return true;
    if (extension == 'mp3' || extension == 'aac' || extension == 'ogg' ||
        extension == 'opus' || extension == 'wma' || extension == 'm4a') {
      return false;
    }
    // WAV and M4A are containers and can hold either lossless or lossy audio.
    return null;
  }

  static int? _positive(int? value) => value != null && value > 0 ? value : null;
  static String _normalize(String? value) => (value ?? '').trim().toLowerCase();
  static String? _clean(String? value) {
    final cleaned = value?.trim();
    return cleaned == null || cleaned.isEmpty ? null : cleaned;
  }
}
