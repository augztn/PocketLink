//! DSD over PCM (DoP) framing for 24-bit PCM transports.
//!
//! Each DoP channel sample carries two consecutive DSD bytes in its low
//! 16 bits and a frame marker in its most-significant byte. Markers alternate
//! between 0x05 and 0xFA once per stereo frame (or multichannel frame).
//! Input and output samples are interleaved by channel.

use crate::{ChannelLayout, PcmFormat, SampleEncoding};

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
    let mut output = Vec::with_capacity(frames * channels * 3);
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
    let mut output = Vec::with_capacity(frames * channels * 2);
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

/// Return the PCM transport format used to carry DoP frames.
pub fn dop_pcm_format(sample_rate_hz: u32, layout: ChannelLayout) -> Result<PcmFormat, DopError> {
    PcmFormat::new(sample_rate_hz, layout, SampleEncoding::Pcm24LePacked)
        .map_err(|_| DopError::InvalidPcmFormat)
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
}
