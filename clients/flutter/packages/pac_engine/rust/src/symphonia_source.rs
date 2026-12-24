//! Symphonia-backed streaming decoder adapter for PAC.
//!
//! Decoder and demuxer work runs on a PAC producer thread. Decoded samples are
//! retained at the narrowest supported integer precision (16, packed 24 or 32
//! bits). Symphonia's decoded i32 samples are left-aligned, so the adapter packs
//! them without a float round-trip or loss of source integer precision.

use crate::source::{PcmSource, PcmSourceError};
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use symphonia::core::audio::{Channels, Position};
use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::codecs::registry::CodecRegistry;
use symphonia::core::common::Tier;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, FormatReader, SeekMode, SeekTo, TrackType};
use symphonia::core::io::{MediaSource, MediaSourceStream};
use symphonia::core::meta::{MetadataOptions, StandardTag, Tag};
use symphonia::core::units::{Time, TimeBase, Timestamp};
use symphonia_opus::OpusDecoder;

/// Pull-based Symphonia decoder. It owns its demuxer and decoder and retains
/// one decoded packet at a time so callers can request arbitrary frame blocks.
pub struct SymphoniaPcmReader {
    format_reader: Box<dyn FormatReader>,
    decoder: Box<dyn symphonia::core::codecs::audio::AudioDecoder>,
    track_id: u32,
    pcm_format: PcmFormat,
    expected_channels: Channels,
    total_frames: Option<u64>,
    replay_gain_db: Option<f64>,
    time_base: TimeBase,
    start_ts: Timestamp,
    position_frames: u64,
    discard_frames: u64,
    pending_samples: Vec<i32>,
    max_packet_frames: usize,
    pending_offset: usize,
    ended: bool,
}

/// Parse ReplayGain dB values while rejecting malformed or implausible tags.
pub(crate) fn parse_replay_gain_db(value: &str) -> Option<f64> {
    crate::replay_gain::parse_replay_gain_db(value)
}

fn replay_gain_from_tag(tag: &Tag) -> Option<(bool, bool, f64)> {
    let key = tag.raw.key.trim().to_ascii_lowercase();
    let (is_track, is_peak) = match &tag.std {
        Some(StandardTag::ReplayGainTrackGain(_)) => (true, false),
        Some(StandardTag::ReplayGainAlbumGain(_)) => (false, false),
        _ => match key.as_str() {
            "replaygain_track_gain" | "replay_gain_track_gain" => (true, false),
            "replaygain_album_gain" | "replay_gain_album_gain" => (false, false),
            "replaygain_track_peak" | "replay_gain_track_peak" => (true, true),
            "replaygain_album_peak" | "replay_gain_album_peak" => (false, true),
            _ => return None,
        },
    };
    let value = match &tag.std {
        Some(StandardTag::ReplayGainTrackGain(value)) if !is_peak => value.to_string(),
        Some(StandardTag::ReplayGainAlbumGain(value)) if !is_peak => value.to_string(),
        _ => tag.raw.value.to_string(),
    };
    let parsed = if is_peak {
        crate::replay_gain::parse_replay_gain_peak(&value)
    } else {
        parse_replay_gain_db(&value)
    }?;
    Some((is_track, is_peak, parsed))
}

fn replay_gain_from_revision(revision: &symphonia::core::meta::MetadataRevision) -> Option<f64> {
    let tags = revision.media.tags.iter().chain(
        revision
            .per_track
            .iter()
            .flat_map(|track| track.metadata.tags.iter()),
    );
    let (mut track_gain, mut album_gain, mut track_peak, mut album_peak) =
        (None, None, None, None);
    for tag in tags {
        if let Some((is_track, is_peak, value)) = replay_gain_from_tag(tag) {
            let target = match (is_track, is_peak) {
                (true, false) => &mut track_gain,
                (false, false) => &mut album_gain,
                (true, true) => &mut track_peak,
                (false, true) => &mut album_peak,
            };
            if target.is_none() {
                *target = Some(value);
            }
        }
    }
    if let Some(gain) = track_gain {
        Some(crate::replay_gain::cap_replay_gain_db(gain, track_peak))
    } else {
        album_gain.map(|gain| crate::replay_gain::cap_replay_gain_db(gain, album_peak))
    }
}

fn channel_layout_for(channels: &Channels) -> Result<ChannelLayout, String> {
    let Channels::Positioned(positions) = channels else {
        return Err(format!(
            "PAC requires a named speaker layout; discrete or ambisonic channels are not supported: {channels:?}"
        ));
    };

    if *positions == Position::FRONT_CENTER {
        return Ok(ChannelLayout::Mono);
    }
    if *positions == (Position::FRONT_LEFT | Position::FRONT_RIGHT) {
        return Ok(ChannelLayout::Stereo);
    }

    let front_and_lfe =
        Position::FRONT_LEFT | Position::FRONT_RIGHT | Position::FRONT_CENTER | Position::LFE1;
    if *positions == (front_and_lfe | Position::REAR_LEFT | Position::REAR_RIGHT) {
        return Ok(ChannelLayout::Surround5_1);
    }
    if *positions == (front_and_lfe | Position::SIDE_LEFT | Position::SIDE_RIGHT) {
        return Ok(ChannelLayout::Surround5_1Side);
    }
    if *positions
        == (front_and_lfe
            | Position::REAR_LEFT
            | Position::REAR_RIGHT
            | Position::SIDE_LEFT
            | Position::SIDE_RIGHT)
    {
        return Ok(ChannelLayout::Surround7_1);
    }

    Err(format!(
        "PAC does not support this positioned channel layout: {channels:?}"
    ))
}

impl SymphoniaPcmReader {
    pub fn open<R: MediaSource + 'static>(source: R) -> Result<Self, String> {
        let stream = MediaSourceStream::new(Box::new(source), Default::default());
        let mut format_reader = symphonia::default::get_probe()
            .probe(
                &Hint::new(),
                stream,
                FormatOptions::default(),
                MetadataOptions::default(),
            )
            .map_err(|error| format!("container probe failed: {error}"))?;

        let replay_gain_db = format_reader
            .metadata()
            .current()
            .and_then(replay_gain_from_revision);

        let track = format_reader
            .default_track(TrackType::Audio)
            .ok_or_else(|| "container has no audio track".to_string())?;
        let codec_params = track
            .codec_params
            .as_ref()
            .ok_or_else(|| "audio track has no codec parameters".to_string())?;
        let audio_params = codec_params
            .audio()
            .ok_or_else(|| "selected track is not an audio track".to_string())?;
        let sample_rate = audio_params
            .sample_rate
            .ok_or_else(|| "audio track does not declare a sample rate".to_string())?;
        let expected_channels = audio_params
            .channels
            .clone()
            .ok_or_else(|| "audio track does not declare a channel layout".to_string())?;
        let channel_layout = channel_layout_for(&expected_channels)?;
        let channel_count = channel_layout.channels() as usize;
        let max_packet_frames: usize = audio_params
            .max_frames_per_packet
            .unwrap_or(65_536)
            .try_into()
            .map_err(|_| "codec packet frame limit is too large for PAC".to_string())?;
        if max_packet_frames == 0 || max_packet_frames > 65_536 {
            return Err("codec packet exceeds PAC's bounded 65,536-frame decoder buffer".into());
        }
        let pending_capacity = max_packet_frames
            .checked_mul(channel_count)
            .ok_or_else(|| "decoder sample buffer size overflow".to_string())?;
        let source_bits = audio_params.bits_per_sample.unwrap_or(32);
        let output_encoding = match source_bits {
            1..=16 => SampleEncoding::PcmS16Le,
            17..=24 => SampleEncoding::Pcm24LePacked,
            25..=32 => SampleEncoding::PcmS32Le,
            bits => {
                return Err(format!(
                    "PAC does not support {bits}-bit decoded integer PCM."
                ))
            }
        };
        let pcm_format = PcmFormat::new(sample_rate, channel_layout, output_encoding)
            .map_err(|error| error.to_string())?;
        let mut codec_registry = CodecRegistry::new();
        symphonia::default::register_enabled_codecs(&mut codec_registry);
        codec_registry.register_audio_decoder_at_tier::<OpusDecoder>(Tier::Fallback);
        let decoder = codec_registry
            .make_audio_decoder(audio_params, &AudioDecoderOptions::default())
            .map_err(|error| format!("audio codec is not supported: {error}"))?;

        let track_id = track.id;
        // Symphonia uses zero when a track duration is not known; do not expose that as an exact zero-length stream.
        let total_frames = track.num_frames.filter(|frames| *frames > 0);
        let start_ts = track.start_ts;
        let time_base = track
            .time_base
            .or_else(|| TimeBase::try_from_recip(sample_rate))
            .ok_or_else(|| "audio track has no usable time base".to_string())?;

        Ok(Self {
            format_reader,
            decoder,
            track_id,
            pcm_format,
            expected_channels,
            total_frames,
            replay_gain_db,
            time_base,
            start_ts,
            position_frames: 0,
            discard_frames: 0,
            pending_samples: Vec::with_capacity(pending_capacity),
            max_packet_frames,
            pending_offset: 0,
            ended: false,
        })
    }

    fn decode_next_packet(&mut self) -> Result<bool, PcmSourceError> {
        loop {
            let packet = match self.format_reader.next_packet() {
                Ok(Some(packet)) => packet,
                Ok(None) => {
                    self.ended = true;
                    return Ok(false);
                }
                Err(error) => {
                    return Err(PcmSourceError::Decode(format!(
                        "container packet read failed: {error}"
                    )))
                }
            };
            if packet.track_id != self.track_id {
                continue;
            }

            let decoded = self.decoder.decode(&packet).map_err(|error| {
                PcmSourceError::Decode(format!("codec packet decode failed: {error}"))
            })?;
            if decoded.spec().channels() != &self.expected_channels {
                return Err(PcmSourceError::Decode(
                    "decoded channel layout changed; PAC requires an explicit layout renegotiation"
                        .into(),
                ));
            }

            if decoded.frames() > self.max_packet_frames {
                return Err(PcmSourceError::Decode(
                    "codec emitted a packet larger than PAC's preallocated decoder buffer".into(),
                ));
            }
            let sample_count = decoded.samples_interleaved();
            if sample_count > self.pending_samples.capacity() {
                return Err(PcmSourceError::Decode(
                    "codec emitted more samples than PAC's preallocated decoder buffer".into(),
                ));
            }
            self.pending_samples.clear();
            self.pending_samples.resize(sample_count, 0);
            decoded.copy_to_slice_interleaved(&mut self.pending_samples[..]);
            self.pending_offset = 0;
            if !self.pending_samples.is_empty() {
                return Ok(true);
            }
        }
    }

    /// Track gain takes precedence over album gain when both are tagged.
    pub fn replay_gain_db(&self) -> Option<f64> {
        self.replay_gain_db
    }

    fn frame_from_timestamp(&self, timestamp: Timestamp) -> Result<u64, PcmSourceError> {
        let relative = timestamp
            .get()
            .checked_sub(self.start_ts.get())
            .ok_or(PcmSourceError::OffsetOverflow)?;
        if relative < 0 {
            return Ok(0);
        }
        let time = self
            .time_base
            .calc_time(Timestamp::new(relative))
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let time_nanos: u128 = time
            .as_nanos()
            .try_into()
            .map_err(|_| PcmSourceError::OffsetOverflow)?;
        let frames = time_nanos
            .checked_mul(self.pcm_format.sample_rate_hz as u128)
            .ok_or(PcmSourceError::OffsetOverflow)?
            / 1_000_000_000;
        frames
            .try_into()
            .map_err(|_| PcmSourceError::OffsetOverflow)
    }
}

impl PcmSource for SymphoniaPcmReader {
    fn format(&self) -> PcmFormat {
        self.pcm_format
    }

    /// Returns zero when the container does not declare an exact frame count.
    fn total_frames(&self) -> u64 {
        self.total_frames.unwrap_or(0)
    }

    fn has_known_duration(&self) -> bool {
        self.total_frames.is_some()
    }

    fn position_frames(&self) -> u64 {
        self.position_frames
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        if let Some(total_frames) = self.total_frames {
            if frame > total_frames {
                return Err(PcmSourceError::SeekOutOfRange {
                    requested_frame: frame,
                    total_frames,
                });
            }
        }

        let nanos = (frame as u128)
            .checked_mul(1_000_000_000)
            .ok_or(PcmSourceError::OffsetOverflow)?
            / self.pcm_format.sample_rate_hz as u128;
        let nanos: i128 = nanos
            .try_into()
            .map_err(|_| PcmSourceError::OffsetOverflow)?;
        let time = Time::try_new(
            (nanos / 1_000_000_000)
                .try_into()
                .map_err(|_| PcmSourceError::OffsetOverflow)?,
            (nanos % 1_000_000_000)
                .try_into()
                .map_err(|_| PcmSourceError::OffsetOverflow)?,
        )
        .ok_or(PcmSourceError::OffsetOverflow)?;
        let relative_ts = self
            .time_base
            .calc_timestamp(time)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let absolute_ts = relative_ts
            .get()
            .checked_add(self.start_ts.get())
            .ok_or(PcmSourceError::OffsetOverflow)?;

        let seeked = self
            .format_reader
            .seek(
                SeekMode::Accurate,
                SeekTo::Timestamp {
                    ts: Timestamp::new(absolute_ts),
                    track_id: self.track_id,
                },
            )
            .map_err(|error| PcmSourceError::Decode(format!("container seek failed: {error}")))?;
        self.decoder.reset();
        self.pending_samples.clear();
        self.pending_offset = 0;
        self.ended = false;

        let actual_frame = self.frame_from_timestamp(seeked.actual_ts)?;
        self.position_frames = actual_frame;
        self.discard_frames = frame.saturating_sub(actual_frame);
        Ok(())
    }

    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError> {
        self.pcm_format
            .validate_buffer(destination)
            .map_err(PcmSourceError::InvalidDestination)?;
        let frame_bytes = self
            .pcm_format
            .bytes_per_frame()
            .map_err(PcmSourceError::InvalidDestination)?;
        let channels = self.pcm_format.channels() as usize;
        let requested_frames = destination.len() / frame_bytes;
        if requested_frames == 0 {
            return Ok(0);
        }

        let mut written_frames = 0usize;
        while written_frames < requested_frames {
            if self.pending_offset < self.pending_samples.len() {
                let available_samples = self.pending_samples.len() - self.pending_offset;
                if available_samples % channels != 0 {
                    return Err(PcmSourceError::Decode(
                        "decoder returned a partial PCM frame".into(),
                    ));
                }
                let available_frames = available_samples / channels;
                if self.discard_frames > 0 {
                    let discard_limit = self.discard_frames.min(usize::MAX as u64) as usize;
                    let discarded = available_frames.min(discard_limit);
                    self.pending_offset += discarded * channels;
                    self.discard_frames -= discarded as u64;
                    self.position_frames = self
                        .position_frames
                        .checked_add(discarded as u64)
                        .ok_or(PcmSourceError::OffsetOverflow)?;
                    continue;
                }

                let frames = available_frames.min(requested_frames - written_frames);
                let samples = frames * channels;
                let output_start = written_frames * frame_bytes;
                for (index, sample) in self.pending_samples
                    [self.pending_offset..self.pending_offset + samples]
                    .iter()
                    .enumerate()
                {
                    match self.pcm_format.encoding {
                        SampleEncoding::PcmS16Le => {
                            let value = (*sample >> 16) as i16;
                            let byte_start = output_start + index * 2;
                            destination[byte_start..byte_start + 2]
                                .copy_from_slice(&value.to_le_bytes());
                        }
                        SampleEncoding::Pcm24LePacked => {
                            let value = *sample >> 8;
                            let bytes = value.to_le_bytes();
                            let byte_start = output_start + index * 3;
                            destination[byte_start..byte_start + 3].copy_from_slice(&bytes[..3]);
                        }
                        SampleEncoding::PcmS32Le => {
                            let byte_start = output_start + index * 4;
                            destination[byte_start..byte_start + 4]
                                .copy_from_slice(&sample.to_le_bytes());
                        }
                    }
                }
                self.pending_offset += samples;
                written_frames += frames;
                self.position_frames = self
                    .position_frames
                    .checked_add(frames as u64)
                    .ok_or(PcmSourceError::OffsetOverflow)?;
                continue;
            }

            if self.ended || !self.decode_next_packet()? {
                break;
            }
        }

        Ok(written_frames)
    }
}

#[cfg(test)]
mod channel_layout_tests {
    use super::*;

    #[test]
    fn accepts_mono_and_stereo_position_masks() {
        assert_eq!(
            channel_layout_for(&Channels::Positioned(Position::FRONT_CENTER)).unwrap(),
            ChannelLayout::Mono
        );
        assert_eq!(
            channel_layout_for(&Channels::Positioned(
                Position::FRONT_LEFT | Position::FRONT_RIGHT
            ))
            .unwrap(),
            ChannelLayout::Stereo
        );
        assert!(channel_layout_for(&Channels::Positioned(Position::FRONT_LEFT)).is_err());
    }

    #[test]
    fn accepts_rear_and_side_5_1_layouts() {
        let common =
            Position::FRONT_LEFT | Position::FRONT_RIGHT | Position::FRONT_CENTER | Position::LFE1;
        assert_eq!(
            channel_layout_for(&Channels::Positioned(
                common | Position::REAR_LEFT | Position::REAR_RIGHT
            ))
            .unwrap(),
            ChannelLayout::Surround5_1
        );
        assert_eq!(
            channel_layout_for(&Channels::Positioned(
                common | Position::SIDE_LEFT | Position::SIDE_RIGHT
            ))
            .unwrap(),
            ChannelLayout::Surround5_1Side
        );
    }

    #[test]
    fn accepts_7_1_and_rejects_unmapped_layouts() {
        let common =
            Position::FRONT_LEFT | Position::FRONT_RIGHT | Position::FRONT_CENTER | Position::LFE1;
        let seven_one = common
            | Position::REAR_LEFT
            | Position::REAR_RIGHT
            | Position::SIDE_LEFT
            | Position::SIDE_RIGHT;
        assert_eq!(
            channel_layout_for(&Channels::Positioned(seven_one)).unwrap(),
            ChannelLayout::Surround7_1
        );
        assert!(channel_layout_for(&Channels::Positioned(
            Position::FRONT_LEFT | Position::SIDE_LEFT
        ))
        .is_err());
    }

    #[test]
    fn rejects_discrete_channel_layouts() {
        assert!(channel_layout_for(&Channels::Discrete(6)).is_err());
    }
}

#[cfg(test)]
mod replay_gain_tests {
    use super::*;

    #[test]
    fn parses_replay_gain_values_with_or_without_unit() {
        assert_eq!(parse_replay_gain_db("-7.25 dB"), Some(-7.25));
        assert_eq!(parse_replay_gain_db(" 1.5db "), Some(1.5));
        assert_eq!(parse_replay_gain_db("0.0"), Some(0.0));
    }

    #[test]
    fn rejects_invalid_or_out_of_range_replay_gain_values() {
        assert_eq!(parse_replay_gain_db("not a number"), None);
        assert_eq!(parse_replay_gain_db("NaN"), None);
        assert_eq!(parse_replay_gain_db("inf"), None);
        assert_eq!(parse_replay_gain_db("12.01 dB"), None);
        assert_eq!(parse_replay_gain_db("-60.1 dB"), None);
    }

    #[test]
    fn prefers_track_gain_to_album_gain() {
        let mut revision =
            symphonia::core::meta::MetadataBuilder::new(symphonia::core::meta::MetadataInfo {
                metadata: symphonia::core::meta::METADATA_ID_NULL,
                short_name: "test",
                long_name: "test",
            });
        revision.add_tag(Tag::new_std(
            symphonia::core::meta::RawTag::new("REPLAYGAIN_ALBUM_GAIN", "-4.0 dB"),
            StandardTag::ReplayGainAlbumGain(std::sync::Arc::new("-4.0 dB".to_string())),
        ));
        revision.add_tag(Tag::new_std(
            symphonia::core::meta::RawTag::new("REPLAYGAIN_TRACK_GAIN", "-8.0 dB"),
            StandardTag::ReplayGainTrackGain(std::sync::Arc::new("-8.0 dB".to_string())),
        ));
        assert_eq!(replay_gain_from_revision(&revision.build()), Some(-8.0));
    }

    #[test]
    fn falls_back_to_album_gain_when_track_gain_is_missing() {
        let mut revision =
            symphonia::core::meta::MetadataBuilder::new(symphonia::core::meta::MetadataInfo {
                metadata: symphonia::core::meta::METADATA_ID_NULL,
                short_name: "test",
                long_name: "test",
            });
        revision.add_tag(Tag::new_std(
            symphonia::core::meta::RawTag::new("REPLAYGAIN_ALBUM_GAIN", "-4.0 dB"),
            StandardTag::ReplayGainAlbumGain(std::sync::Arc::new("-4.0 dB".to_string())),
        ));
        assert_eq!(replay_gain_from_revision(&revision.build()), Some(-4.0));
    }
}
