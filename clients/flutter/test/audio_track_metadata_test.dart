import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/server_api_models.dart';

void main() {
  group('AudioTrackMetadata', () {
    test('parses technical properties and embedded tags', () {
      final metadata = AudioTrackMetadata.fromJson({
        'file_name': 'Reference.flac',
        'file_extension': 'FLAC',
        'codec': 'FLAC',
        'codec_mime': 'audio/flac',
        'source_mime': 'audio/flac',
        'bit_depth': 24,
        'sample_rate_hz': 96000,
        'channels': 2,
        'bitrate_bps': 2304000,
        'duration_ms': 187000,
        'title': 'Reference',
        'artist': 'Artist',
        'album': 'Album',
        'album_artist': 'Album Artist',
        'genre': 'Electronic',
        'year': '2025',
        'track_number': '3',
        'disc_number': '1',
        'file_size_bytes': 42000000,
        'modified_at_ms': 1750000000000,
      });

      expect(metadata.codec, 'FLAC');
      expect(metadata.fileExtension, 'FLAC');
      expect(metadata.sourceMime, 'audio/flac');
      expect(metadata.bitDepthLabel, '24-bit');
      expect(metadata.sampleRateLabel, '96 kHz');
      expect(metadata.bitrateLabel, '2304 kbps');
      expect(metadata.channels, 2);
      expect(metadata.title, 'Reference');
      expect(metadata.albumArtist, 'Album Artist');
      expect(metadata.fileSizeBytes, 42000000);
    });

    test('keeps unavailable source properties unknown', () {
      final metadata = AudioTrackMetadata.fromJson({
        'codec': 'AAC',
        'bit_depth': null,
        'sample_rate_hz': null,
        'channels': null,
        'bitrate_bps': null,
      });

      expect(metadata.bitDepthLabel, 'Unavailable');
      expect(metadata.sampleRateLabel, 'Unavailable');
      expect(metadata.bitrateLabel, 'Unavailable');
      expect(metadata.channels, isNull);
    });
  });
}
