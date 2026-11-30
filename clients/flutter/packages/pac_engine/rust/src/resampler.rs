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
        Self { taps: 64, phases: 1024 }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ResamplerError {
    UnsupportedSampleRate(u32),
    InvalidChannelCount,
    InvalidTapCount(usize),
    InvalidPhaseCount(usize),
    PartialInterleavedFrame { samples: usize, channels: usize },
    OutputBufferTooSmall { required_samples: usize, actual_samples: usize },
    SizeOverflow,
}

impl fmt::Display for ResamplerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedSampleRate(rate) => write!(f, "unsupported resampler sample rate: {rate} Hz"),
            Self::InvalidChannelCount => write!(f, "resampler channel count must be non-zero"),
            Self::InvalidTapCount(taps) => write!(f, "resampler tap count must be even and in {MIN_TAPS}..={MAX_TAPS}; got {taps}"),
            Self::InvalidPhaseCount(phases) => write!(f, "resampler phase count must be in {MIN_PHASES}..={MAX_PHASES}; got {phases}"),
            Self::PartialInterleavedFrame { samples, channels } => write!(f, "{samples} samples are not aligned to {channels}-channel frames"),
            Self::OutputBufferTooSmall { required_samples, actual_samples } => write!(f, "resampler output needs {required_samples} samples; buffer has {actual_samples}"),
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

        let coefficient_count = config.taps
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
                let window = 0.42 - 0.5 * (2.0 * PI * position).cos()
                    + 0.08 * (4.0 * PI * position).cos();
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

    pub const fn input_rate_hz(&self) -> u32 { self.input_rate_hz }
    pub const fn output_rate_hz(&self) -> u32 { self.output_rate_hz }
    pub const fn channels(&self) -> usize { self.channels }
    pub const fn taps(&self) -> usize { self.taps }
    pub const fn phases(&self) -> usize { self.phases }

    /// Symmetric FIR look-ahead required at a block boundary, in input frames.
    pub const fn lookahead_frames(&self) -> usize { self.taps / 2 }

    /// Look-ahead duration in nanoseconds; not hardware output latency.
    pub fn lookahead_nanos(&self) -> u128 {
        (self.lookahead_frames() as u128 * 1_000_000_000u128)
            / self.input_rate_hz as u128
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
            let phase = ((remainder * self.phases as u128)
                / self.output_rate_hz as u128) as usize;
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
        let resampler = PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let input = vec![0.25f32; 441 * 2];
        let mut output = vec![0.0f32; 480 * 2];
        assert_eq!(resampler.process_interleaved(&input, &mut output).unwrap(), 480);
        assert!(output.iter().all(|sample| (*sample - 0.25).abs() < 1.0e-5));
        assert_eq!(resampler.lookahead_frames(), 32);
        assert!(resampler.lookahead_nanos() > 0);
    }

    #[test]
    fn downsampling_applies_anti_alias_filter() {
        let resampler = PolyphaseSincResampler::new(48_000, 24_000, 1, ResamplerConfig::default()).unwrap();
        let input: Vec<f32> = (0..4_800)
            .map(|frame| (2.0 * PI * 18_000.0 * frame as f64 / 48_000.0).sin() as f32)
            .collect();
        let mut output = vec![0.0f32; 2_400];
        resampler.process_interleaved(&input, &mut output).unwrap();
        let rms = (output.iter().map(|sample| (*sample as f64).powi(2)).sum::<f64>()
            / output.len() as f64).sqrt();
        assert!(rms < 0.03, "aliased RMS was {rms}");
    }

    #[test]
    fn preserves_a_passband_sine_during_downsampling() {
        let resampler = PolyphaseSincResampler::new(48_000, 24_000, 1, ResamplerConfig::default()).unwrap();
        let input: Vec<f32> = (0..4_800)
            .map(|frame| (2.0 * PI * 1_000.0 * frame as f64 / 48_000.0).sin() as f32)
            .collect();
        let mut output = vec![0.0f32; 2_400];
        resampler.process_interleaved(&input, &mut output).unwrap();
        let rms = (output.iter().map(|sample| (*sample as f64).powi(2)).sum::<f64>()
            / output.len() as f64).sqrt();
        assert!((rms - 0.707).abs() < 0.025, "passband RMS was {rms}");
    }

    #[test]
    fn keeps_stereo_channels_independent() {
        let resampler = PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let input: Vec<f32> = (0..441).flat_map(|_| [0.4f32, -0.2f32]).collect();
        let mut output = vec![0.0f32; 480 * 2];
        resampler.process_interleaved(&input, &mut output).unwrap();
        assert!(output.chunks_exact(2).all(|frame| {
            (frame[0] - 0.4).abs() < 1.0e-5 && (frame[1] + 0.2).abs() < 1.0e-5
        }));
    }

    #[test]
    fn rejects_invalid_configuration_and_partial_frames() {
        assert!(matches!(
            PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig { taps: 7, phases: 256 }),
            Err(ResamplerError::InvalidTapCount(7))
        ));
        let resampler = PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        assert!(matches!(
            resampler.process_interleaved(&[0.0; 3], &mut [0.0; 8]),
            Err(ResamplerError::PartialInterleavedFrame { .. })
        ));
    }

    #[test]
    fn checks_output_capacity_before_writing() {
        let resampler = PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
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
        let resampler = PolyphaseSincResampler::new(96_000, 96_000, 2, ResamplerConfig::default()).unwrap();
        let input = vec![-0.8f32, 0.7, 0.0, 0.1, 0.3, -0.4];
        let mut output = vec![0.0f32; input.len()];
        assert_eq!(resampler.process_interleaved(&input, &mut output).unwrap(), 3);
        for (actual, expected) in output.iter().zip(input.iter()) {
            assert!((actual - expected).abs() < 1.0e-5);
        }
    }

    #[test]
    fn reports_exact_duration_mapping_for_common_rates() {
        let up = PolyphaseSincResampler::new(44_100, 48_000, 2, ResamplerConfig::default()).unwrap();
        let down = PolyphaseSincResampler::new(48_000, 44_100, 2, ResamplerConfig::default()).unwrap();
        assert_eq!(up.output_frames_for(441).unwrap(), 480);
        assert_eq!(down.output_frames_for(480).unwrap(), 441);
    }
}
