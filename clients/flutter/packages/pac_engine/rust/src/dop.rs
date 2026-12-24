//! DSD over PCM (DoP) framing for 24-bit PCM transports.
//!
//! Each DoP channel sample carries two consecutive DSD bytes in its low
//! 16 bits and a frame marker in its most-significant byte. Markers alternate
//! between 0x05 and 0xFA once per stereo frame (or multichannel frame).
//! Input and output samples are interleaved by channel.

use crate::{ChannelLayout, SampleEncoding};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DopError {
    UnsupportedLayout,
    InvalidInputLength {
        bytes: usize,
        frame_bytes: usize,
    },
    InvalidPcmLength {
        bytes: usize,
        frame_bytes: usize,
    },
    InvalidPcmFormat,
    InvalidCarrierSampleRate(u32),
    OutputBufferTooSmall {
        required: usize,
        actual: usize,
    },
    InvalidMarker {
        frame: usize,
        channel: usize,
        marker: u8,
    },
}

impl std::fmt::Display for DopError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::UnsupportedLayout => write!(
                f,
                "DoP supports mono, stereo and standard multichannel layouts"
            ),
            Self::InvalidInputLength { bytes, frame_bytes } => write!(
                f,
                "DSD input length {bytes} is not aligned to {frame_bytes}-byte frames"
            ),
            Self::InvalidPcmLength { bytes, frame_bytes } => write!(
                f,
                "DoP PCM length {bytes} is not aligned to {frame_bytes}-byte frames"
            ),
            Self::InvalidPcmFormat => write!(f, "DoP requires packed 24-bit PCM"),
            Self::InvalidCarrierSampleRate(rate) => write!(
                f,
                "unsupported DoP carrier rate {rate} Hz; expected a DSD64-DSD1024 carrier rate"
            ),
            Self::OutputBufferTooSmall { required, actual } => write!(
                f,
                "DoP output buffer has {actual} bytes; {required} bytes are required"
            ),
            Self::InvalidMarker {
                frame,
                channel,
                marker,
            } => write!(
                f,
                "invalid DoP marker 0x{marker:02X} at frame {frame}, channel {channel}"
            ),
        }
    }
}

impl std::error::Error for DopError {}

/// Number of bytes in one interleaved DSD frame consumed by one DoP frame.
pub fn dsd_frame_bytes(channels: usize) -> Result<usize, DopError> {
    if channels == 0 || channels > 8 {
        return Err(DopError::UnsupportedLayout);
    }
    channels.checked_mul(2).ok_or(DopError::UnsupportedLayout)
}

/// Pack interleaved DSD bytes into packed 24-bit DoP PCM.
///
/// Each input channel contributes two DSD bytes per output sample. The marker
/// is written as the third (most-significant) byte of each little-endian
/// 24-bit PCM sample. The initial marker is 0x05 and alternates per frame.
pub fn pack_dsd_to_dop(dsd: &[u8], channels: usize, first_marker: u8) -> Result<Vec<u8>, DopError> {
    if !matches!(first_marker, 0x05 | 0xFA) {
        return Err(DopError::InvalidMarker {
            frame: 0,
            channel: 0,
            marker: first_marker,
        });
    }
    let input_frame_bytes = dsd_frame_bytes(channels)?;
    if dsd.len() % input_frame_bytes != 0 {
        return Err(DopError::InvalidInputLength {
            bytes: dsd.len(),
            frame_bytes: input_frame_bytes,
        });
    }

    let frames = dsd.len() / input_frame_bytes;
    let output_capacity = frames
        .checked_mul(channels)
        .and_then(|samples| samples.checked_mul(3))
        .ok_or(DopError::UnsupportedLayout)?;
    let mut output = Vec::with_capacity(output_capacity);
    for (frame_index, frame) in dsd.chunks_exact(input_frame_bytes).enumerate() {
        let marker = if frame_index % 2 == 0 {
            first_marker
        } else if first_marker == 0x05 {
            0xFA
        } else {
            0x05
        };
        for channel_bytes in frame.chunks_exact(2) {
            output.extend_from_slice(channel_bytes);
            output.push(marker);
        }
    }
    Ok(output)
}

/// Stateful, allocation-free DoP encoder for streaming DSD sources.
///
/// Marker phase is preserved across calls. Each input block must contain whole
/// DoP frames (two DSD bytes per channel); the caller supplies the output
/// storage and keeps this encoder alive for the complete stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DopEncoder {
    channels: usize,
    next_marker: u8,
    frames_encoded: u64,
}

impl DopEncoder {
    pub fn new(channels: usize, first_marker: u8) -> Result<Self, DopError> {
        if !(1..=8).contains(&channels) {
            return Err(DopError::UnsupportedLayout);
        }
        if !matches!(first_marker, 0x05 | 0xFA) {
            return Err(DopError::InvalidMarker {
                frame: 0,
                channel: 0,
                marker: first_marker,
            });
        }
        Ok(Self {
            channels,
            next_marker: first_marker,
            frames_encoded: 0,
        })
    }

    pub const fn frames_encoded(&self) -> u64 {
        self.frames_encoded
    }

    pub const fn next_marker(&self) -> u8 {
        self.next_marker
    }

    /// Pack one complete interleaved DSD block into caller-owned packed S24.
    /// Returns the number of output bytes written.
    pub fn process(&mut self, dsd: &[u8], output: &mut [u8]) -> Result<usize, DopError> {
        let input_frame_bytes = dsd_frame_bytes(self.channels)?;
        if dsd.len() % input_frame_bytes != 0 {
            return Err(DopError::InvalidInputLength {
                bytes: dsd.len(),
                frame_bytes: input_frame_bytes,
            });
        }
        let frames = dsd.len() / input_frame_bytes;
        let output_frame_bytes = self.channels * 3;
        let required = frames
            .checked_mul(output_frame_bytes)
            .ok_or(DopError::UnsupportedLayout)?;
        if output.len() < required {
            return Err(DopError::OutputBufferTooSmall {
                required,
                actual: output.len(),
            });
        }
        let frame_count = u64::try_from(frames).map_err(|_| DopError::UnsupportedLayout)?;
        let next_frames_encoded = self
            .frames_encoded
            .checked_add(frame_count)
            .ok_or(DopError::UnsupportedLayout)?;

        for (frame_index, frame) in dsd.chunks_exact(input_frame_bytes).enumerate() {
            let marker = if frame_index % 2 == 0 {
                self.next_marker
            } else if self.next_marker == 0x05 {
                0xFA
            } else {
                0x05
            };
            let output_start = frame_index * output_frame_bytes;
            for (channel, pair) in frame.chunks_exact(2).enumerate() {
                let offset = output_start + channel * 3;
                output[offset..offset + 2].copy_from_slice(pair);
                output[offset + 2] = marker;
            }
        }

        if frames % 2 != 0 {
            self.next_marker = if self.next_marker == 0x05 { 0xFA } else { 0x05 };
        }
        self.frames_encoded = next_frames_encoded;
        Ok(required)
    }
}

/// Validate and unpack DoP PCM to its original interleaved DSD byte stream.
pub fn unpack_dop_to_dsd(
    pcm: &[u8],
    channels: usize,
    first_marker: u8,
) -> Result<Vec<u8>, DopError> {
    if !matches!(first_marker, 0x05 | 0xFA) {
        return Err(DopError::InvalidMarker {
            frame: 0,
            channel: 0,
            marker: first_marker,
        });
    }
    let pcm_frame_bytes = channels
        .checked_mul(3)
        .filter(|_| (1..=8).contains(&channels))
        .ok_or(DopError::UnsupportedLayout)?;
    if pcm.len() % pcm_frame_bytes != 0 {
        return Err(DopError::InvalidPcmLength {
            bytes: pcm.len(),
            frame_bytes: pcm_frame_bytes,
        });
    }

    let frames = pcm.len() / pcm_frame_bytes;
    let output_capacity = frames
        .checked_mul(channels)
        .and_then(|samples| samples.checked_mul(2))
        .ok_or(DopError::UnsupportedLayout)?;
    let mut output = Vec::with_capacity(output_capacity);
    for (frame_index, frame) in pcm.chunks_exact(pcm_frame_bytes).enumerate() {
        let expected = if frame_index % 2 == 0 {
            first_marker
        } else if first_marker == 0x05 {
            0xFA
        } else {
            0x05
        };
        for (channel, sample) in frame.chunks_exact(3).enumerate() {
            if sample[2] != expected {
                return Err(DopError::InvalidMarker {
                    frame: frame_index,
                    channel,
                    marker: sample[2],
                });
            }
            output.extend_from_slice(&sample[..2]);
        }
    }
    Ok(output)
}

/// DoP carrier format, kept separate from ordinary PCM because high-rate
/// DSD512/DSD1024 carriers exceed the normal PCM output-rate ceiling.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DopPcmFormat {
    pub sample_rate_hz: u32,
    pub channel_layout: ChannelLayout,
    pub encoding: SampleEncoding,
}

impl DopPcmFormat {
    pub const fn channels(self) -> usize {
        self.channel_layout.channels() as usize
    }

    pub const fn bytes_per_frame(self) -> usize {
        self.channels() * 3
    }
}

/// Return the packed-S24 carrier format for a supported DSD rate.
///
/// DSD64/128/256/512/1024 map to 176.4/352.8/705.6/1411.2/2822.4 kHz
/// respectively. This describes the carrier only; it does not claim that an
/// Android output backend or attached DAC accepts the requested rate.
pub fn dop_pcm_format(
    sample_rate_hz: u32,
    layout: ChannelLayout,
) -> Result<DopPcmFormat, DopError> {
    if !matches!(
        sample_rate_hz,
        176_400 | 352_800 | 705_600 | 1_411_200 | 2_822_400
    ) {
        return Err(DopError::InvalidCarrierSampleRate(sample_rate_hz));
    }
    Ok(DopPcmFormat {
        sample_rate_hz,
        channel_layout: layout,
        encoding: SampleEncoding::Pcm24LePacked,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stereo_round_trip_preserves_dsd_and_alternates_markers() {
        let dsd = [0x11, 0x91, 0x22, 0x92, 0x33, 0x93, 0x44, 0x94];
        let dop = pack_dsd_to_dop(&dsd, 2, 0x05).unwrap();
        assert_eq!(
            dop,
            [0x11, 0x91, 0x05, 0x22, 0x92, 0x05, 0x33, 0x93, 0xFA, 0x44, 0x94, 0xFA]
        );
        assert_eq!(unpack_dop_to_dsd(&dop, 2, 0x05).unwrap(), dsd);
    }

    #[test]
    fn marker_phase_can_start_with_fa() {
        let dop = pack_dsd_to_dop(&[1, 2, 3, 4], 1, 0xFA).unwrap();
        assert_eq!(dop, [1, 2, 0xFA, 3, 4, 0x05]);
        assert_eq!(unpack_dop_to_dsd(&dop, 1, 0xFA).unwrap(), [1, 2, 3, 4]);
    }

    #[test]
    fn rejects_partial_dsd_and_pcm_frames() {
        assert!(matches!(
            pack_dsd_to_dop(&[1, 2, 3], 2, 0x05),
            Err(DopError::InvalidInputLength { .. })
        ));
        assert!(matches!(
            unpack_dop_to_dsd(&[1, 2, 0x05, 3], 1, 0x05),
            Err(DopError::InvalidPcmLength { .. })
        ));
    }

    #[test]
    fn rejects_corrupt_or_unsynchronized_markers() {
        let mut dop = pack_dsd_to_dop(&[1, 2, 3, 4], 1, 0x05).unwrap();
        dop[5] = 0x05;
        assert!(matches!(
            unpack_dop_to_dsd(&dop, 1, 0x05),
            Err(DopError::InvalidMarker { frame: 1, .. })
        ));
    }

    #[test]
    fn rejects_invalid_marker_seed_and_channel_count() {
        assert!(pack_dsd_to_dop(&[1, 2], 1, 0x00).is_err());
        assert!(pack_dsd_to_dop(&[1, 2], 9, 0x05).is_err());
    }

    #[test]
    fn streaming_encoder_preserves_marker_phase_across_odd_sized_chunks() {
        let mut encoder = DopEncoder::new(2, 0x05).unwrap();
        let mut first = [0u8; 6];
        let mut second = [0u8; 18];
        assert_eq!(encoder.process(&[1, 2, 3, 4], &mut first).unwrap(), 6);
        assert_eq!(first, [1, 2, 0x05, 3, 4, 0x05]);
        assert_eq!(encoder.next_marker(), 0xFA);
        assert_eq!(
            encoder
                .process(&[5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16], &mut second)
                .unwrap(),
            18
        );
        assert_eq!(
            &second[..18],
            &[5, 6, 0xFA, 7, 8, 0xFA, 9, 10, 0x05, 11, 12, 0x05, 13, 14, 0xFA, 15, 16, 0xFA]
        );
        let mut packed = first.to_vec();
        packed.extend_from_slice(&second);
        assert_eq!(
            unpack_dop_to_dsd(&packed, 2, 0x05).unwrap(),
            (1u8..=16).collect::<Vec<_>>()
        );
        assert_eq!(encoder.frames_encoded(), 4);
        assert_eq!(encoder.next_marker(), 0x05);
    }

    #[test]
    fn streaming_encoder_rejects_partial_frames_without_advancing_phase() {
        let mut encoder = DopEncoder::new(2, 0x05).unwrap();
        let mut output = [0u8; 6];
        assert!(matches!(
            encoder.process(&[1, 2, 3], &mut output),
            Err(DopError::InvalidInputLength { .. })
        ));
        assert_eq!(encoder.frames_encoded(), 0);
        assert_eq!(encoder.next_marker(), 0x05);
    }

    #[test]
    fn streaming_encoder_rejects_short_output_before_writing() {
        let mut encoder = DopEncoder::new(2, 0x05).unwrap();
        let mut output = [0xAA; 5];
        assert!(matches!(
            encoder.process(&[1, 2, 3, 4], &mut output),
            Err(DopError::OutputBufferTooSmall { .. })
        ));
        assert_eq!(output, [0xAA; 5]);
        assert_eq!(encoder.frames_encoded(), 0);
    }

    #[test]
    fn dop_carrier_format_supports_dsd256_and_dsd1024_rates() {
        let dsd256 = dop_pcm_format(705_600, ChannelLayout::Stereo).unwrap();
        assert_eq!(dsd256.encoding, SampleEncoding::Pcm24LePacked);
        assert_eq!(dsd256.bytes_per_frame(), 6);

        let dsd1024 = dop_pcm_format(2_822_400, ChannelLayout::Surround7_1).unwrap();
        assert_eq!(dsd1024.channels(), 8);
        assert_eq!(dsd1024.bytes_per_frame(), 24);
    }

    #[test]
    fn dop_carrier_format_rejects_non_dsd_rates() {
        assert!(matches!(
            dop_pcm_format(48_000, ChannelLayout::Stereo),
            Err(DopError::InvalidCarrierSampleRate(48_000))
        ));
    }
}
