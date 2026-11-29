/// Source, decoder and output-format diagnostics for the active audio track.
///
/// Decoder output is reported by the active mpv audio engine's AudioParams. It is not the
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
    if (lossless == false) return false;
    if (lossless != true ||
        (sourceBitDepth == null && sourceSampleRateHz == null)) {
      return null;
    }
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

  String? get androidPcmEncoding =>
      androidPcmEncodingFor(decoderSampleFormat);

  static String? androidPcmEncodingFor(String? sampleFormat) {
    final normalized = _normalize(sampleFormat);
    final pcm = RegExp(r'^[su](8|16|24|32)(?:p|le|be)?$').firstMatch(normalized);
    if (pcm == null) return null;
    return switch (pcm.group(1)) {
      '8' => '8-bit PCM',
      '16' => '16-bit PCM',
      '24' => '24-bit packed PCM',
      '32' => '32-bit PCM',
      _ => null,
    };
  }

  String outputStageLabel({
    required String? outputSampleFormat,
    required int? outputSampleRateHz,
    required int? outputChannels,
    double playbackRate = 1.0,
    double playbackPitch = 1.0,
    double playerVolume = 100.0,
  }) {
    if ((playbackRate - 1.0).abs() > 0.0001 ||
        (playbackPitch - 1.0).abs() > 0.0001) {
      return 'Playback rate or pitch processing is active';
    }
    if (playerVolume < 99.999) {
      return 'Software volume scaling is active';
    }
    if (lossless != true) {
      return lossless == false
          ? 'Lossy source — original information is already discarded'
          : 'Unverified — source lossless status is unknown';
    }
    final outputBits = _decoderPrecision(outputSampleFormat);
    if (sourceBitDepth == null || outputBits == null) {
      return 'Unverified — source or output precision unavailable';
    }
    if (outputBits < sourceBitDepth!) {
      return 'Reduced precision before Android audio HAL';
    }
    if (sourceSampleRateHz == null || outputSampleRateHz == null) {
      return 'Unverified — source or output sample rate unavailable';
    }
    if (sourceSampleRateHz != outputSampleRateHz) {
      return 'Resampled before Android audio HAL';
    }
    if (sourceChannels == null || outputChannels == null) {
      return 'Unverified — source or output channel layout unavailable';
    }
    if (sourceChannels != outputChannels) {
      return 'Channel layout changed before Android audio HAL';
    }
    return 'Source precision and sample rate preserved to Android audio HAL';
  }

  bool canRequestBitPerfectWith({
    required String? outputSampleFormat,
    required int? outputSampleRateHz,
    required int? outputChannels,
    double playbackRate = 1.0,
    double playbackPitch = 1.0,
    double playerVolume = 100.0,
  }) {
    if ((playbackRate - 1.0).abs() > 0.0001 ||
        (playbackPitch - 1.0).abs() > 0.0001 ||
        playerVolume < 99.999) {
      return false;
    }
    if (lossless != true ||
        sourceBitDepth == null ||
        sourceSampleRateHz == null ||
        sourceChannels == null) {
      return false;
    }
    if (decoderPrecisionBits != sourceBitDepth ||
        decoderSampleRateHz != sourceSampleRateHz ||
        decoderChannels != sourceChannels) {
      return false;
    }
    if (_decoderPrecision(outputSampleFormat) != sourceBitDepth ||
        outputSampleRateHz != sourceSampleRateHz ||
        outputChannels != sourceChannels) {
      return false;
    }
    return androidPcmEncodingFor(outputSampleFormat) != null;
  }

  String get decoderPrecisionLabel {
    if (lossless == false) {
      return 'Lossy source — decoding cannot restore discarded information';
    }
    if (lossless == null) {
      return 'Unverified — source lossless status is unknown';
    }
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
    if (sourceChannels != null && decoderChannels == null) {
      return 'Unverified — decoder channel layout unavailable';
    }
    if (sourceChannels == null && decoderChannels != null) {
      return 'Unverified — source channel layout unavailable';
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
    if (normalized == 'flt' || normalized == 'fltp' || normalized == 'float' || normalized == 'float32') return 24;
    if (normalized == 'dbl' || normalized == 'dblp' || normalized == 'double' || normalized == 'float64') return 53;
    return null;
  }

  static bool? _losslessStatus(String codec, String extension) {
    const losslessTokens = {
      'flac', 'alac', 'ape', 'wavpack', 'wv', 'tta', 'tak', 'shorten',
      'shn', 'trueaudio', 'pcm', 'audio/raw', 'dsd', 'dsf', 'dff', 'truehd', 'mlp', 'wma lossless', 'dts-hd ma', 'dts hd master audio',
    };
    const losslessExtensions = {
      'flac', 'ape', 'wv', 'tta', 'tak', 'shn', 'dsf', 'dff', 'aiff', 'aif',
    };
    const lossyTokens = {
      'mp3', 'mpeg audio layer 3', 'aac', 'he-aac', 'opus', 'vorbis',
      'ac3', 'eac3', 'mp2', 'amr', 'speex', 'sbc',
    };
    if (losslessTokens.any(codec.contains)) return true;
    if (lossyTokens.any(codec.contains)) return false;
    if (losslessExtensions.contains(extension)) return true;
    if (extension == 'mp3' || extension == 'aac' || extension == 'opus') {
      return false;
    }
    // WAV, OGG, WMA and M4A are containers and may hold either type.
    return null;
  }

  static int? _positive(int? value) => value != null && value > 0 ? value : null;
  static String _normalize(String? value) => (value ?? '').trim().toLowerCase();
  static String? _clean(String? value) {
    final cleaned = value?.trim();
    return cleaned == null || cleaned.isEmpty ? null : cleaned;
  }
}
