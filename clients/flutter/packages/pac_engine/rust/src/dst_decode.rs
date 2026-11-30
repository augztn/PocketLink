//! Bounded DSDIFF DST frame decoding for PocketLink Audio Core.
//!
//! Decoded bytes use DSDIFF channel-interleaved, MSB-first layout. Each
//! frame is decoded into caller-owned output storage, and optional DSTC
//! checksums are verified before the buffer is returned.

use crate::dsd_container::{DsdBitOrder, DsdCompression, DsdContainer, DsdContainerKind};
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DstDecodeConfig {
    /// Hard ceiling for the complete decoded DSD buffer.
    pub max_output_bytes: usize,
}

impl DstDecodeConfig {
    pub const fn new(max_output_bytes: usize) -> Self {
        Self { max_output_bytes }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DstDecodeError {
    NotDstDsdiff,
    UnsupportedFrameRate(Option<u16>),
    UnsupportedSampleRate(u32),
    UnsupportedChannelCount(u16),
    NoFrames,
    OutputLimitExceeded {
        requested: usize,
        maximum: usize,
    },
    SizeOverflow,
    AllocationFailed,
    DecoderInit(String),
    FrameDecode {
        frame_index: usize,
        message: String,
    },
    UnexpectedFrameLength {
        frame_index: usize,
        expected: usize,
        actual: usize,
    },
    ChecksumMismatch {
        frame_index: usize,
        expected: u32,
        actual: u32,
    },
}

impl fmt::Display for DstDecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotDstDsdiff => write!(f, "source is not DST-compressed DSDIFF"),
            Self::UnsupportedFrameRate(rate) => write!(f, "unsupported DST frame rate: {rate:?}"),
            Self::UnsupportedSampleRate(rate) => write!(f, "unsupported DSD sample rate: {rate}"),
            Self::UnsupportedChannelCount(channels) => {
                write!(f, "unsupported DST channel count: {channels}")
            }
            Self::NoFrames => write!(f, "DST container contains no frames"),
            Self::OutputLimitExceeded { requested, maximum } => write!(
                f,
                "DST decode requests {requested} bytes; configured maximum is {maximum}"
            ),
            Self::SizeOverflow => write!(f, "DST decoded output size overflow"),
            Self::AllocationFailed => write!(f, "could not reserve DST decoded output buffer"),
            Self::DecoderInit(message) => write!(f, "could not initialize DST decoder: {message}"),
            Self::FrameDecode {
                frame_index,
                message,
            } => write!(f, "DST frame {frame_index} failed to decode: {message}"),
            Self::UnexpectedFrameLength {
                frame_index,
                expected,
                actual,
            } => write!(
                f,
                "DST frame {frame_index} decoded {actual} bytes; expected {expected}"
            ),
            Self::ChecksumMismatch {
                frame_index,
                expected,
                actual,
            } => write!(
                f,
                "DST frame {frame_index} CRC32 mismatch: expected {expected:08x}, got {actual:08x}"
            ),
        }
    }
}

impl std::error::Error for DstDecodeError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedDsdBuffer {
    pub sample_rate_hz: u32,
    pub channels: u16,
    /// Interleaved DSD bytes, channel-interleaved at byte granularity, MSB first.
    pub data: Vec<u8>,
}

impl DecodedDsdBuffer {
    pub fn samples_per_channel(&self) -> usize {
        (self.data.len() / usize::from(self.channels)) * 8
    }
}

/// Decode all DST frames in a parsed DSDIFF container.
///
/// The output allocation is bounded before allocation. A frame decode or
/// optional DSTC checksum failure aborts the operation; partially decoded
/// audio is never returned.
pub fn decode(
    source: &DsdContainer<'_>,
    config: DstDecodeConfig,
) -> Result<DecodedDsdBuffer, DstDecodeError> {
    if source.info.kind != DsdContainerKind::Dsdiff
        || source.info.compression != DsdCompression::Dst
        || source.info.bit_order != DsdBitOrder::MostSignificantBitFirst
    {
        return Err(DstDecodeError::NotDstDsdiff);
    }
    if source.dst_frame_rate != Some(75) {
        return Err(DstDecodeError::UnsupportedFrameRate(source.dst_frame_rate));
    }
    if source.dst_frames.is_empty() {
        return Err(DstDecodeError::NoFrames);
    }
    if !(1..=6).contains(&source.info.channels) {
        return Err(DstDecodeError::UnsupportedChannelCount(
            source.info.channels,
        ));
    }
    if !matches!(
        source.info.sample_rate_hz,
        2_822_400 | 5_644_800 | 11_289_600
    ) {
        return Err(DstDecodeError::UnsupportedSampleRate(
            source.info.sample_rate_hz,
        ));
    }

    let mut decoder = dst_decoder::decoder::DstDecoder::new(
        usize::from(source.info.channels),
        source.info.sample_rate_hz as usize,
    )
    .map_err(|error| DstDecodeError::DecoderInit(error.to_string()))?;
    let frame_bytes = decoder.dsd_frame_bytes();
    let output_bytes = frame_bytes
        .checked_mul(source.dst_frames.len())
        .ok_or(DstDecodeError::SizeOverflow)?;
    if output_bytes > config.max_output_bytes {
        return Err(DstDecodeError::OutputLimitExceeded {
            requested: output_bytes,
            maximum: config.max_output_bytes,
        });
    }

    let mut data = Vec::new();
    data.try_reserve_exact(output_bytes)
        .map_err(|_| DstDecodeError::AllocationFailed)?;
    data.resize(output_bytes, 0);

    for (frame_index, frame) in source.dst_frames.iter().enumerate() {
        let start = frame_index
            .checked_mul(frame_bytes)
            .ok_or(DstDecodeError::SizeOverflow)?;
        let end = start
            .checked_add(frame_bytes)
            .ok_or(DstDecodeError::SizeOverflow)?;
        let destination = &mut data[start..end];
        let written = decoder
            .decode_frame(frame.data, destination)
            .map_err(|error| DstDecodeError::FrameDecode {
                frame_index,
                message: error.to_string(),
            })?;
        if written != frame_bytes {
            return Err(DstDecodeError::UnexpectedFrameLength {
                frame_index,
                expected: frame_bytes,
                actual: written,
            });
        }
        if let Some(expected) = frame.expected_crc32 {
            let actual = crc32_ieee(destination);
            if actual != expected {
                return Err(DstDecodeError::ChecksumMismatch {
                    frame_index,
                    expected,
                    actual,
                });
            }
        }
    }

    Ok(DecodedDsdBuffer {
        sample_rate_hz: source.info.sample_rate_hz,
        channels: source.info.channels,
        data,
    })
}

/// IEEE CRC-32 used by DSDIFF DSTC chunks.
fn crc32_ieee(bytes: &[u8]) -> u32 {
    let mut crc = !0u32;
    for byte in bytes {
        crc ^= u32::from(*byte);
        for _ in 0..8 {
            let mask = 0u32.wrapping_sub(crc & 1);
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsd_container::{DsdContainerInfo, DstFrame};

    fn plain_dst_frame(value: u8) -> Vec<u8> {
        // A zero coded flag, zero dummy bit and six zero stuffing bits,
        // followed by one complete DSD64 stereo frame.
        let mut frame = vec![0; 1 + 9_408];
        frame[1..].fill(value);
        frame
    }

    fn source<'a>(frame: &'a [u8], checksum: Option<u32>) -> DsdContainer<'a> {
        DsdContainer {
            info: DsdContainerInfo {
                kind: DsdContainerKind::Dsdiff,
                compression: DsdCompression::Dst,
                sample_rate_hz: 2_822_400,
                channels: 2,
                sample_count_per_channel: None,
                bit_order: DsdBitOrder::MostSignificantBitFirst,
                block_size_per_channel: None,
                data_offset: 0,
                data_len: frame.len(),
            },
            data: frame,
            dst_frames: vec![DstFrame {
                data: frame,
                expected_crc32: checksum,
            }],
            dst_frame_rate: Some(75),
        }
    }

    #[test]
    fn decodes_plain_dst_frame_to_interleaved_dsd() {
        let frame = plain_dst_frame(0x69);
        let decoded = decode(&source(&frame, None), DstDecodeConfig::new(9_408)).unwrap();
        assert_eq!(decoded.sample_rate_hz, 2_822_400);
        assert_eq!(decoded.channels, 2);
        assert_eq!(decoded.data, vec![0x69; 9_408]);
        assert_eq!(decoded.samples_per_channel(), 37_632);
    }

    #[test]
    fn verifies_dstc_crc32_after_decoding() {
        let frame = plain_dst_frame(0x69);
        let expected = crc32_ieee(&frame[1..]);
        assert_eq!(expected, 0xe92b_7eb9);
        let decoded = decode(&source(&frame, Some(expected)), DstDecodeConfig::new(9_408)).unwrap();
        assert_eq!(decoded.data, vec![0x69; 9_408]);
    }

    #[test]
    fn rejects_dstc_checksum_mismatch() {
        let frame = plain_dst_frame(0x69);
        let expected = crc32_ieee(&frame[1..]) ^ 1;
        assert!(matches!(
            decode(&source(&frame, Some(expected)), DstDecodeConfig::new(9_408)),
            Err(DstDecodeError::ChecksumMismatch { frame_index: 0, .. })
        ));
    }

    #[test]
    fn rejects_output_over_limit_before_allocating() {
        let frame = plain_dst_frame(0x69);
        assert!(matches!(
            decode(&source(&frame, None), DstDecodeConfig::new(9_407)),
            Err(DstDecodeError::OutputLimitExceeded {
                requested: 9_408,
                maximum: 9_407
            })
        ));
    }

    #[test]
    fn rejects_malformed_dst_frame_without_returning_partial_audio() {
        let frame = [0u8];
        assert!(matches!(
            decode(&source(&frame, None), DstDecodeConfig::new(9_408)),
            Err(DstDecodeError::FrameDecode { frame_index: 0, .. })
        ));
    }

    #[test]
    fn rejects_non_dst_and_unsupported_rate_or_channel_count() {
        let frame = plain_dst_frame(0x69);
        let mut container = source(&frame, None);
        container.info.compression = DsdCompression::Dsd;
        assert_eq!(
            decode(&container, DstDecodeConfig::new(9_408)),
            Err(DstDecodeError::NotDstDsdiff)
        );

        let mut container = source(&frame, None);
        container.info.sample_rate_hz = 3_072_000;
        assert_eq!(
            decode(&container, DstDecodeConfig::new(9_408)),
            Err(DstDecodeError::UnsupportedSampleRate(3_072_000))
        );

        let mut container = source(&frame, None);
        container.info.channels = 7;
        assert_eq!(
            decode(&container, DstDecodeConfig::new(9_408)),
            Err(DstDecodeError::UnsupportedChannelCount(7))
        );
    }

    #[test]
    fn crc32_matches_standard_check_value() {
        assert_eq!(crc32_ieee(b"123456789"), 0xcbf4_3926);
    }

    fn dsdiff_dst_fixture(frame: &[u8]) -> Vec<u8> {
        let mut properties = Vec::new();
        properties.extend_from_slice(b"SND ");
        properties.extend_from_slice(b"FS  ");
        properties.extend_from_slice(&4u64.to_be_bytes());
        properties.extend_from_slice(&2_822_400u32.to_be_bytes());
        properties.extend_from_slice(b"CHNL");
        properties.extend_from_slice(&2u64.to_be_bytes());
        properties.extend_from_slice(&2u16.to_be_bytes());
        properties.extend_from_slice(b"CMPR");
        properties.extend_from_slice(&6u64.to_be_bytes());
        properties.extend_from_slice(b"DST ");
        properties.extend_from_slice(&[1, b'D']);

        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"FRM8");
        bytes.extend_from_slice(&0u64.to_be_bytes());
        bytes.extend_from_slice(b"DSD ");
        bytes.extend_from_slice(b"PROP");
        bytes.extend_from_slice(&(properties.len() as u64).to_be_bytes());
        bytes.extend_from_slice(&properties);
        if properties.len() % 2 != 0 {
            bytes.push(0);
        }

        let mut dst = Vec::new();
        dst.extend_from_slice(b"FRTE");
        dst.extend_from_slice(&6u64.to_be_bytes());
        dst.extend_from_slice(&1u32.to_be_bytes());
        dst.extend_from_slice(&75u16.to_be_bytes());
        dst.extend_from_slice(b"DSTF");
        dst.extend_from_slice(&(frame.len() as u64).to_be_bytes());
        dst.extend_from_slice(frame);
        if frame.len() % 2 != 0 {
            dst.push(0);
        }
        bytes.extend_from_slice(b"DST ");
        bytes.extend_from_slice(&(dst.len() as u64).to_be_bytes());
        bytes.extend_from_slice(&dst);

        let form_size = (bytes.len() - 12) as u64;
        bytes[4..12].copy_from_slice(&form_size.to_be_bytes());
        bytes
    }

    #[test]
    fn parses_decodes_and_converts_dst_container_end_to_end() {
        use crate::dsd_pcm::{convert_decoded, DsdPcmConfig};
        use crate::dsd_container::DsdContainer;

        let mut compressed_frame = plain_dst_frame(0x69);
        let bytes = dsdiff_dst_fixture(&compressed_frame);
        let parsed = DsdContainer::parse(&bytes).unwrap();
        assert_eq!(parsed.dst_frames.len(), 1);

        let decoded = decode(&parsed, DstDecodeConfig::new(9_408)).unwrap();
        assert_eq!(decoded.data.len(), 9_408);
        assert_eq!(decoded.samples_per_channel(), 37_632);

        let pcm = convert_decoded(&decoded, DsdPcmConfig::new(44_100, 588)).unwrap();
        assert_eq!(pcm.sample_rate_hz, 44_100);
        assert_eq!(pcm.channels, 2);
        assert_eq!(pcm.frames(), 588);
        assert!(pcm.samples.iter().all(|sample| sample.is_finite()));
        assert!(pcm.samples.iter().any(|sample| sample.abs() > 0.001));

        compressed_frame.fill(0);
    }

}
