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
    InvalidStreamConfiguration,
    InputChunkTooLarge { requested: usize, maximum: usize },
    StreamFinalized,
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
            Self::InvalidStreamConfiguration => write!(f, "invalid DSD streaming configuration"),
            Self::InputChunkTooLarge { requested, maximum } => write!(
                f,
                "DSD input chunk is {requested} bytes; configured maximum is {maximum}"
            ),
            Self::StreamFinalized => write!(f, "DSD PCM stream has already been finalized"),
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
    let source_frames =
        u64::try_from(source.samples_per_channel()).map_err(|_| DsdPcmError::SizeOverflow)?;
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

/// Stateful, bounded DSD-to-PCM FIR converter for chunked decoded DSD input.
///
/// The fixed-size history ring preserves FIR state across calls. Output is
/// delayed by half the FIR length; `flush` supplies the zero-padded tail so
/// concatenated streaming output matches `convert_decoded`.
pub struct DsdPcmStream {
    sample_rate_hz: u32,
    output_sample_rate_hz: u32,
    channels: usize,
    decimation: usize,
    coefficients: Vec<f64>,
    history: Vec<f64>,
    ring_position: usize,
    input_bits: u64,
    next_output_center: u64,
    output_frames: usize,
    max_input_chunk_bytes: usize,
    max_output_frames: usize,
    finalized: bool,
}

impl DsdPcmStream {
    pub fn new(
        sample_rate_hz: u32,
        channels: u16,
        config: DsdPcmConfig,
        max_input_chunk_bytes: usize,
    ) -> Result<Self, DsdPcmError> {
        if channels == 0 || max_input_chunk_bytes == 0 {
            return Err(DsdPcmError::InvalidStreamConfiguration);
        }
        if config.output_sample_rate_hz == 0
            || !(8_000..=384_000).contains(&config.output_sample_rate_hz)
        {
            return Err(DsdPcmError::InvalidOutputRate);
        }
        if sample_rate_hz % config.output_sample_rate_hz != 0 {
            return Err(DsdPcmError::NonIntegerDecimation);
        }
        if config.filter_taps < 31 || config.filter_taps > 1023 || config.filter_taps % 2 == 0 {
            return Err(DsdPcmError::InvalidFilterLength);
        }
        let decimation = usize::try_from(sample_rate_hz / config.output_sample_rate_hz)
            .map_err(|_| DsdPcmError::SizeOverflow)?;
        if decimation == 0 {
            return Err(DsdPcmError::InvalidOutputRate);
        }
        let history_len = config
            .filter_taps
            .checked_mul(usize::from(channels))
            .ok_or(DsdPcmError::SizeOverflow)?;
        Ok(Self {
            sample_rate_hz,
            output_sample_rate_hz: config.output_sample_rate_hz,
            channels: usize::from(channels),
            decimation,
            coefficients: design_lowpass(config.filter_taps, decimation),
            history: vec![0.0; history_len],
            ring_position: 0,
            input_bits: 0,
            next_output_center: 0,
            output_frames: 0,
            max_input_chunk_bytes,
            max_output_frames: config.max_output_frames,
            finalized: false,
        })
    }

    pub const fn input_sample_rate_hz(&self) -> u32 {
        self.sample_rate_hz
    }

    pub const fn output_sample_rate_hz(&self) -> u32 {
        self.output_sample_rate_hz
    }

    pub const fn channels(&self) -> usize {
        self.channels
    }

    /// Consume one channel-interleaved, MSB-first DSD chunk.
    /// Chunk boundaries may occur at any complete per-channel byte boundary.
    pub fn process_chunk(&mut self, data: &[u8]) -> Result<Vec<f32>, DsdPcmError> {
        self.process_chunk_with_valid_bits(data, 8)
    }

    /// Consume channel-interleaved DSD where the final byte per channel may
    /// contain fewer than eight valid sample bits (as in a padded DSF block).
    pub fn process_chunk_with_valid_bits(
        &mut self,
        data: &[u8],
        valid_bits_last_byte: u8,
    ) -> Result<Vec<f32>, DsdPcmError> {
        if self.finalized {
            return Err(DsdPcmError::StreamFinalized);
        }
        if !(1..=8).contains(&valid_bits_last_byte) {
            return Err(DsdPcmError::InvalidStreamConfiguration);
        }
        if data.len() > self.max_input_chunk_bytes {
            return Err(DsdPcmError::InputChunkTooLarge {
                requested: data.len(),
                maximum: self.max_input_chunk_bytes,
            });
        }
        if data.len() % self.channels != 0 {
            return Err(DsdPcmError::InvalidContainerLayout);
        }

        let byte_frames = data.len() / self.channels;
        let bit_frames = if byte_frames == 0 {
            0
        } else {
            u64::try_from(byte_frames - 1)
                .map_err(|_| DsdPcmError::SizeOverflow)?
                .checked_mul(8)
                .and_then(|bits| bits.checked_add(u64::from(valid_bits_last_byte)))
                .ok_or(DsdPcmError::SizeOverflow)?
        };
        let end_bit = self
            .input_bits
            .checked_add(bit_frames)
            .ok_or(DsdPcmError::SizeOverflow)?;
        let half = (self.coefficients.len() / 2) as u64;
        let predicted = if end_bit > self.next_output_center.saturating_add(half) {
            1 + (end_bit - 1 - half - self.next_output_center) / self.decimation as u64
        } else {
            0
        };
        let predicted = usize::try_from(predicted).map_err(|_| DsdPcmError::SizeOverflow)?;
        let requested_total = self
            .output_frames
            .checked_add(predicted)
            .ok_or(DsdPcmError::SizeOverflow)?;
        if requested_total > self.max_output_frames {
            return Err(DsdPcmError::OutputLimitExceeded {
                requested: requested_total,
                maximum: self.max_output_frames,
            });
        }
        let capacity = predicted
            .checked_mul(self.channels)
            .ok_or(DsdPcmError::SizeOverflow)?;
        let mut output = Vec::with_capacity(capacity);

        for (frame_index, byte_frame) in data.chunks_exact(self.channels).enumerate() {
            let valid_bits = if frame_index + 1 == byte_frames {
                valid_bits_last_byte
            } else {
                8
            };
            for bit in 0..valid_bits {
                for (channel, byte) in byte_frame.iter().enumerate() {
                    let value = if byte & (1 << (7 - bit)) != 0 {
                        1.0
                    } else {
                        -1.0
                    };
                    self.history[self.ring_position * self.channels + channel] = value;
                }
                self.emit_if_due(&mut output);
                self.ring_position = (self.ring_position + 1) % self.coefficients.len();
                self.input_bits += 1;
            }
        }
        self.output_frames += predicted;
        Ok(output)
    }

    /// Emit the FIR tail using zero-padding. May be called only once.
    pub fn flush(&mut self) -> Result<Vec<f32>, DsdPcmError> {
        if self.finalized {
            return Err(DsdPcmError::StreamFinalized);
        }
        let total_frames = usize::try_from(self.input_bits / self.decimation as u64)
            .map_err(|_| DsdPcmError::SizeOverflow)?;
        let remaining = total_frames.saturating_sub(self.output_frames);
        let requested_total = self
            .output_frames
            .checked_add(remaining)
            .ok_or(DsdPcmError::SizeOverflow)?;
        if requested_total > self.max_output_frames {
            return Err(DsdPcmError::OutputLimitExceeded {
                requested: requested_total,
                maximum: self.max_output_frames,
            });
        }
        let mut output = Vec::with_capacity(
            remaining
                .checked_mul(self.channels)
                .ok_or(DsdPcmError::SizeOverflow)?,
        );
        let half = self.coefficients.len() / 2;
        for _ in 0..half {
            for channel in 0..self.channels {
                self.history[self.ring_position * self.channels + channel] = 0.0;
            }
            self.emit_if_due(&mut output);
            self.ring_position = (self.ring_position + 1) % self.coefficients.len();
            self.input_bits += 1;
        }
        self.output_frames += remaining;
        self.finalized = true;
        Ok(output)
    }

    fn emit_if_due(&mut self, output: &mut Vec<f32>) {
        let half = (self.coefficients.len() / 2) as u64;
        let current = self.input_bits;
        if current < half || current - half != self.next_output_center {
            return;
        }
        for channel in 0..self.channels {
            let mut value = 0.0;
            for (tap, coefficient) in self.coefficients.iter().enumerate() {
                let age = self.coefficients.len() - 1 - tap;
                let index = current.saturating_sub(age as u64);
                let sample = if current < age as u64 {
                    0.0
                } else {
                    self.history[((index % self.coefficients.len() as u64) as usize)
                        * self.channels
                        + channel]
                };
                value += sample * coefficient;
            }
            output.push(value as f32);
        }
        self.next_output_center += self.decimation as u64;
    }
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
    #[test]
    fn streaming_matches_offline_conversion_across_irregular_chunk_boundaries() {
        let source = DecodedDsdBuffer {
            sample_rate_hz: 2_822_400,
            channels: 2,
            data: (0..4096)
                .map(|index| (index as u8).wrapping_mul(37))
                .collect(),
        };
        let config = DsdPcmConfig {
            filter_taps: 63,
            ..DsdPcmConfig::new(44_100, 600)
        };
        let expected = convert_decoded(&source, config).unwrap();
        let mut stream =
            DsdPcmStream::new(source.sample_rate_hz, source.channels, config, 512).unwrap();
        let mut actual = Vec::new();
        let mut offset = 0;
        for size in [14, 62, 126, 254, 510, 318, 512, 512, 512, 512, 512, 262] {
            if offset == source.data.len() {
                break;
            }
            let end = (offset + size).min(source.data.len());
            actual.extend(stream.process_chunk(&source.data[offset..end]).unwrap());
            offset = end;
        }
        if offset < source.data.len() {
            actual.extend(stream.process_chunk(&source.data[offset..]).unwrap());
        }
        actual.extend(stream.flush().unwrap());
        assert_eq!(actual.len(), expected.samples.len());
        for (actual, expected) in actual.iter().zip(expected.samples.iter()) {
            assert!((actual - expected).abs() < 1e-6, "{actual} != {expected}");
        }
    }

    #[test]
    fn streaming_rejects_oversized_or_misaligned_chunks_without_consuming_them() {
        let config = DsdPcmConfig {
            filter_taps: 31,
            ..DsdPcmConfig::new(44_100, 100)
        };
        let mut stream = DsdPcmStream::new(2_822_400, 2, config, 8).unwrap();
        assert!(matches!(
            stream.process_chunk(&[0xff; 10]),
            Err(DsdPcmError::InputChunkTooLarge { .. })
        ));
        assert_eq!(
            stream.process_chunk(&[0xff]),
            Err(DsdPcmError::InvalidContainerLayout)
        );
        assert!(stream.process_chunk(&[0xff; 8]).is_ok());
    }

    #[test]
    fn streaming_flush_is_final_and_output_is_bounded() {
        let config = DsdPcmConfig {
            filter_taps: 31,
            ..DsdPcmConfig::new(44_100, 2)
        };
        let mut stream = DsdPcmStream::new(2_822_400, 2, config, 64).unwrap();
        let first = stream.process_chunk(&[0xff; 16]).unwrap();
        let tail = stream.flush().unwrap();
        assert_eq!(first.len() + tail.len(), 2);
        assert_eq!(
            stream.process_chunk(&[0xff; 2]),
            Err(DsdPcmError::StreamFinalized)
        );
        assert_eq!(stream.flush(), Err(DsdPcmError::StreamFinalized));
    }
}
