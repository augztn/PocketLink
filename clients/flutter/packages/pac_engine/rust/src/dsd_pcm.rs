//! DSD-to-PCM decimation for uncompressed DSF and DSDIFF payloads.
//!
//! This is an offline bounded conversion primitive, not a real-time streaming
//! decoder. DST-compressed payloads are decoded by `dst_decode` before this stage.

use crate::dsd_container::{DsdBitOrder, DsdCompression, DsdContainer, DsdContainerKind};
use crate::dst_decode::DecodedDsdBuffer;
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DsdPcmConfig {
    pub output_sample_rate_hz: u32,
    /// Odd FIR length. Larger values improve stop-band rejection at higher cost.
    pub filter_taps: usize,
    /// Hard cap to prevent untrusted media from causing unbounded allocation.
    pub max_output_frames: usize,
}

impl DsdPcmConfig {
    pub const fn new(output_sample_rate_hz: u32, max_output_frames: usize) -> Self {
        Self {
            output_sample_rate_hz,
            filter_taps: 127,
            max_output_frames,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DsdPcmError {
    UnsupportedCompression,
    InvalidOutputRate,
    NonIntegerDecimation,
    InvalidFilterLength,
    EmptyPayload,
    OutputLimitExceeded { requested: usize, maximum: usize },
    SizeOverflow,
    InvalidContainerLayout,
}

impl fmt::Display for DsdPcmError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedCompression => {
                write!(f, "DST must be decoded before DSD-to-PCM conversion")
            }
            Self::InvalidOutputRate => write!(f, "invalid DSD-to-PCM output sample rate"),
            Self::NonIntegerDecimation => {
                write!(f, "DSD and PCM rates must have an integer decimation ratio")
            }
            Self::InvalidFilterLength => write!(
                f,
                "DSD FIR filter length must be odd and between 31 and 1023"
            ),
            Self::EmptyPayload => write!(f, "DSD payload is empty"),
            Self::OutputLimitExceeded { requested, maximum } => {
                write!(
                    f,
                    "DSD conversion requests {requested} frames; configured maximum is {maximum}"
                )
            }
            Self::SizeOverflow => write!(f, "DSD conversion size overflow"),
            Self::InvalidContainerLayout => {
                write!(f, "DSD container payload layout is invalid")
            }
        }
    }
}

impl std::error::Error for DsdPcmError {}

#[derive(Debug, Clone, PartialEq)]
pub struct DsdPcmBuffer {
    pub sample_rate_hz: u32,
    pub channels: u16,
    /// Interleaved normalized f32 PCM, channel order preserved.
    pub samples: Vec<f32>,
}

impl DsdPcmBuffer {
    pub fn frames(&self) -> usize {
        self.samples.len() / usize::from(self.channels)
    }
}

/// Convert uncompressed DSD to interleaved float PCM using a windowed-sinc FIR.
///
/// The FIR is linear phase and normalized for unity DC gain. Samples outside
/// the source bounds are zero-padded. This function allocates only after
/// validating the configured output-frame ceiling.
pub fn convert(
    source: &DsdContainer<'_>,
    config: DsdPcmConfig,
) -> Result<DsdPcmBuffer, DsdPcmError> {
    if source.info.compression != DsdCompression::Dsd {
        return Err(DsdPcmError::UnsupportedCompression);
    }
    if source.data.is_empty() {
        return Err(DsdPcmError::EmptyPayload);
    }
    if config.output_sample_rate_hz == 0
        || !(8_000..=384_000).contains(&config.output_sample_rate_hz)
    {
        return Err(DsdPcmError::InvalidOutputRate);
    }
    if config.filter_taps < 31 || config.filter_taps > 1023 || config.filter_taps % 2 == 0 {
        return Err(DsdPcmError::InvalidFilterLength);
    }
    if source.info.sample_rate_hz % config.output_sample_rate_hz != 0 {
        return Err(DsdPcmError::NonIntegerDecimation);
    }
    let decimation = source.info.sample_rate_hz / config.output_sample_rate_hz;
    if decimation == 0 {
        return Err(DsdPcmError::InvalidOutputRate);
    }
    let source_frames = source
        .info
        .sample_count_per_channel
        .ok_or(DsdPcmError::InvalidContainerLayout)?;
    let output_frames_u64 = source_frames / u64::from(decimation);
    let output_frames =
        usize::try_from(output_frames_u64).map_err(|_| DsdPcmError::SizeOverflow)?;
    if output_frames > config.max_output_frames {
        return Err(DsdPcmError::OutputLimitExceeded {
            requested: output_frames,
            maximum: config.max_output_frames,
        });
    }
    let channels = usize::from(source.info.channels);
    let sample_count = output_frames
        .checked_mul(channels)
        .ok_or(DsdPcmError::SizeOverflow)?;
    let coefficients = design_lowpass(config.filter_taps, decimation as usize);
    let mut samples = vec![0.0f32; sample_count];
    let half = (config.filter_taps / 2) as i64;

    for frame in 0..output_frames {
        let center = (frame as u64)
            .checked_mul(u64::from(decimation))
            .ok_or(DsdPcmError::SizeOverflow)?;
        for channel in 0..channels {
            let mut value = 0.0f64;
            for (tap, coefficient) in coefficients.iter().enumerate() {
                let source_index = center as i64 + tap as i64 - half;
                if source_index >= 0 && (source_index as u64) < source_frames {
                    let bit = read_dsd_bit(source, source_index as u64, channel)?;
                    value += if bit { *coefficient } else { -*coefficient };
                }
            }
            samples[frame * channels + channel] = value as f32;
        }
    }

    Ok(DsdPcmBuffer {
        sample_rate_hz: config.output_sample_rate_hz,
        channels: source.info.channels,
        samples,
    })
}


/// Convert already-decoded, channel-interleaved MSB-first DSD to float PCM.
///
/// This is the second stage for DST sources: call `dst_decode::decode` first,
/// then pass its output here. The PCM frame ceiling is checked before output
/// allocation.
pub fn convert_decoded(
    source: &DecodedDsdBuffer,
    config: DsdPcmConfig,
) -> Result<DsdPcmBuffer, DsdPcmError> {
    if source.channels == 0 || source.data.is_empty() {
        return Err(DsdPcmError::EmptyPayload);
    }
    let channels = usize::from(source.channels);
    if source.data.len() % channels != 0 {
        return Err(DsdPcmError::InvalidContainerLayout);
    }
    if config.output_sample_rate_hz == 0
        || !(8_000..=384_000).contains(&config.output_sample_rate_hz)
    {
        return Err(DsdPcmError::InvalidOutputRate);
    }
    if config.filter_taps < 31 || config.filter_taps > 1023 || config.filter_taps % 2 == 0 {
        return Err(DsdPcmError::InvalidFilterLength);
    }
    if source.sample_rate_hz % config.output_sample_rate_hz != 0 {
        return Err(DsdPcmError::NonIntegerDecimation);
    }
    let decimation = source.sample_rate_hz / config.output_sample_rate_hz;
    if decimation == 0 {
        return Err(DsdPcmError::InvalidOutputRate);
    }
    let source_frames = u64::try_from(source.samples_per_channel())
        .map_err(|_| DsdPcmError::SizeOverflow)?;
    let output_frames = usize::try_from(source_frames / u64::from(decimation))
        .map_err(|_| DsdPcmError::SizeOverflow)?;
    if output_frames > config.max_output_frames {
        return Err(DsdPcmError::OutputLimitExceeded {
            requested: output_frames,
            maximum: config.max_output_frames,
        });
    }
    let sample_count = output_frames
        .checked_mul(channels)
        .ok_or(DsdPcmError::SizeOverflow)?;
    let coefficients = design_lowpass(config.filter_taps, decimation as usize);
    let mut samples = vec![0.0f32; sample_count];
    let half = (config.filter_taps / 2) as i64;

    for frame in 0..output_frames {
        let center = (frame as u64)
            .checked_mul(u64::from(decimation))
            .ok_or(DsdPcmError::SizeOverflow)?;
        for channel in 0..channels {
            let mut value = 0.0f64;
            for (tap, coefficient) in coefficients.iter().enumerate() {
                let source_index = center as i64 + tap as i64 - half;
                if source_index >= 0 && (source_index as u64) < source_frames {
                    let bit = read_interleaved_dsd_bit(
                        &source.data,
                        source_index as u64,
                        channels,
                        channel,
                    )?;
                    value += if bit { *coefficient } else { -*coefficient };
                }
            }
            samples[frame * channels + channel] = value as f32;
        }
    }

    Ok(DsdPcmBuffer {
        sample_rate_hz: config.output_sample_rate_hz,
        channels: source.channels,
        samples,
    })
}

fn read_interleaved_dsd_bit(
    data: &[u8],
    sample_index: u64,
    channels: usize,
    channel: usize,
) -> Result<bool, DsdPcmError> {
    let byte_index = usize::try_from(sample_index / 8)
        .map_err(|_| DsdPcmError::SizeOverflow)?
        .checked_mul(channels)
        .and_then(|value| value.checked_add(channel))
        .ok_or(DsdPcmError::SizeOverflow)?;
    let byte = *data
        .get(byte_index)
        .ok_or(DsdPcmError::InvalidContainerLayout)?;
    let shift = 7 - (sample_index % 8) as u8;
    Ok(byte & (1 << shift) != 0)
}

fn read_dsd_bit(
    source: &DsdContainer<'_>,
    sample_index: u64,
    channel: usize,
) -> Result<bool, DsdPcmError> {
    let channels = usize::from(source.info.channels);
    let (byte_index, bit_in_byte) = match source.info.kind {
        DsdContainerKind::Dsf => {
            let block_size = usize::try_from(
                source
                    .info
                    .block_size_per_channel
                    .ok_or(DsdPcmError::InvalidContainerLayout)?,
            )
            .map_err(|_| DsdPcmError::SizeOverflow)?;
            let samples_per_block = (block_size as u64)
                .checked_mul(8)
                .ok_or(DsdPcmError::SizeOverflow)?;
            let block = usize::try_from(sample_index / samples_per_block)
                .map_err(|_| DsdPcmError::SizeOverflow)?;
            let within_block = sample_index % samples_per_block;
            let byte_in_block =
                usize::try_from(within_block / 8).map_err(|_| DsdPcmError::SizeOverflow)?;
            let byte_index = block
                .checked_mul(channels)
                .and_then(|v| v.checked_mul(block_size))
                .and_then(|v| v.checked_add(channel.checked_mul(block_size)?))
                .and_then(|v| v.checked_add(byte_in_block))
                .ok_or(DsdPcmError::SizeOverflow)?;
            (byte_index, (sample_index % 8) as u8)
        }
        DsdContainerKind::Dsdiff => {
            let byte_index = usize::try_from(sample_index / 8)
                .map_err(|_| DsdPcmError::SizeOverflow)?
                .checked_mul(channels)
                .and_then(|v| v.checked_add(channel))
                .ok_or(DsdPcmError::SizeOverflow)?;
            (byte_index, (sample_index % 8) as u8)
        }
    };
    let byte = *source
        .data
        .get(byte_index)
        .ok_or(DsdPcmError::InvalidContainerLayout)?;
    let shift = match source.info.bit_order {
        DsdBitOrder::LeastSignificantBitFirst => bit_in_byte,
        DsdBitOrder::MostSignificantBitFirst => 7 - bit_in_byte,
    };
    Ok(byte & (1 << shift) != 0)
}

fn design_lowpass(taps: usize, decimation: usize) -> Vec<f64> {
    let center = (taps - 1) as f64 / 2.0;
    let cutoff = 0.45 / decimation as f64;
    let mut coefficients = Vec::with_capacity(taps);
    for index in 0..taps {
        let offset = index as f64 - center;
        let ideal = if offset == 0.0 {
            2.0 * cutoff
        } else {
            (2.0 * cutoff * std::f64::consts::PI * offset).sin() / (std::f64::consts::PI * offset)
        };
        let phase = 2.0 * std::f64::consts::PI * index as f64 / (taps - 1) as f64;
        let window = 0.42 - 0.5 * phase.cos() + 0.08 * (2.0 * phase).cos();
        coefficients.push(ideal * window);
    }
    let sum: f64 = coefficients.iter().sum();
    for coefficient in &mut coefficients {
        *coefficient /= sum;
    }
    coefficients
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsd_container::{DsdBitOrder, DsdContainerInfo};

    fn dsdiff<'a>(data: &'a [u8], samples: u64) -> DsdContainer<'a> {
        DsdContainer {
            info: DsdContainerInfo {
                kind: DsdContainerKind::Dsdiff,
                compression: DsdCompression::Dsd,
                sample_rate_hz: 2_822_400,
                channels: 2,
                sample_count_per_channel: Some(samples),
                bit_order: DsdBitOrder::MostSignificantBitFirst,
                block_size_per_channel: None,
                data_offset: 0,
                data_len: data.len(),
            },
            data,
            dst_frames: Vec::new(),
            dst_frame_rate: None,
        }
    }

    #[test]
    fn converts_dsd_to_interleaved_float_pcm_with_expected_frame_count() {
        let data = [0xff; 128];
        let result = convert(&dsdiff(&data, 512), DsdPcmConfig::new(44_100, 16)).unwrap();
        assert_eq!(result.sample_rate_hz, 44_100);
        assert_eq!(result.channels, 2);
        assert_eq!(result.frames(), 8);
        assert_eq!(result.samples.len(), 16);
        assert!(result
            .samples
            .iter()
            .all(|sample| *sample > 0.0 && *sample <= 1.0));
    }

    #[test]
    fn rejects_dst_and_output_allocation_over_limit() {
        let data = [0xff; 128];
        let mut source = dsdiff(&data, 512);
        source.info.compression = DsdCompression::Dst;
        assert_eq!(
            convert(&source, DsdPcmConfig::new(44_100, 16)),
            Err(DsdPcmError::UnsupportedCompression)
        );
        source.info.compression = DsdCompression::Dsd;
        assert!(matches!(
            convert(&source, DsdPcmConfig::new(44_100, 1)),
            Err(DsdPcmError::OutputLimitExceeded { .. })
        ));
    }

    #[test]
    fn converts_decoded_dst_payload_to_interleaved_float_pcm() {
        let source = DecodedDsdBuffer {
            sample_rate_hz: 2_822_400,
            channels: 2,
            data: vec![0xff; 9_408],
        };
        let result = convert_decoded(&source, DsdPcmConfig::new(44_100, 600)).unwrap();
        assert_eq!(result.sample_rate_hz, 44_100);
        assert_eq!(result.channels, 2);
        assert_eq!(result.frames(), 588);
        assert!(result.samples.iter().all(|sample| *sample > 0.0));
    }

    #[test]
    fn rejects_decoded_dst_output_over_configured_frame_limit() {
        let source = DecodedDsdBuffer {
            sample_rate_hz: 2_822_400,
            channels: 2,
            data: vec![0xff; 9_408],
        };
        assert!(matches!(
            convert_decoded(&source, DsdPcmConfig::new(44_100, 587)),
            Err(DsdPcmError::OutputLimitExceeded {
                requested: 588,
                maximum: 587
            })
        ));
    }

    #[test]
    fn rejects_invalid_decoded_dsd_channel_layout() {
        let source = DecodedDsdBuffer {
            sample_rate_hz: 2_822_400,
            channels: 2,
            data: vec![0xff; 9_407],
        };
        assert_eq!(
            convert_decoded(&source, DsdPcmConfig::new(44_100, 600)),
            Err(DsdPcmError::InvalidContainerLayout)
        );
    }

    #[test]
    fn rejects_non_integer_rate_conversion() {
        let data = [0xff; 128];
        assert_eq!(
            convert(&dsdiff(&data, 512), DsdPcmConfig::new(48_000, 16)),
            Err(DsdPcmError::NonIntegerDecimation)
        );
    }
}
