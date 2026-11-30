//! Explicit signed-integer PCM <-> normalized f64 conversion.
//!
//! This module is a conversion primitive for explicitly authorized processing
//! paths. RAW playback should retain its original integer representation and
//! bypass this module. TPDF dither is opt-in and uses a caller-owned seeded PRNG.

use crate::SampleEncoding;
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PcmDither {
    None,
    /// Triangular probability density dither with a peak amplitude of one LSB.
    Tpdf,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PcmEncodeReport {
    pub samples_written: usize,
    pub clipped_samples: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmConversionError {
    PartialInputSample {
        bytes: usize,
        bytes_per_sample: usize,
    },
    OutputBufferTooSmall {
        required_bytes: usize,
        actual_bytes: usize,
    },
    NonFiniteSample {
        index: usize,
    },
    SizeOverflow,
}

impl fmt::Display for PcmConversionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::PartialInputSample {
                bytes,
                bytes_per_sample,
            } => write!(
                f,
                "PCM input length {bytes} is not aligned to {bytes_per_sample}-byte samples"
            ),
            Self::OutputBufferTooSmall {
                required_bytes,
                actual_bytes,
            } => write!(
                f,
                "PCM conversion needs {required_bytes} output bytes; buffer has {actual_bytes}"
            ),
            Self::NonFiniteSample { index } => write!(f, "PCM input sample {index} is not finite"),
            Self::SizeOverflow => write!(f, "PCM conversion size overflow"),
        }
    }
}

impl std::error::Error for PcmConversionError {}

/// Decode interleaved signed little-endian PCM into normalized f64 samples.
///
/// The asymmetric signed integer range is normalized by 2^(bits-1), so the
/// minimum integer maps exactly to -1.0 and every integer value round-trips
/// exactly through f64 when re-encoded without dither.
pub fn decode_interleaved(
    input: &[u8],
    encoding: SampleEncoding,
    output: &mut [f64],
) -> Result<usize, PcmConversionError> {
    let bytes_per_sample = encoding.bytes_per_sample();
    if input.len() % bytes_per_sample != 0 {
        return Err(PcmConversionError::PartialInputSample {
            bytes: input.len(),
            bytes_per_sample,
        });
    }
    let sample_count = input.len() / bytes_per_sample;
    if output.len() < sample_count {
        return Err(PcmConversionError::OutputBufferTooSmall {
            required_bytes: sample_count
                .checked_mul(std::mem::size_of::<f64>())
                .ok_or(PcmConversionError::SizeOverflow)?,
            actual_bytes: output
                .len()
                .checked_mul(std::mem::size_of::<f64>())
                .ok_or(PcmConversionError::SizeOverflow)?,
        });
    }

    let scale = 2f64.powi((encoding.valid_bits() - 1) as i32);
    match encoding {
        SampleEncoding::PcmS16Le => {
            for (index, bytes) in input.chunks_exact(2).enumerate() {
                output[index] = i16::from_le_bytes([bytes[0], bytes[1]]) as f64 / scale;
            }
        }
        SampleEncoding::Pcm24LePacked => {
            for (index, bytes) in input.chunks_exact(3).enumerate() {
                let sign = if bytes[2] & 0x80 != 0 { 0xff } else { 0x00 };
                let value = i32::from_le_bytes([bytes[0], bytes[1], bytes[2], sign]);
                output[index] = value as f64 / scale;
            }
        }
        SampleEncoding::PcmS32Le => {
            for (index, bytes) in input.chunks_exact(4).enumerate() {
                output[index] =
                    i32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as f64 / scale;
            }
        }
    }
    Ok(sample_count)
}

/// Encode normalized f64 samples as signed little-endian PCM.
///
/// Rounding is nearest with ties away from zero. Values outside the representable
/// normalized range saturate and are counted. TPDF dither is optional, applied
/// in quantizer-LSB units before rounding, and deterministic for a given seed.
pub fn encode_interleaved(
    input: &[f64],
    encoding: SampleEncoding,
    output: &mut [u8],
    dither: PcmDither,
    rng: &mut PcmDitherRng,
) -> Result<PcmEncodeReport, PcmConversionError> {
    let bytes_per_sample = encoding.bytes_per_sample();
    let required_bytes = input
        .len()
        .checked_mul(bytes_per_sample)
        .ok_or(PcmConversionError::SizeOverflow)?;
    if output.len() < required_bytes {
        return Err(PcmConversionError::OutputBufferTooSmall {
            required_bytes,
            actual_bytes: output.len(),
        });
    }
    if let Some((index, _)) = input
        .iter()
        .enumerate()
        .find(|(_, sample)| !sample.is_finite())
    {
        return Err(PcmConversionError::NonFiniteSample { index });
    }

    let scale = 2f64.powi((encoding.valid_bits() - 1) as i32);
    let min_value = -(scale as i64);
    let max_value = scale as i64 - 1;
    let mut clipped_samples = 0usize;

    for (index, sample) in input.iter().enumerate() {
        let noise = if dither == PcmDither::Tpdf {
            rng.next_uniform() - rng.next_uniform()
        } else {
            0.0
        };
        let quantized = (*sample * scale + noise).round();
        let bounded = quantized.clamp(min_value as f64, max_value as f64);
        if bounded != quantized {
            clipped_samples += 1;
        }
        let value = bounded as i64;
        let offset = index * bytes_per_sample;
        match encoding {
            SampleEncoding::PcmS16Le => {
                output[offset..offset + 2].copy_from_slice(&(value as i16).to_le_bytes());
            }
            SampleEncoding::Pcm24LePacked => {
                let bytes = (value as i32).to_le_bytes();
                output[offset..offset + 3].copy_from_slice(&bytes[..3]);
            }
            SampleEncoding::PcmS32Le => {
                output[offset..offset + 4].copy_from_slice(&(value as i32).to_le_bytes());
            }
        }
    }

    Ok(PcmEncodeReport {
        samples_written: input.len(),
        clipped_samples,
    })
}

/// Small deterministic xorshift64* state used only when TPDF dither is enabled.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PcmDitherRng {
    state: u64,
}

impl PcmDitherRng {
    pub const fn new(seed: u64) -> Self {
        Self {
            state: if seed == 0 {
                0x9e37_79b9_7f4a_7c15
            } else {
                seed
            },
        }
    }

    fn next_uniform(&mut self) -> f64 {
        let mut value = self.state;
        value ^= value << 13;
        value ^= value >> 7;
        value ^= value << 17;
        self.state = value;
        (value >> 11) as f64 * (1.0 / ((1u64 << 53) as f64))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn round_trip(encoding: SampleEncoding, bytes: &[u8]) {
        let mut decoded = vec![0.0f64; bytes.len() / encoding.bytes_per_sample()];
        assert_eq!(
            decode_interleaved(bytes, encoding, &mut decoded).unwrap(),
            decoded.len()
        );
        let mut encoded = vec![0u8; bytes.len()];
        let report = encode_interleaved(
            &decoded,
            encoding,
            &mut encoded,
            PcmDither::None,
            &mut PcmDitherRng::new(1),
        )
        .unwrap();
        assert_eq!(report.clipped_samples, 0);
        assert_eq!(encoded, bytes);
    }

    #[test]
    fn round_trips_signed_16_bit_extremes_and_values() {
        round_trip(
            SampleEncoding::PcmS16Le,
            &[0x00, 0x80, 0x01, 0x80, 0xff, 0xff, 0x00, 0x00, 0xff, 0x7f],
        );
    }

    #[test]
    fn round_trips_packed_24_bit_sign_extension() {
        round_trip(
            SampleEncoding::Pcm24LePacked,
            &[
                0x00, 0x00, 0x80, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0xff, 0xff, 0x7f, 0x56, 0x34,
                0x12,
            ],
        );
    }

    #[test]
    fn round_trips_signed_32_bit_extremes_exactly_through_f64() {
        round_trip(
            SampleEncoding::PcmS32Le,
            &[
                0x00, 0x00, 0x00, 0x80, 0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff,
                0xff, 0x7f, 0x56, 0x34, 0x12, 0x00,
            ],
        );
    }

    #[test]
    fn rejects_partial_samples_and_short_buffers_without_writing() {
        let mut decoded = [9.0f64; 2];
        assert!(matches!(
            decode_interleaved(&[0, 1, 2], SampleEncoding::PcmS16Le, &mut decoded),
            Err(PcmConversionError::PartialInputSample { .. })
        ));
        assert_eq!(decoded, [9.0; 2]);

        let mut encoded = [0xa5u8; 2];
        assert!(matches!(
            encode_interleaved(
                &[0.0, 0.5],
                SampleEncoding::PcmS16Le,
                &mut encoded,
                PcmDither::None,
                &mut PcmDitherRng::new(2)
            ),
            Err(PcmConversionError::OutputBufferTooSmall { .. })
        ));
        assert_eq!(encoded, [0xa5; 2]);
    }

    #[test]
    fn rejects_non_finite_samples_before_mutating_output() {
        let mut output = [0xa5u8; 4];
        assert!(matches!(
            encode_interleaved(
                &[0.0, f64::NAN],
                SampleEncoding::PcmS16Le,
                &mut output,
                PcmDither::Tpdf,
                &mut PcmDitherRng::new(3)
            ),
            Err(PcmConversionError::NonFiniteSample { index: 1 })
        ));
        assert_eq!(output, [0xa5; 4]);
    }

    #[test]
    fn tpdf_dither_is_deterministic_and_changes_low_level_quantization() {
        let input = vec![0.00001f64; 64];
        let mut first = [0u8; 128];
        let mut second = [0u8; 128];
        let mut rng_a = PcmDitherRng::new(0x1234);
        let mut rng_b = PcmDitherRng::new(0x1234);
        encode_interleaved(
            &input,
            SampleEncoding::PcmS16Le,
            &mut first,
            PcmDither::Tpdf,
            &mut rng_a,
        )
        .unwrap();
        encode_interleaved(
            &input,
            SampleEncoding::PcmS16Le,
            &mut second,
            PcmDither::Tpdf,
            &mut rng_b,
        )
        .unwrap();
        assert_eq!(first, second);
        assert!(first.iter().any(|byte| *byte != 0));
    }

    #[test]
    fn no_dither_preserves_silence_and_reports_clipping() {
        let input = [0.0, -1.0, 1.0, 1.25];
        let mut output = [0u8; 8];
        let report = encode_interleaved(
            &input,
            SampleEncoding::PcmS16Le,
            &mut output,
            PcmDither::None,
            &mut PcmDitherRng::new(9),
        )
        .unwrap();
        assert_eq!(report.samples_written, 4);
        assert_eq!(report.clipped_samples, 2);
        assert_eq!(&output[..2], &[0, 0]);
        assert_eq!(&output[2..4], &[0, 0x80]);
        assert_eq!(&output[4..6], &[0xff, 0x7f]);
        assert_eq!(&output[6..8], &[0xff, 0x7f]);
    }
}
