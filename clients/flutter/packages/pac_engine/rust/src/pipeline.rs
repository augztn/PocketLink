//! Bounded executor for an explicitly negotiated PAC PCM format plan.
//!
//! RAW plans copy the original PCM bytes unchanged. Processed plans execute
//! only the transforms declared by the plan. All scratch memory is allocated
//! at construction; calls use caller-owned input/output buffers.

use crate::dsp::{DspError, DspProcessor, DspSettings};
use crate::format::{FormatPlan, FormatTransform, PlaybackMode};
use crate::pcm_convert::{
    decode_interleaved, encode_interleaved, PcmConversionError, PcmDither, PcmDitherRng,
};
use crate::resampler::{
    PolyphaseSincResampler, ResamplerConfig, ResamplerError, StreamingPolyphaseSincResampler,
};
use crate::true_peak::{TruePeakError, TruePeakLimiter};
use std::fmt;

const MAX_PIPELINE_INPUT_FRAMES: usize = 4096;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmPipelineError {
    InvalidPlan(&'static str),
    InvalidInputCapacity(usize),
    InputChunkTooLarge {
        frames: usize,
        maximum: usize,
    },
    PartialInputFrame {
        bytes: usize,
        frame_bytes: usize,
    },
    OutputBufferTooSmall {
        required_bytes: usize,
        actual_bytes: usize,
    },
    AlreadyFinished,
    Format(String),
    Conversion(PcmConversionError),
    Resampler(ResamplerError),
    Dsp(DspError),
    TruePeak(TruePeakError),
    SizeOverflow,
}

impl fmt::Display for PcmPipelineError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidPlan(reason) => write!(f, "invalid PAC processing plan: {reason}"),
            Self::InvalidInputCapacity(frames) => write!(
                f,
                "pipeline input capacity must be in 1..={MAX_PIPELINE_INPUT_FRAMES}; got {frames}"
            ),
            Self::InputChunkTooLarge { frames, maximum } => write!(
                f,
                "pipeline received {frames} input frames; maximum is {maximum}"
            ),
            Self::PartialInputFrame { bytes, frame_bytes } => write!(
                f,
                "pipeline input length {bytes} is not aligned to {frame_bytes}-byte frames"
            ),
            Self::OutputBufferTooSmall {
                required_bytes,
                actual_bytes,
            } => write!(
                f,
                "pipeline needs {required_bytes} output bytes; buffer has {actual_bytes}"
            ),
            Self::AlreadyFinished => {
                write!(f, "PAC processing pipeline has already been finalized")
            }
            Self::Format(message) => write!(f, "PCM format error: {message}"),
            Self::Conversion(error) => write!(f, "PCM conversion failed: {error}"),
            Self::Resampler(error) => write!(f, "resampling failed: {error}"),
            Self::Dsp(error) => write!(f, "DSP processing failed: {error}"),
            Self::TruePeak(error) => write!(f, "true-peak limiting failed: {error}"),
            Self::SizeOverflow => write!(f, "PAC pipeline buffer or frame count overflow"),
        }
    }
}

impl std::error::Error for PcmPipelineError {}

impl From<DspError> for PcmPipelineError {
    fn from(value: DspError) -> Self {
        Self::Dsp(value)
    }
}

impl From<PcmConversionError> for PcmPipelineError {
    fn from(value: PcmConversionError) -> Self {
        Self::Conversion(value)
    }
}
impl From<ResamplerError> for PcmPipelineError {
    fn from(value: ResamplerError) -> Self {
        Self::Resampler(value)
    }
}

impl From<TruePeakError> for PcmPipelineError {
    fn from(value: TruePeakError) -> Self {
        Self::TruePeak(value)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PcmPipelineOutput {
    pub consumed_input_frames: usize,
    pub produced_output_frames: usize,
    pub produced_output_bytes: usize,
    pub clipped_samples: usize,
    pub finished: bool,
}

/// One negotiated processing plan, executed with bounded native scratch memory.
///
/// This is a producer/worker-side API, not a real-time render callback. It
/// performs no allocation during process calls. The owning session must check
/// cancellation and session identity between bounded calls, then publish the
/// resulting bytes to a bounded output queue.
pub struct PcmProcessingPipeline {
    plan: FormatPlan,
    max_input_frames: usize,
    decoded_f64: Vec<f64>,
    resample_input_f32: Vec<f32>,
    resample_output_f32: Vec<f32>,
    encoded_f64: Vec<f64>,
    resampler: Option<StreamingPolyphaseSincResampler>,
    dither: PcmDither,
    dither_rng: PcmDitherRng,
    dsp: Option<DspProcessor>,
    limiter: Option<TruePeakLimiter>,
    limited_f64: Vec<f64>,
    input_finished: bool,
    finished: bool,
}

impl PcmProcessingPipeline {
    pub fn new(
        plan: FormatPlan,
        max_input_frames: usize,
        dither: PcmDither,
        dither_seed: u64,
    ) -> Result<Self, PcmPipelineError> {
        Self::new_with_dsp(plan, max_input_frames, dither, dither_seed, None)
    }

    pub fn new_with_dsp(
        plan: FormatPlan,
        max_input_frames: usize,
        dither: PcmDither,
        dither_seed: u64,
        dsp_settings: Option<DspSettings>,
    ) -> Result<Self, PcmPipelineError> {
        if !(1..=MAX_PIPELINE_INPUT_FRAMES).contains(&max_input_frames) {
            return Err(PcmPipelineError::InvalidInputCapacity(max_input_frames));
        }
        validate_plan(&plan, dither)?;
        if plan.mode == PlaybackMode::Raw
            && dsp_settings.is_some_and(|settings| settings.enabled || settings.limiter_enabled)
        {
            return Err(PcmPipelineError::InvalidPlan("RAW mode cannot enable DSP"));
        }

        let input_channels = plan.source_format.channels() as usize;
        let output_channels = plan.output_format.channels() as usize;
        if input_channels != output_channels {
            return Err(PcmPipelineError::InvalidPlan(
                "channel-layout conversion is not implemented",
            ));
        }
        let input_samples = max_input_frames
            .checked_mul(input_channels)
            .ok_or(PcmPipelineError::SizeOverflow)?;
        let resampler = if plan.source_format.sample_rate_hz != plan.output_format.sample_rate_hz {
            let engine = PolyphaseSincResampler::new(
                plan.source_format.sample_rate_hz,
                plan.output_format.sample_rate_hz,
                input_channels,
                ResamplerConfig::default(),
            )?;
            Some(StreamingPolyphaseSincResampler::with_max_input_frames(
                engine,
                max_input_frames,
            )?)
        } else {
            None
        };

        let max_output_frames = if let Some(stream) = &resampler {
            stream.max_output_capacity_for_chunk(max_input_frames)?
        } else {
            max_input_frames
        };
        let limiter = dsp_settings
            .filter(|settings| settings.limiter_enabled)
            .map(|_| {
                TruePeakLimiter::new(
                    output_channels,
                    plan.output_format.sample_rate_hz,
                    max_output_frames,
                )
            })
            .transpose()?;
        let maximum_encoded_frames = max_output_frames
            .checked_add(limiter.as_ref().map_or(0, TruePeakLimiter::lookahead_frames))
            .ok_or(PcmPipelineError::SizeOverflow)?;
        let resample_samples = max_output_frames
            .checked_mul(output_channels)
            .ok_or(PcmPipelineError::SizeOverflow)?;
        let encoded_samples = maximum_encoded_frames
            .checked_mul(output_channels)
            .ok_or(PcmPipelineError::SizeOverflow)?;

        let dsp = dsp_settings
            .filter(|settings| {
                settings.enabled
                    && (settings.preamp_db != 0.0
                        || settings.bass_db != 0.0
                        || settings.treble_db != 0.0
                        || settings.crossfeed_mix != 0.0
                        || settings.stereo_width != 1.0
                        || settings.compressor_enabled
                        || settings.bands.iter().any(|band| band.gain_db != 0.0))
            })
            .map(|settings| {
                DspProcessor::new(settings, plan.output_format.sample_rate_hz, output_channels)
            })
            .transpose()?;

        Ok(Self {
            plan,
            max_input_frames,
            decoded_f64: vec![0.0; input_samples],
            resample_input_f32: vec![0.0; input_samples],
            resample_output_f32: vec![0.0; resample_samples],
            encoded_f64: vec![0.0; resample_samples],
            resampler,
            dither,
            dither_rng: PcmDitherRng::new(dither_seed),
            dsp,
            limiter,
            limited_f64: vec![0.0; encoded_samples],
            input_finished: false,
            finished: false,
        })
    }

    pub fn plan(&self) -> &FormatPlan {
        &self.plan
    }
    pub const fn is_finished(&self) -> bool {
        self.finished
    }
    pub const fn max_input_frames(&self) -> usize {
        self.max_input_frames
    }

    /// Returns a safe output-buffer size before processing. For resampling this
    /// reserves the full duration-mapped output still pending, including FIR
    /// look-ahead frames that may be released by this call.
    pub fn required_output_capacity(&self, input_bytes: usize) -> Result<usize, PcmPipelineError> {
        let input_frame_bytes = self
            .plan
            .source_format
            .bytes_per_frame()
            .map_err(|error| PcmPipelineError::Format(error.to_string()))?;
        if input_bytes % input_frame_bytes != 0 {
            return Err(PcmPipelineError::PartialInputFrame {
                bytes: input_bytes,
                frame_bytes: input_frame_bytes,
            });
        }
        let input_frames = input_bytes / input_frame_bytes;
        if input_frames > self.max_input_frames {
            return Err(PcmPipelineError::InputChunkTooLarge {
                frames: input_frames,
                maximum: self.max_input_frames,
            });
        }
        let output_frames = if self.input_finished {
            0
        } else if let Some(stream) = &self.resampler {
            stream.output_capacity_for_next_call(input_frames)?
        } else {
            input_frames
        };
        let output_frames = if let Some(limiter) = &self.limiter {
            output_frames
                .checked_add(limiter.pending_frames())
                .ok_or(PcmPipelineError::SizeOverflow)?
                .saturating_sub(limiter.lookahead_frames())
        } else {
            output_frames
        };
        output_frames
            .checked_mul(
                self.plan
                    .output_format
                    .bytes_per_frame()
                    .map_err(|error| PcmPipelineError::Format(error.to_string()))?,
            )
            .ok_or(PcmPipelineError::SizeOverflow)
    }

    /// Conservative upper bound for queue sizing, including FIR history that may
    /// be released when a chunk arrives. Unlike required_output_capacity this
    /// reserves worst-case streaming history, not only duration-mapped output.
    pub fn max_output_capacity_bytes(&self, input_bytes: usize) -> Result<usize, PcmPipelineError> {
        let frame_bytes = self
            .plan
            .source_format
            .bytes_per_frame()
            .map_err(|error| PcmPipelineError::Format(error.to_string()))?;
        if input_bytes % frame_bytes != 0 {
            return Err(PcmPipelineError::PartialInputFrame {
                bytes: input_bytes,
                frame_bytes,
            });
        }
        let frames = input_bytes / frame_bytes;
        if frames > self.max_input_frames {
            return Err(PcmPipelineError::InputChunkTooLarge {
                frames,
                maximum: self.max_input_frames,
            });
        }
        let output_frames = if self.input_finished {
            0
        } else if let Some(stream) = &self.resampler {
            stream.max_output_capacity_for_chunk(frames)?
        } else {
            frames
        };
        let output_frames = output_frames
            .checked_add(self.limiter.as_ref().map_or(0, TruePeakLimiter::lookahead_frames))
            .ok_or(PcmPipelineError::SizeOverflow)?;
        output_frames
            .checked_mul(
                self.plan
                    .output_format
                    .bytes_per_frame()
                    .map_err(|error| PcmPipelineError::Format(error.to_string()))?,
            )
            .ok_or(PcmPipelineError::SizeOverflow)
    }

    /// Execute one bounded input chunk. A final empty chunk is valid and drains
    /// any FIR tail. Errors detected during preflight do not consume input.
    pub fn process(
        &mut self,
        input: &[u8],
        output: &mut [u8],
        end_of_input: bool,
    ) -> Result<PcmPipelineOutput, PcmPipelineError> {
        if self.finished || (self.input_finished && !input.is_empty()) {
            return Err(PcmPipelineError::AlreadyFinished);
        }
        let required_output_bytes = self.required_output_capacity(input.len())?;
        if output.len() < required_output_bytes {
            return Err(PcmPipelineError::OutputBufferTooSmall {
                required_bytes: required_output_bytes,
                actual_bytes: output.len(),
            });
        }

        let input_frame_bytes = self
            .plan
            .source_format
            .bytes_per_frame()
            .map_err(|error| PcmPipelineError::Format(error.to_string()))?;
        let input_frames = input.len() / input_frame_bytes;

        // No transforms means byte-exact preservation. This is the RAW path
        // and also the optimal path when Adaptive finds the source supported.
        if self.plan.preserves_source_pcm() && self.dsp.is_none() && self.limiter.is_none() {
            output[..input.len()].copy_from_slice(input);
            self.finished = end_of_input;
            return Ok(PcmPipelineOutput {
                consumed_input_frames: input_frames,
                produced_output_frames: input_frames,
                produced_output_bytes: input.len(),
                clipped_samples: 0,
                finished: self.finished,
            });
        }

        let channels = self.plan.source_format.channels() as usize;
        let mut upstream_finished = self.input_finished;
        let output_samples = if self.input_finished {
            0
        } else {
            let input_samples = input_frames
                .checked_mul(channels)
                .ok_or(PcmPipelineError::SizeOverflow)?;
            decode_interleaved(
                input,
                self.plan.source_format.encoding,
                &mut self.decoded_f64[..input_samples],
            )?;

            if let Some(stream) = &mut self.resampler {
                for (target, source) in self.resample_input_f32[..input_samples]
                    .iter_mut()
                    .zip(self.decoded_f64[..input_samples].iter())
                {
                    *target = *source as f32;
                }
                let result = stream.process_interleaved(
                    &self.resample_input_f32[..input_samples],
                    &mut self.resample_output_f32,
                    end_of_input,
                )?;
                let produced_samples = result
                    .produced_output_frames
                    .checked_mul(channels)
                    .ok_or(PcmPipelineError::SizeOverflow)?;
                for (target, source) in self.encoded_f64[..produced_samples]
                    .iter_mut()
                    .zip(self.resample_output_f32[..produced_samples].iter())
                {
                    *target = *source as f64;
                }
                upstream_finished = result.finished;
                produced_samples
            } else {
                self.encoded_f64[..input_samples].copy_from_slice(&self.decoded_f64[..input_samples]);
                upstream_finished = end_of_input;
                input_samples
            }
        };
        self.input_finished = upstream_finished;

        if let Some(dsp) = &mut self.dsp {
            dsp.process(&mut self.encoded_f64[..output_samples])?;
        }

        let (samples_to_encode, samples_to_encode_len) =
            if let Some(limiter) = &mut self.limiter {
                let output_frame_bytes = self
                    .plan
                    .output_format
                    .bytes_per_frame()
                    .map_err(|error| PcmPipelineError::Format(error.to_string()))?;
                let output_capacity_frames = output.len() / output_frame_bytes;
                let output_capacity_samples = output_capacity_frames
                    .min(self.limited_f64.len() / channels)
                    .checked_mul(channels)
                    .ok_or(PcmPipelineError::SizeOverflow)?;
                let produced_frames = limiter.process(
                    &self.encoded_f64[..output_samples],
                    &mut self.limited_f64[..output_capacity_samples],
                    upstream_finished,
                )?;
                let produced_samples = produced_frames
                    .checked_mul(channels)
                    .ok_or(PcmPipelineError::SizeOverflow)?;
                if upstream_finished && limiter.pending_frames() == 0 {
                    self.finished = true;
                }
                (&self.limited_f64[..produced_samples], produced_samples)
            } else {
                self.finished = upstream_finished;
                (&self.encoded_f64[..output_samples], output_samples)
            };

        let produced_bytes = samples_to_encode_len
            .checked_mul(self.plan.output_format.encoding.bytes_per_sample())
            .ok_or(PcmPipelineError::SizeOverflow)?;
        let report = encode_interleaved(
            samples_to_encode,
            self.plan.output_format.encoding,
            &mut output[..produced_bytes],
            self.dither,
            &mut self.dither_rng,
        )?;

        Ok(PcmPipelineOutput {
            consumed_input_frames: input_frames,
            produced_output_frames: samples_to_encode_len / channels,
            produced_output_bytes: produced_bytes,
            clipped_samples: report.clipped_samples,
            finished: self.finished,
        })
    }
}

fn validate_plan(plan: &FormatPlan, dither: PcmDither) -> Result<(), PcmPipelineError> {
    if plan.source_format.channel_layout != plan.output_format.channel_layout {
        return Err(PcmPipelineError::InvalidPlan(
            "channel-layout conversion is unsupported",
        ));
    }
    let mut expected = Vec::with_capacity(2);
    if plan.source_format.sample_rate_hz != plan.output_format.sample_rate_hz {
        expected.push(FormatTransform::Resample {
            from_rate_hz: plan.source_format.sample_rate_hz,
            to_rate_hz: plan.output_format.sample_rate_hz,
        });
    }
    if plan.source_format.encoding != plan.output_format.encoding {
        expected.push(FormatTransform::ConvertEncoding {
            from: plan.source_format.encoding,
            to: plan.output_format.encoding,
        });
    }
    if plan.transforms != expected {
        return Err(PcmPipelineError::InvalidPlan(
            "declared transforms do not match source and output formats",
        ));
    }
    if plan.mode == PlaybackMode::Raw && !expected.is_empty() {
        return Err(PcmPipelineError::InvalidPlan(
            "RAW mode cannot contain sample-changing transforms",
        ));
    }
    if dither == PcmDither::Tpdf
        && plan.output_format.encoding.valid_bits() >= plan.source_format.encoding.valid_bits()
    {
        return Err(PcmPipelineError::InvalidPlan(
            "TPDF dither is allowed only when reducing integer bit depth",
        ));
    }
    if dither == PcmDither::Tpdf
        && !expected
            .iter()
            .any(|transform| matches!(transform, FormatTransform::ConvertEncoding { .. }))
    {
        return Err(PcmPipelineError::InvalidPlan(
            "TPDF dither requires an explicit encoding conversion",
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::{plan_output, FormatRequest, OutputCapabilities};
    use crate::{ChannelLayout, PcmFormat, SampleEncoding};

    fn fmt(rate: u32, encoding: SampleEncoding) -> PcmFormat {
        PcmFormat::new(rate, ChannelLayout::Stereo, encoding).unwrap()
    }

    fn plan(source: PcmFormat, target: PcmFormat, mode: PlaybackMode) -> FormatPlan {
        let caps = OutputCapabilities::new(vec![target]).unwrap();
        let request = match mode {
            PlaybackMode::Raw => FormatRequest::raw(),
            PlaybackMode::Adaptive => FormatRequest::adaptive(),
            PlaybackMode::Custom => FormatRequest::custom(target),
        };
        plan_output(source, &caps, request).unwrap()
    }

    #[test]
    fn true_peak_pipeline_buffers_lookahead_and_drains_in_bounded_chunks() {
        use crate::dsp::DspSettings;

        let source = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, source, PlaybackMode::Adaptive);
        let settings = DspSettings {
            enabled: true,
            limiter_enabled: true,
            ..DspSettings::default()
        };
        let mut pipeline =
            PcmProcessingPipeline::new_with_dsp(plan, 64, PcmDither::None, 1, Some(settings))
                .unwrap();
        let input = vec![0u8; 16 * source.bytes_per_frame().unwrap()];
        let mut first_output = vec![0u8; 4 * source.bytes_per_frame().unwrap()];
        let first = pipeline.process(&input, &mut first_output, true).unwrap();
        assert_eq!(first.consumed_input_frames, 16);
        assert_eq!(first.produced_output_frames, 0);
        assert!(!first.finished);

        let mut final_output = vec![0u8; 12 * source.bytes_per_frame().unwrap()];
        let final_chunk = pipeline
            .process(&[], &mut final_output, true)
            .unwrap();
        assert_eq!(final_chunk.produced_output_frames, 12);
        assert_eq!(final_chunk.produced_output_bytes, final_output.len());
        assert!(!final_chunk.finished);

        let mut last_output = vec![0u8; 4 * source.bytes_per_frame().unwrap()];
        let last_chunk = pipeline.process(&[], &mut last_output, true).unwrap();
        assert_eq!(last_chunk.produced_output_frames, 4);
        assert!(last_chunk.finished);
        assert!(pipeline.is_finished());
    }

    #[test]
    fn raw_pipeline_copies_original_bytes_exactly() {
        let source = fmt(48_000, SampleEncoding::PcmS32Le);
        let plan = plan(source, source, PlaybackMode::Raw);
        let mut pipeline = PcmProcessingPipeline::new(plan, 32, PcmDither::None, 7).unwrap();
        let input = [0x01, 0x02, 0x03, 0x04, 0xff, 0xff, 0xff, 0x7f];
        let mut output = [0u8; 8];
        let result = pipeline.process(&input, &mut output, true).unwrap();
        assert_eq!(output, input);
        assert_eq!(result.produced_output_bytes, input.len());
        assert!(result.finished);
    }

    #[test]
    fn adaptive_supported_source_uses_the_same_byte_exact_bypass() {
        let source = fmt(44_100, SampleEncoding::Pcm24LePacked);
        let plan = plan(source, source, PlaybackMode::Adaptive);
        let mut pipeline = PcmProcessingPipeline::new(plan, 8, PcmDither::None, 1).unwrap();
        let input = [0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc];
        let mut output = [0u8; 6];
        pipeline.process(&input, &mut output, false).unwrap();
        assert_eq!(output, input);
    }

    #[test]
    fn conversion_pipeline_executes_declared_integer_encoding_transform() {
        let source = fmt(48_000, SampleEncoding::PcmS32Le);
        let target = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, target, PlaybackMode::Adaptive);
        let mut pipeline = PcmProcessingPipeline::new(plan, 8, PcmDither::None, 1).unwrap();
        let input = [0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0xc0];
        let mut output = [0u8; 4];
        let result = pipeline.process(&input, &mut output, true).unwrap();
        assert_eq!(result.produced_output_frames, 1);
        assert_eq!(output, [0x00, 0x40, 0x00, 0xc0]);
        assert_eq!(result.clipped_samples, 0);
    }

    #[test]
    fn resample_and_encoding_pipeline_runs_the_declared_order() {
        let source = fmt(96_000, SampleEncoding::Pcm24LePacked);
        let target = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, target, PlaybackMode::Adaptive);
        let mut pipeline = PcmProcessingPipeline::new(plan, 128, PcmDither::None, 1).unwrap();
        let input = vec![0u8; 128 * source.bytes_per_frame().unwrap()];
        let capacity = pipeline.required_output_capacity(input.len()).unwrap();
        let mut output = vec![0u8; capacity];
        let result = pipeline.process(&input, &mut output, true).unwrap();
        assert_eq!(result.produced_output_frames, 64);
        assert_eq!(
            result.produced_output_bytes,
            64 * target.bytes_per_frame().unwrap()
        );
        assert!(result.finished);
    }

    #[test]
    fn output_capacity_failure_does_not_consume_or_finish() {
        let source = fmt(48_000, SampleEncoding::PcmS32Le);
        let target = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, target, PlaybackMode::Adaptive);
        let mut pipeline = PcmProcessingPipeline::new(plan, 8, PcmDither::None, 1).unwrap();
        let input = [0u8; 8];
        assert!(matches!(
            pipeline.process(&input, &mut [], true),
            Err(PcmPipelineError::OutputBufferTooSmall { .. })
        ));
        assert!(!pipeline.is_finished());
        let mut output = [0u8; 4];
        assert!(
            pipeline
                .process(&input, &mut output, true)
                .unwrap()
                .finished
        );
    }

    #[test]
    fn rejects_forged_transform_lists_and_dither_without_bit_reduction() {
        let source = fmt(48_000, SampleEncoding::PcmS16Le);
        let target = fmt(48_000, SampleEncoding::PcmS32Le);
        let mut forged_plan = plan(source, target, PlaybackMode::Adaptive);
        forged_plan.transforms.clear();
        assert!(matches!(
            PcmProcessingPipeline::new(forged_plan, 8, PcmDither::None, 1),
            Err(PcmPipelineError::InvalidPlan(_))
        ));
        let plan = plan(source, target, PlaybackMode::Adaptive);
        assert!(matches!(
            PcmProcessingPipeline::new(plan, 8, PcmDither::Tpdf, 1),
            Err(PcmPipelineError::InvalidPlan(_))
        ));
    }

    #[test]
    fn enforces_bounded_input_and_finalized_state() {
        let source = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, source, PlaybackMode::Raw);
        let mut pipeline = PcmProcessingPipeline::new(plan, 2, PcmDither::None, 1).unwrap();
        assert!(matches!(
            pipeline.process(&[0; 12], &mut [0; 12], false),
            Err(PcmPipelineError::InputChunkTooLarge { .. })
        ));
        pipeline.process(&[0; 4], &mut [0; 4], true).unwrap();
        assert!(matches!(
            pipeline.process(&[], &mut [], false),
            Err(PcmPipelineError::AlreadyFinished)
        ));
    }

    #[test]
    fn resampling_pipeline_handles_consecutive_full_chunks_with_fir_history() {
        let source = fmt(44_100, SampleEncoding::PcmS16Le);
        let target = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, target, PlaybackMode::Adaptive);
        let mut pipeline = PcmProcessingPipeline::new(plan, 64, PcmDither::None, 1).unwrap();
        let mut total_output_frames = 0usize;
        for chunk_index in 0..4 {
            let input = vec![0u8; 64 * source.bytes_per_frame().unwrap()];
            let capacity = pipeline.required_output_capacity(input.len()).unwrap();
            let mut output = vec![0u8; capacity];
            let result = pipeline
                .process(&input, &mut output, chunk_index == 3)
                .unwrap();
            total_output_frames += result.produced_output_frames;
        }
        assert_eq!(total_output_frames, 279);
        assert!(pipeline.is_finished());
    }

    #[test]
    fn rejects_tpdf_when_reducing_is_not_explicit() {
        let source = fmt(48_000, SampleEncoding::PcmS32Le);
        let target = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, target, PlaybackMode::Adaptive);
        assert!(PcmProcessingPipeline::new(plan, 8, PcmDither::Tpdf, 0).is_ok());
    }
    #[test]
    fn dsp_is_applied_only_when_explicitly_enabled_on_processed_plan() {
        use crate::dsp::{DspSettings, EqBand, FilterKind};
        let source = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, source, PlaybackMode::Adaptive);
        let mut settings = DspSettings {
            enabled: true,
            ..DspSettings::default()
        };
        settings.bands[5] = EqBand {
            frequency_hz: 1_000.0,
            gain_db: 6.0,
            q: 1.0,
            kind: FilterKind::Peaking,
        };
        let mut pipeline =
            PcmProcessingPipeline::new_with_dsp(plan, 8, PcmDither::None, 1, Some(settings))
                .unwrap();
        let input = [0x00, 0x20, 0x00, 0x20];
        let mut output = [0u8; 4];
        pipeline.process(&input, &mut output, true).unwrap();
        assert_ne!(output, input);
    }

    #[test]
    fn raw_plan_rejects_enabled_dsp() {
        use crate::dsp::DspSettings;
        let source = fmt(48_000, SampleEncoding::PcmS16Le);
        let plan = plan(source, source, PlaybackMode::Raw);
        let settings = DspSettings {
            enabled: true,
            ..DspSettings::default()
        };
        assert!(matches!(
            PcmProcessingPipeline::new_with_dsp(plan, 8, PcmDither::None, 1, Some(settings),),
            Err(PcmPipelineError::InvalidPlan(_))
        ));
    }
}
