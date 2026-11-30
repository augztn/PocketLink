//! Precomputed polyphase windowed-sinc resampler for interleaved f32 PCM.
//!
//! The block API uses caller-owned input/output buffers and allocates only
//! while constructing the coefficient table. It applies a low-pass cutoff
//! before downsampling to suppress aliasing. This is a block primitive; a
//! streaming adapter must provide bounded look-ahead and session cancellation
//! before it is used in live playback.

use std::f64::consts::PI;
use std::fmt;

const MIN_TAPS: usize = 8;
const MAX_TAPS: usize = 128;
const MIN_PHASES: usize = 64;
const MAX_PHASES: usize = 4096;
const MIN_RATE_HZ: u32 = 8_000;
const MAX_RATE_HZ: u32 = 384_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ResamplerConfig {
    /// Even FIR length. More taps improve stop-band rejection at higher cost.
    pub taps: usize,
    /// Fractional-delay coefficient table resolution.
    pub phases: usize,
}

impl Default for ResamplerConfig {
    fn default() -> Self {
        Self {
            taps: 64,
            phases: 1024,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ResamplerError {
    UnsupportedSampleRate(u32),
    InvalidChannelCount,
    InvalidTapCount(usize),
    InvalidPhaseCount(usize),
    InvalidChunkCapacity(usize),
    InputChunkTooLarge {
        frames: usize,
        maximum: usize,
    },
    StreamBufferCapacityExceeded,
    AlreadyFinished,
    PartialInterleavedFrame {
        samples: usize,
        channels: usize,
    },
    OutputBufferTooSmall {
        required_samples: usize,
        actual_samples: usize,
    },
    SizeOverflow,
}

impl fmt::Display for ResamplerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedSampleRate(rate) => {
                write!(f, "unsupported resampler sample rate: {rate} Hz")
            }
            Self::InvalidChannelCount => write!(f, "resampler channel count must be non-zero"),
            Self::InvalidTapCount(taps) => write!(
                f,
                "resampler tap count must be even and in {MIN_TAPS}..={MAX_TAPS}; got {taps}"
            ),
            Self::InvalidPhaseCount(phases) => write!(
                f,
                "resampler phase count must be in {MIN_PHASES}..={MAX_PHASES}; got {phases}"
            ),
            Self::InvalidChunkCapacity(frames) => write!(
                f,
                "streaming resampler chunk capacity must be in 1..=65536 frames; got {frames}"
            ),
            Self::InputChunkTooLarge { frames, maximum } => write!(
                f,
                "streaming resampler received {frames} frames; maximum chunk is {maximum}"
            ),
            Self::StreamBufferCapacityExceeded => {
                write!(f, "streaming resampler bounded buffer capacity exceeded")
            }
            Self::AlreadyFinished => write!(f, "streaming resampler has already been finalized"),
            Self::PartialInterleavedFrame { samples, channels } => write!(
                f,
                "{samples} samples are not aligned to {channels}-channel frames"
            ),
            Self::OutputBufferTooSmall {
                required_samples,
                actual_samples,
            } => write!(
                f,
                "resampler output needs {required_samples} samples; buffer has {actual_samples}"
            ),
            Self::SizeOverflow => write!(f, "resampler frame or buffer size overflow"),
        }
    }
}

impl std::error::Error for ResamplerError {}

/// High-quality, table-driven sample-rate converter.
/// The coefficient table is built once; processing does not allocate.
pub struct PolyphaseSincResampler {
    input_rate_hz: u32,
    output_rate_hz: u32,
    channels: usize,
    taps: usize,
    phases: usize,
    coefficients: Vec<f32>,
}

impl PolyphaseSincResampler {
    pub fn new(
        input_rate_hz: u32,
        output_rate_hz: u32,
        channels: usize,
        config: ResamplerConfig,
    ) -> Result<Self, ResamplerError> {
        if !(MIN_RATE_HZ..=MAX_RATE_HZ).contains(&input_rate_hz) {
            return Err(ResamplerError::UnsupportedSampleRate(input_rate_hz));
        }
        if !(MIN_RATE_HZ..=MAX_RATE_HZ).contains(&output_rate_hz) {
            return Err(ResamplerError::UnsupportedSampleRate(output_rate_hz));
        }
        if channels == 0 {
            return Err(ResamplerError::InvalidChannelCount);
        }
        if !(MIN_TAPS..=MAX_TAPS).contains(&config.taps) || config.taps % 2 != 0 {
            return Err(ResamplerError::InvalidTapCount(config.taps));
        }
        if !(MIN_PHASES..=MAX_PHASES).contains(&config.phases) {
            return Err(ResamplerError::InvalidPhaseCount(config.phases));
        }

        let coefficient_count = config
            .taps
            .checked_mul(config.phases)
            .ok_or(ResamplerError::SizeOverflow)?;
        let mut coefficients = vec![0.0f32; coefficient_count];
        let cutoff = (output_rate_hz as f64 / input_rate_hz as f64).min(1.0) * 0.94;
        let half = config.taps / 2;

        for phase in 0..config.phases {
            let fraction = phase as f64 / config.phases as f64;
            let mut sum = 0.0f64;
            for tap in 0..config.taps {
                let offset = tap as f64 - (half as f64 - 1.0) - fraction;
                let scaled = cutoff * offset;
                let sinc = if scaled.abs() < 1.0e-12 {
                    cutoff
                } else {
                    (PI * scaled).sin() / (PI * offset)
                };
                let position = tap as f64 / (config.taps - 1) as f64;
                let window =
                    0.42 - 0.5 * (2.0 * PI * position).cos() + 0.08 * (4.0 * PI * position).cos();
                let coefficient = sinc * window;
                coefficients[phase * config.taps + tap] = coefficient as f32;
                sum += coefficient;
            }
            if sum.abs() < 1.0e-15 {
                return Err(ResamplerError::SizeOverflow);
            }
            for tap in 0..config.taps {
                let index = phase * config.taps + tap;
                coefficients[index] = (coefficients[index] as f64 / sum) as f32;
            }
        }

        Ok(Self {
            input_rate_hz,
            output_rate_hz,
            channels,
            taps: config.taps,
            phases: config.phases,
            coefficients,
        })
    }

    pub const fn input_rate_hz(&self) -> u32 {
        self.input_rate_hz
    }
    pub const fn output_rate_hz(&self) -> u32 {
        self.output_rate_hz
    }
    pub const fn channels(&self) -> usize {
        self.channels
    }
    pub const fn taps(&self) -> usize {
        self.taps
    }
    pub const fn phases(&self) -> usize {
        self.phases
    }

    /// Symmetric FIR look-ahead required at a block boundary, in input frames.
    pub const fn lookahead_frames(&self) -> usize {
        self.taps / 2
    }

    /// Look-ahead duration in nanoseconds; not hardware output latency.
    pub fn lookahead_nanos(&self) -> u128 {
        (self.lookahead_frames() as u128 * 1_000_000_000u128) / self.input_rate_hz as u128
    }

    /// Output frames representing the input duration, rounded to nearest frame.
    pub fn output_frames_for(&self, input_frames: usize) -> Result<usize, ResamplerError> {
        let scaled = (input_frames as u128)
            .checked_mul(self.output_rate_hz as u128)
            .ok_or(ResamplerError::SizeOverflow)?;
        let rounded = scaled
            .checked_add((self.input_rate_hz / 2) as u128)
            .ok_or(ResamplerError::SizeOverflow)?
            / self.input_rate_hz as u128;
        usize::try_from(rounded).map_err(|_| ResamplerError::SizeOverflow)
    }

    /// Resample one complete interleaved f32 block into caller-owned storage.
    /// Samples beyond block edges are excluded and each edge kernel is
    /// renormalized over available input samples, preserving DC at the edges.
    /// The unused tail of a larger output slice is left untouched.
    pub fn process_interleaved(
        &self,
        input: &[f32],
        output: &mut [f32],
    ) -> Result<usize, ResamplerError> {
        if input.len() % self.channels != 0 {
            return Err(ResamplerError::PartialInterleavedFrame {
                samples: input.len(),
                channels: self.channels,
            });
        }
        let input_frames = input.len() / self.channels;
        let output_frames = self.output_frames_for(input_frames)?;
        let required_samples = output_frames
            .checked_mul(self.channels)
            .ok_or(ResamplerError::SizeOverflow)?;
        if output.len() < required_samples {
            return Err(ResamplerError::OutputBufferTooSmall {
                required_samples,
                actual_samples: output.len(),
            });
        }
        if input_frames == 0 {
            return Ok(0);
        }

        // Identity-rate processing is not resampling. Bypass the FIR entirely
        // so RAW/equal-rate paths preserve every Float32 sample bit-for-bit.
        if self.input_rate_hz == self.output_rate_hz {
            output[..required_samples].copy_from_slice(input);
            return Ok(input_frames);
        }

        let half = self.taps / 2;
        for output_frame in 0..output_frames {
            let phase_numerator = (output_frame as u128)
                .checked_mul(self.input_rate_hz as u128)
                .ok_or(ResamplerError::SizeOverflow)?;
            let center = (phase_numerator / self.output_rate_hz as u128) as i128;
            let remainder = phase_numerator % self.output_rate_hz as u128;
            let phase = ((remainder * self.phases as u128) / self.output_rate_hz as u128) as usize;
            let coefficients = &self.coefficients[phase * self.taps..(phase + 1) * self.taps];
            let first_input = center - (half as i128 - 1);

            let mut edge_weight = 0.0f64;
            for (tap, coefficient) in coefficients.iter().enumerate() {
                let frame = first_input + tap as i128;
                if frame >= 0 && frame < input_frames as i128 {
                    edge_weight += *coefficient as f64;
                }
            }

            for channel in 0..self.channels {
                let mut value = 0.0f64;
                for (tap, coefficient) in coefficients.iter().enumerate() {
                    let frame = first_input + tap as i128;
                    if frame >= 0 && frame < input_frames as i128 {
                        value += input[frame as usize * self.channels + channel] as f64
                            * *coefficient as f64;
                    }
                }
                output[output_frame * self.channels + channel] = if edge_weight.abs() > 1.0e-12 {
                    (value / edge_weight) as f32
                } else {
                    0.0
                };
            }
        }
        Ok(output_frames)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_dc_across_rate_conversion_and_block_edges() {
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let input = vec![0.25f32; 441 * 2];
        let mut output = vec![0.0f32; 480 * 2];
        assert_eq!(
            resampler.process_interleaved(&input, &mut output).unwrap(),
            480
        );
        assert!(output.iter().all(|sample| (*sample - 0.25).abs() < 1.0e-5));
        assert_eq!(resampler.lookahead_frames(), 32);
        assert!(resampler.lookahead_nanos() > 0);
    }

    #[test]
    fn downsampling_applies_anti_alias_filter() {
        let resampler =
            PolyphaseSincResampler::new(48_000, 24_000, 1, ResamplerConfig::default()).unwrap();
        let input: Vec<f32> = (0..4_800)
            .map(|frame| (2.0 * PI * 18_000.0 * frame as f64 / 48_000.0).sin() as f32)
            .collect();
        let mut output = vec![0.0f32; 2_400];
        resampler.process_interleaved(&input, &mut output).unwrap();
        let rms = (output
            .iter()
            .map(|sample| (*sample as f64).powi(2))
            .sum::<f64>()
            / output.len() as f64)
            .sqrt();
        assert!(rms < 0.03, "aliased RMS was {rms}");
    }

    #[test]
    fn preserves_a_passband_sine_during_downsampling() {
        let resampler =
            PolyphaseSincResampler::new(48_000, 24_000, 1, ResamplerConfig::default()).unwrap();
        let input: Vec<f32> = (0..4_800)
            .map(|frame| (2.0 * PI * 1_000.0 * frame as f64 / 48_000.0).sin() as f32)
            .collect();
        let mut output = vec![0.0f32; 2_400];
        resampler.process_interleaved(&input, &mut output).unwrap();
        let rms = (output
            .iter()
            .map(|sample| (*sample as f64).powi(2))
            .sum::<f64>()
            / output.len() as f64)
            .sqrt();
        assert!((rms - 0.707).abs() < 0.025, "passband RMS was {rms}");
    }

    #[test]
    fn keeps_stereo_channels_independent() {
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let input: Vec<f32> = (0..441).flat_map(|_| [0.4f32, -0.2f32]).collect();
        let mut output = vec![0.0f32; 480 * 2];
        resampler.process_interleaved(&input, &mut output).unwrap();
        assert!(output
            .chunks_exact(2)
            .all(|frame| { (frame[0] - 0.4).abs() < 1.0e-5 && (frame[1] + 0.2).abs() < 1.0e-5 }));
    }

    #[test]
    fn rejects_invalid_configuration_and_partial_frames() {
        assert!(matches!(
            PolyphaseSincResampler::new(
                44_100,
                48_000,
                2,
                ResamplerConfig {
                    taps: 7,
                    phases: 256
                }
            ),
            Err(ResamplerError::InvalidTapCount(7))
        ));
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        assert!(matches!(
            resampler.process_interleaved(&[0.0; 3], &mut [0.0; 8]),
            Err(ResamplerError::PartialInterleavedFrame { .. })
        ));
    }

    #[test]
    fn checks_output_capacity_before_writing() {
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let input = vec![0.1f32; 441 * 2];
        let mut output = vec![9.0f32; 4];
        assert!(matches!(
            resampler.process_interleaved(&input, &mut output),
            Err(ResamplerError::OutputBufferTooSmall { .. })
        ));
        assert_eq!(output, vec![9.0f32; 4]);
    }

    #[test]
    fn supports_identity_rate_without_changing_samples() {
        let resampler =
            PolyphaseSincResampler::new(96_000, 96_000, 2, ResamplerConfig::default()).unwrap();
        let input = vec![-0.8f32, 0.7, 0.0, 0.1, 0.3, -0.4];
        let mut output = vec![0.0f32; input.len()];
        assert_eq!(
            resampler.process_interleaved(&input, &mut output).unwrap(),
            3
        );
        for (actual, expected) in output.iter().zip(input.iter()) {
            assert!((actual - expected).abs() < 1.0e-5);
        }
    }

    #[test]
    fn reports_exact_duration_mapping_for_common_rates() {
        let up =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let down =
            PolyphaseSincResampler::new(48_000, 44_100, 2, ResamplerConfig::default()).unwrap();
        assert_eq!(up.output_frames_for(441).unwrap(), 480);
        assert_eq!(down.output_frames_for(480).unwrap(), 441);
    }
}

/// Result of one bounded streaming-resampler call.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StreamingResamplerOutput {
    /// Every input frame in the supplied chunk was consumed on success.
    pub consumed_input_frames: usize,
    pub produced_output_frames: usize,
    /// True only after the final call has emitted the complete duration-mapped tail.
    pub finished: bool,
}

/// Stateful streaming adapter around the polyphase FIR.
///
/// The adapter retains only FIR history/look-ahead plus one bounded input
/// chunk. Fractional phase is derived from cumulative frame counters, so
/// arbitrary chunk boundaries do not reset the filter phase. Construct it on
/// a non-real-time worker; process calls use preallocated storage and
/// caller-owned output buffers. The owning session worker checks cancellation
/// between calls.
pub struct StreamingPolyphaseSincResampler {
    resampler: PolyphaseSincResampler,
    max_input_frames: usize,
    max_buffer_frames: usize,
    buffer: Vec<f32>,
    buffer_base_frame: u64,
    total_input_frames: u64,
    next_output_frame: u64,
    finished: bool,
}

impl StreamingPolyphaseSincResampler {
    /// Create a stream adapter with a maximum input chunk of 4096 frames.
    pub fn new(resampler: PolyphaseSincResampler) -> Result<Self, ResamplerError> {
        Self::with_max_input_frames(resampler, 4096)
    }

    /// Create a stream adapter with an explicit, bounded input chunk size.
    pub fn with_max_input_frames(
        resampler: PolyphaseSincResampler,
        max_input_frames: usize,
    ) -> Result<Self, ResamplerError> {
        if !(1..=65_536).contains(&max_input_frames) {
            return Err(ResamplerError::InvalidChunkCapacity(max_input_frames));
        }
        let max_buffer_frames = max_input_frames
            .checked_add(resampler.taps * 2 + 2)
            .ok_or(ResamplerError::SizeOverflow)?;
        let max_buffer_samples = max_buffer_frames
            .checked_mul(resampler.channels)
            .ok_or(ResamplerError::SizeOverflow)?;
        Ok(Self {
            resampler,
            max_input_frames,
            max_buffer_frames,
            buffer: Vec::with_capacity(max_buffer_samples),
            buffer_base_frame: 0,
            total_input_frames: 0,
            next_output_frame: 0,
            finished: false,
        })
    }

    pub const fn max_input_frames(&self) -> usize {
        self.max_input_frames
    }
    pub const fn total_input_frames(&self) -> u64 {
        self.total_input_frames
    }
    pub const fn total_output_frames(&self) -> u64 {
        self.next_output_frame
    }
    pub const fn is_finished(&self) -> bool {
        self.finished
    }

    /// Conservative output-frame capacity needed if this input chunk were
    /// finalized immediately. This includes delayed frames retained for FIR
    /// look-ahead, so callers can preflight output memory before consuming input.
    pub fn output_capacity_for_next_call(
        &self,
        input_frames: usize,
    ) -> Result<usize, ResamplerError> {
        let total = self
            .total_input_frames
            .checked_add(input_frames as u64)
            .ok_or(ResamplerError::SizeOverflow)?;
        let total = usize::try_from(total).map_err(|_| ResamplerError::SizeOverflow)?;
        let target = self.resampler.output_frames_for(total)? as u64;
        usize::try_from(target.saturating_sub(self.next_output_frame))
            .map_err(|_| ResamplerError::SizeOverflow)
    }

    /// Conservative maximum output frames for one legal chunk, including
    /// output held back by the FIR look-ahead from the preceding chunk.
    pub fn max_output_capacity_for_chunk(
        &self,
        input_frames: usize,
    ) -> Result<usize, ResamplerError> {
        if input_frames > self.max_input_frames {
            return Err(ResamplerError::InputChunkTooLarge {
                frames: input_frames,
                maximum: self.max_input_frames,
            });
        }
        let with_history = input_frames
            .checked_add(self.resampler.taps)
            .ok_or(ResamplerError::SizeOverflow)?;
        self.output_capacity_for_next_call(with_history)
    }

    /// Consume one interleaved f32 chunk and produce every output frame with
    /// enough right-hand FIR context. Mark the final chunk with end_of_input,
    /// or call with an empty chunk and true to drain the FIR tail.
    ///
    /// On validation or output-capacity errors, neither input nor state is
    /// consumed. Output beyond produced_output_frames is left untouched.
    pub fn process_interleaved(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        end_of_input: bool,
    ) -> Result<StreamingResamplerOutput, ResamplerError> {
        let channels = self.resampler.channels;
        if input.len() % channels != 0 {
            return Err(ResamplerError::PartialInterleavedFrame {
                samples: input.len(),
                channels,
            });
        }
        if self.finished {
            return Err(ResamplerError::AlreadyFinished);
        }

        let input_frames = input.len() / channels;
        if input_frames > self.max_input_frames {
            return Err(ResamplerError::InputChunkTooLarge {
                frames: input_frames,
                maximum: self.max_input_frames,
            });
        }
        let new_total_input = self
            .total_input_frames
            .checked_add(input_frames as u64)
            .ok_or(ResamplerError::SizeOverflow)?;

        // Equal-rate operation is a true identity path: no FIR, no delay,
        // and exact sample preservation across arbitrary chunk boundaries.
        if self.resampler.input_rate_hz == self.resampler.output_rate_hz {
            if output.len() < input.len() {
                return Err(ResamplerError::OutputBufferTooSmall {
                    required_samples: input.len(),
                    actual_samples: output.len(),
                });
            }
            output[..input.len()].copy_from_slice(input);
            self.total_input_frames = new_total_input;
            self.next_output_frame = self
                .next_output_frame
                .checked_add(input_frames as u64)
                .ok_or(ResamplerError::SizeOverflow)?;
            if end_of_input {
                self.finished = true;
            }
            return Ok(StreamingResamplerOutput {
                consumed_input_frames: input_frames,
                produced_output_frames: input_frames,
                finished: self.finished,
            });
        }

        let buffered_frames = self.buffer.len() / channels;
        let pending_after_append = buffered_frames
            .checked_add(input_frames)
            .ok_or(ResamplerError::SizeOverflow)?;
        if pending_after_append > self.max_buffer_frames {
            return Err(ResamplerError::StreamBufferCapacityExceeded);
        }

        let total_as_usize =
            usize::try_from(new_total_input).map_err(|_| ResamplerError::SizeOverflow)?;
        let target_output_frames = self.resampler.output_frames_for(total_as_usize)? as u64;
        let mut candidate_output = self.next_output_frame;
        let mut producible_frames = 0usize;
        let half = self.resampler.taps / 2;

        while candidate_output < target_output_frames {
            let numerator = (candidate_output as u128)
                .checked_mul(self.resampler.input_rate_hz as u128)
                .ok_or(ResamplerError::SizeOverflow)?;
            let center = u64::try_from(numerator / self.resampler.output_rate_hz as u128)
                .map_err(|_| ResamplerError::SizeOverflow)?;
            let rightmost = center
                .checked_add(half as u64)
                .ok_or(ResamplerError::SizeOverflow)?;
            if !end_of_input && rightmost >= new_total_input {
                break;
            }
            producible_frames = producible_frames
                .checked_add(1)
                .ok_or(ResamplerError::SizeOverflow)?;
            candidate_output = candidate_output
                .checked_add(1)
                .ok_or(ResamplerError::SizeOverflow)?;
        }

        let required_output_samples = producible_frames
            .checked_mul(channels)
            .ok_or(ResamplerError::SizeOverflow)?;
        if output.len() < required_output_samples {
            return Err(ResamplerError::OutputBufferTooSmall {
                required_samples: required_output_samples,
                actual_samples: output.len(),
            });
        }

        // Capacity was reserved at construction and checked above, so this
        // append cannot grow the Vec or allocate on the streaming path.
        self.buffer.extend_from_slice(input);
        let buffer_frames = self.buffer.len() / channels;
        for (produced_index, output_frame) in (self.next_output_frame..candidate_output).enumerate()
        {
            let numerator = (output_frame as u128)
                .checked_mul(self.resampler.input_rate_hz as u128)
                .ok_or(ResamplerError::SizeOverflow)?;
            let center = i128::try_from(numerator / self.resampler.output_rate_hz as u128)
                .map_err(|_| ResamplerError::SizeOverflow)?;
            let remainder = numerator % self.resampler.output_rate_hz as u128;
            let phase = ((remainder * self.resampler.phases as u128)
                / self.resampler.output_rate_hz as u128) as usize;
            let coefficients = &self.resampler.coefficients
                [phase * self.resampler.taps..(phase + 1) * self.resampler.taps];
            let first_input = center - (half as i128 - 1);
            let base = self.buffer_base_frame as i128;
            let total = new_total_input as i128;
            let mut edge_weight = 0.0f64;

            for (tap, coefficient) in coefficients.iter().enumerate() {
                let frame = first_input + tap as i128;
                if frame >= base && frame < total {
                    edge_weight += *coefficient as f64;
                }
            }

            for channel in 0..channels {
                let mut value = 0.0f64;
                for (tap, coefficient) in coefficients.iter().enumerate() {
                    let frame = first_input + tap as i128;
                    if frame >= base && frame < total {
                        let local_frame = (frame - base) as usize;
                        if local_frame < buffer_frames {
                            value += self.buffer[local_frame * channels + channel] as f64
                                * *coefficient as f64;
                        }
                    }
                }
                output[produced_index * channels + channel] = if edge_weight.abs() > 1.0e-12 {
                    (value / edge_weight) as f32
                } else {
                    0.0
                };
            }
        }

        self.total_input_frames = new_total_input;
        self.next_output_frame = candidate_output;

        if end_of_input {
            self.finished = self.next_output_frame == target_output_frames;
            if self.finished {
                self.buffer.clear();
                self.buffer_base_frame = self.total_input_frames;
            }
        } else {
            let numerator = (self.next_output_frame as u128)
                .checked_mul(self.resampler.input_rate_hz as u128)
                .ok_or(ResamplerError::SizeOverflow)?;
            let next_center = numerator / self.resampler.output_rate_hz as u128;
            let keep_from = next_center.saturating_sub((half - 1) as u128) as u64;
            if keep_from > self.buffer_base_frame {
                let drop_frames = usize::try_from(keep_from - self.buffer_base_frame)
                    .map_err(|_| ResamplerError::SizeOverflow)?
                    .min(self.buffer.len() / channels);
                let drop_samples = drop_frames * channels;
                self.buffer.copy_within(drop_samples.., 0);
                self.buffer.truncate(self.buffer.len() - drop_samples);
                self.buffer_base_frame += drop_frames as u64;
            }
        }

        Ok(StreamingResamplerOutput {
            consumed_input_frames: input_frames,
            produced_output_frames: producible_frames,
            finished: self.finished,
        })
    }
}

#[cfg(test)]
mod streaming_tests {
    use super::*;

    #[test]
    fn streaming_matches_one_shot_across_irregular_chunk_boundaries() {
        let input_frames = 4_410;
        let input: Vec<f32> = (0..input_frames)
            .flat_map(|frame| {
                let left = (2.0 * PI * 997.0 * frame as f64 / 44_100.0).sin() as f32;
                let right = (2.0 * PI * 3_101.0 * frame as f64 / 44_100.0).sin() as f32;
                [left, right]
            })
            .collect();
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let expected_frames = resampler.output_frames_for(input_frames).unwrap();
        let mut expected = vec![0.0f32; expected_frames * 2];
        resampler
            .process_interleaved(&input, &mut expected)
            .unwrap();

        let mut stream =
            StreamingPolyphaseSincResampler::with_max_input_frames(resampler, 127).unwrap();
        let mut chunk_output = vec![0.0f32; 512 * 2];
        let mut actual = Vec::new();
        let mut start = 0usize;
        while start < input_frames {
            let end = (start + 127).min(input_frames);
            let result = stream
                .process_interleaved(
                    &input[start * 2..end * 2],
                    &mut chunk_output,
                    end == input_frames,
                )
                .unwrap();
            actual.extend_from_slice(&chunk_output[..result.produced_output_frames * 2]);
            start = end;
        }

        assert!(stream.is_finished());
        assert_eq!(stream.total_input_frames(), input_frames as u64);
        assert_eq!(stream.total_output_frames(), expected_frames as u64);
        assert_eq!(actual.len(), expected.len());
        for (actual, expected) in actual.iter().zip(expected.iter()) {
            assert!((actual - expected).abs() < 1.0e-6);
        }
    }

    #[test]
    fn streaming_output_capacity_error_does_not_consume_input() {
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let mut stream =
            StreamingPolyphaseSincResampler::with_max_input_frames(resampler, 128).unwrap();
        let input = vec![0.2f32; 128 * 2];
        let error = stream
            .process_interleaved(&input, &mut [], false)
            .unwrap_err();
        assert!(matches!(error, ResamplerError::OutputBufferTooSmall { .. }));
        assert_eq!(stream.total_input_frames(), 0);

        let mut output = vec![0.0f32; 512 * 2];
        let result = stream
            .process_interleaved(&input, &mut output, true)
            .unwrap();
        assert_eq!(result.consumed_input_frames, 128);
        assert!(result.finished);
    }

    #[test]
    fn streaming_finalization_drains_tail_and_rejects_more_input() {
        let resampler =
            PolyphaseSincResampler::new(44_100, 48_000, 1, ResamplerConfig::default()).unwrap();
        let mut stream = StreamingPolyphaseSincResampler::new(resampler).unwrap();
        let input = vec![0.1f32; 100];
        let mut output = vec![0.0f32; 512];
        let result = stream
            .process_interleaved(&input, &mut output, true)
            .unwrap();
        assert!(result.finished);
        assert_eq!(result.produced_output_frames, 109);
        assert!(matches!(
            stream.process_interleaved(&[], &mut output, false),
            Err(ResamplerError::AlreadyFinished)
        ));
    }

    #[test]
    fn streaming_enforces_chunk_bound_and_exact_identity_rate() {
        let resampler =
            PolyphaseSincResampler::new(96_000, 96_000, 2, ResamplerConfig::default()).unwrap();
        let mut stream =
            StreamingPolyphaseSincResampler::with_max_input_frames(resampler, 2).unwrap();
        let input = vec![0.1234567f32, -0.7654321, 0.0, 0.5, 0.25, -0.125];
        let mut output = vec![0.0f32; input.len()];
        assert!(matches!(
            stream.process_interleaved(&input, &mut output, false),
            Err(ResamplerError::InputChunkTooLarge { .. })
        ));
        let first = stream
            .process_interleaved(&input[..4], &mut output, false)
            .unwrap();
        assert_eq!(first.produced_output_frames, 2);
        assert_eq!(&output[..4], &input[..4]);
        let second = stream
            .process_interleaved(&input[4..], &mut output, true)
            .unwrap();
        assert_eq!(second.produced_output_frames, 1);
        assert_eq!(&output[..2], &input[4..]);
    }
}
