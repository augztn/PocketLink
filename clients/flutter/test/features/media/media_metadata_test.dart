import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/media_metadata.dart';
import 'package:pocketlink_client/core/network/server_api_models.dart';

void main() {
  test('mini-player artist removes YouTube view-count suffixes', () {
    expect(cleanMediaArtist('Maher Zain • 5.2M views'), 'Maher Zain');
    expect(cleanMediaArtist('Hamada Helal • 3.1M views'), 'Hamada Helal');
  });

  test('Discover artist keeps view count outside RTL isolate', () {
    expect(
      formatDiscoverArtist('سعد لمجرد • 18M views'),
      '\u2068سعد لمجرد\u2069 • 18M views',
    );
  });

  test('Discover artist keeps ordinary LTR metadata unchanged', () {
    expect(formatDiscoverArtist('Maher Zain • 11M views'), 'Maher Zain • 11M views');
  });

  test('artist falls back to the artist suffix in a track title', () {
    expect(
      resolveMediaArtist(
        artist: null,
        title: 'Indrajaalam - Vishnu Vijay',
        path: '/Music/Indrajaalam.flac',
        fallback: 'PocketLink',
      ),
      'Vishnu Vijay',
    );
  });

  test('artist falls back to a meaningful album folder', () {
    expect(
      resolveMediaArtist(
        artist: null,
        title: 'Indrajaalam',
        path: '/Music/Vishnu Vijay/Indrajaalam.flac',
        fallback: 'PocketLink',
      ),
      'Vishnu Vijay',
    );
  });

  test('generic artist tags and source labels are never presented as artist metadata', () {
    expect(
      resolveMediaArtist(
        artist: 'PocketLink',
        title: 'Indrajaalam',
        path: '/Music/Indrajaalam.flac',
        fallback: 'PocketLink',
      ),
      'Unknown artist',
    );
  });
  test('audio track metadata parses source technical properties', () {
    final metadata = AudioTrackMetadata.fromJson({
      'file_extension': 'flac',
      'codec': 'FLAC',
      'codec_mime': 'audio/flac',
      'source_mime': 'audio/flac',
      'bit_depth': 24,
      'sample_rate_hz': 96000,
      'channels': 2,
      'bitrate_bps': 2304000,
      'duration_ms': 214000,
      'file_size_bytes': 61800000,
      'title': 'Test track',
      'artist': 'Test artist',
      'album': 'Test album',
    });

    expect(metadata.fileExtension, 'flac');
    expect(metadata.codec, 'FLAC');
    expect(metadata.bitDepth, 24);
    expect(metadata.sampleRateHz, 96000);
    expect(metadata.channels, 2);
    expect(metadata.bitrateBps, 2304000);
    expect(metadata.durationMs, 214000);
    expect(metadata.fileSizeBytes, 61800000);
    expect(metadata.sampleRateLabel, '96 kHz');
    expect(metadata.bitDepthLabel, '24-bit');
    expect(metadata.bitrateLabel, '2304 kbps');
  });

  test('missing audio properties remain unavailable instead of being inferred', () {
    final metadata = AudioTrackMetadata.fromJson({
      'file_extension': 'mp3',
      'title': 'A track',
    });

    expect(metadata.codec, isNull);
    expect(metadata.bitDepth, isNull);
    expect(metadata.sampleRateHz, isNull);
    expect(metadata.channels, isNull);
    expect(metadata.bitrateBps, isNull);
    expect(metadata.durationMs, isNull);
    expect(metadata.sampleRateLabel, 'Unavailable');
    expect(metadata.bitDepthLabel, 'Unavailable');
    expect(metadata.bitrateLabel, 'Unavailable');
  });

}
