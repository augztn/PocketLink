//! Capability-driven PCM output format planning for PAC.
//!
//! Planning is descriptive only: it never performs resampling or sample
//! conversion. The execution graph must implement every declared transform
//! before a plan can be reported as active output.

use crate::{PcmFormat, SampleEncoding};
use std::fmt;

/// Output behavior requested by the caller.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlaybackMode {
    /// Preserve the decoded PCM format exactly or fail. No conversion is planned.
    Raw,
    /// Prefer the source format, adapting only when the selected backend cannot accept it.
    Adaptive,
    /// Use an explicit target format, subject to the caller's conversion permissions.
    Custom,
}

/// Explicit conversion permissions. Defaults are intentionally conservative.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FormatRequest {
    pub mode: PlaybackMode,
    pub target: Option<PcmFormat>,
    pub allow_resampling: bool,
    pub allow_encoding_conversion: bool,
}

impl FormatRequest {
    pub const fn raw() -> Self {
        Self {
            mode: PlaybackMode::Raw,
            target: None,
            allow_resampling: false,
            allow_encoding_conversion: false,
        }
    }

    /// Adaptive mode permits conversion only as needed to reach a format the
    /// selected backend advertises. It still preserves channel layout.
    pub const fn adaptive() -> Self {
        Self {
            mode: PlaybackMode::Adaptive,
            target: None,
            allow_resampling: true,
            allow_encoding_conversion: true,
        }
    }

    pub const fn custom(target: PcmFormat) -> Self {
        Self {
            mode: PlaybackMode::Custom,
            target: Some(target),
            allow_resampling: true,
            allow_encoding_conversion: true,
        }
    }
}

/// Formats the selected backend explicitly claims it can accept.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutputCapabilities {
    supported_formats: Vec<PcmFormat>,
}

impl OutputCapabilities {
    pub fn new(supported_formats: Vec<PcmFormat>) -> Result<Self, FormatPlanError> {
        if supported_formats.is_empty() {
            return Err(FormatPlanError::NoSupportedFormats);
        }
        let mut unique = Vec::with_capacity(supported_formats.len());
        for format in supported_formats {
            if !unique.contains(&format) {
                unique.push(format);
            }
        }
        Ok(Self {
            supported_formats: unique,
        })
    }

    pub fn supported_formats(&self) -> &[PcmFormat] {
        &self.supported_formats
    }

    pub fn supports(&self, format: PcmFormat) -> bool {
        self.supported_formats.contains(&format)
    }
}

/// A conversion the future processing graph must execute.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FormatTransform {
    Resample {
        from_rate_hz: u32,
        to_rate_hz: u32,
    },
    ConvertEncoding {
        from: SampleEncoding,
        to: SampleEncoding,
    },
}

/// A plan is not proof that a backend accepted or physically emitted a format.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormatPlan {
    pub mode: PlaybackMode,
    pub source_format: PcmFormat,
    pub output_format: PcmFormat,
    pub transforms: Vec<FormatTransform>,
}

impl FormatPlan {
    pub fn preserves_source_pcm(&self) -> bool {
        self.transforms.is_empty() && self.source_format == self.output_format
    }
}

/// Reasons a requested output plan cannot be produced safely.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FormatPlanError {
    NoSupportedFormats,
    SourceFormatNotSupported,
    NoCompatibleFormat,
    MissingCustomTarget,
    TargetFormatNotSupported,
    ResamplingNotAllowed,
    EncodingConversionNotAllowed,
    ChannelLayoutConversionUnsupported,
}

impl fmt::Display for FormatPlanError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoSupportedFormats => {
                write!(f, "output backend reported no supported PCM formats")
            }
            Self::SourceFormatNotSupported => write!(
                f,
                "RAW mode cannot preserve the source format on this output"
            ),
            Self::NoCompatibleFormat => write!(
                f,
                "no compatible output format is available under the requested policy"
            ),
            Self::MissingCustomTarget => {
                write!(f, "custom playback mode requires an explicit target format")
            }
            Self::TargetFormatNotSupported => write!(
                f,
                "the requested custom output format is not supported by the backend"
            ),
            Self::ResamplingNotAllowed => write!(
                f,
                "the requested plan requires resampling, but it is disabled"
            ),
            Self::EncodingConversionNotAllowed => write!(
                f,
                "the requested plan requires sample-encoding conversion, but it is disabled"
            ),
            Self::ChannelLayoutConversionUnsupported => write!(
                f,
                "channel-layout conversion is not implemented by this planner"
            ),
        }
    }
}

impl std::error::Error for FormatPlanError {}

/// Produce a deterministic output-format plan without modifying audio data.
///
/// This first planner deliberately supports only sample-rate and sample
/// encoding changes. Channel remapping is rejected until a tested mapper is
/// part of the processing graph. Hardware acceptance and actual output remain
/// separate telemetry stages.
pub fn plan_output(
    source: PcmFormat,
    capabilities: &OutputCapabilities,
    request: FormatRequest,
) -> Result<FormatPlan, FormatPlanError> {
    match request.mode {
        PlaybackMode::Raw => {
            if capabilities.supports(source) {
                Ok(make_plan(request.mode, source, source))
            } else {
                Err(FormatPlanError::SourceFormatNotSupported)
            }
        }
        PlaybackMode::Adaptive => {
            if capabilities.supports(source) {
                return Ok(make_plan(request.mode, source, source));
            }

            let target = capabilities
                .supported_formats()
                .iter()
                .copied()
                .filter(|candidate| candidate.channel_layout == source.channel_layout)
                .filter(|candidate| {
                    request.allow_resampling || candidate.sample_rate_hz == source.sample_rate_hz
                })
                .filter(|candidate| {
                    request.allow_encoding_conversion || candidate.encoding == source.encoding
                })
                .min_by_key(|candidate| {
                    (
                        u8::from(candidate.encoding != source.encoding),
                        candidate.sample_rate_hz.abs_diff(source.sample_rate_hz),
                        u8::from(candidate.sample_rate_hz < source.sample_rate_hz),
                        u8::from(candidate.encoding.valid_bits() < source.encoding.valid_bits()),
                        candidate.sample_rate_hz,
                    )
                })
                .ok_or(FormatPlanError::NoCompatibleFormat)?;
            Ok(make_plan(request.mode, source, target))
        }
        PlaybackMode::Custom => {
            let target = request.target.ok_or(FormatPlanError::MissingCustomTarget)?;
            if !capabilities.supports(target) {
                return Err(FormatPlanError::TargetFormatNotSupported);
            }
            if source.channel_layout != target.channel_layout {
                return Err(FormatPlanError::ChannelLayoutConversionUnsupported);
            }
            if source.sample_rate_hz != target.sample_rate_hz && !request.allow_resampling {
                return Err(FormatPlanError::ResamplingNotAllowed);
            }
            if source.encoding != target.encoding && !request.allow_encoding_conversion {
                return Err(FormatPlanError::EncodingConversionNotAllowed);
            }
            Ok(make_plan(request.mode, source, target))
        }
    }
}

fn make_plan(mode: PlaybackMode, source: PcmFormat, output: PcmFormat) -> FormatPlan {
    let mut transforms = Vec::with_capacity(2);
    if source.sample_rate_hz != output.sample_rate_hz {
        transforms.push(FormatTransform::Resample {
            from_rate_hz: source.sample_rate_hz,
            to_rate_hz: output.sample_rate_hz,
        });
    }
    if source.encoding != output.encoding {
        transforms.push(FormatTransform::ConvertEncoding {
            from: source.encoding,
            to: output.encoding,
        });
    }
    FormatPlan {
        mode,
        source_format: source,
        output_format: output,
        transforms,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ChannelLayout;

    fn source_24_96() -> PcmFormat {
        PcmFormat::new(96_000, ChannelLayout::Stereo, SampleEncoding::Pcm24LePacked).unwrap()
    }

    fn output_16_48() -> PcmFormat {
        PcmFormat::new(48_000, ChannelLayout::Stereo, SampleEncoding::PcmS16Le).unwrap()
    }

    #[test]
    fn raw_mode_preserves_an_exactly_supported_source_format() {
        let source = source_24_96();
        let caps = OutputCapabilities::new(vec![source]).unwrap();
        let plan = plan_output(source, &caps, FormatRequest::raw()).unwrap();
        assert!(plan.preserves_source_pcm());
        assert!(plan.transforms.is_empty());
        assert_eq!(plan.output_format, source);
    }

    #[test]
    fn raw_mode_rejects_conversion_instead_of_silently_adapting() {
        let source = source_24_96();
        let caps = OutputCapabilities::new(vec![output_16_48()]).unwrap();
        assert_eq!(
            plan_output(source, &caps, FormatRequest::raw()),
            Err(FormatPlanError::SourceFormatNotSupported)
        );
    }

    #[test]
    fn adaptive_mode_keeps_source_format_when_backend_supports_it() {
        let source = source_24_96();
        let caps = OutputCapabilities::new(vec![output_16_48(), source]).unwrap();
        let plan = plan_output(source, &caps, FormatRequest::adaptive()).unwrap();
        assert!(plan.preserves_source_pcm());
    }

    #[test]
    fn adaptive_mode_reports_each_required_conversion() {
        let source = source_24_96();
        let target = output_16_48();
        let caps = OutputCapabilities::new(vec![target]).unwrap();
        let plan = plan_output(source, &caps, FormatRequest::adaptive()).unwrap();
        assert_eq!(plan.output_format, target);
        assert_eq!(
            plan.transforms,
            vec![
                FormatTransform::Resample {
                    from_rate_hz: 96_000,
                    to_rate_hz: 48_000
                },
                FormatTransform::ConvertEncoding {
                    from: SampleEncoding::Pcm24LePacked,
                    to: SampleEncoding::PcmS16Le,
                },
            ]
        );
        assert!(!plan.preserves_source_pcm());
    }

    #[test]
    fn adaptive_mode_never_silently_changes_channel_layout() {
        let source = source_24_96();
        let mono =
            PcmFormat::new(96_000, ChannelLayout::Mono, SampleEncoding::Pcm24LePacked).unwrap();
        let caps = OutputCapabilities::new(vec![mono]).unwrap();
        assert_eq!(
            plan_output(source, &caps, FormatRequest::adaptive()),
            Err(FormatPlanError::NoCompatibleFormat)
        );
    }

    #[test]
    fn custom_mode_requires_a_target_and_backend_support() {
        let source = source_24_96();
        let caps = OutputCapabilities::new(vec![source]).unwrap();
        let missing = FormatRequest {
            mode: PlaybackMode::Custom,
            target: None,
            allow_resampling: true,
            allow_encoding_conversion: true,
        };
        assert_eq!(
            plan_output(source, &caps, missing),
            Err(FormatPlanError::MissingCustomTarget)
        );
        assert_eq!(
            plan_output(source, &caps, FormatRequest::custom(output_16_48())),
            Err(FormatPlanError::TargetFormatNotSupported)
        );
    }

    #[test]
    fn custom_mode_obeys_conversion_permissions() {
        let source = source_24_96();
        let target = output_16_48();
        let caps = OutputCapabilities::new(vec![target]).unwrap();
        let request = FormatRequest {
            mode: PlaybackMode::Custom,
            target: Some(target),
            allow_resampling: false,
            allow_encoding_conversion: true,
        };
        assert_eq!(
            plan_output(source, &caps, request),
            Err(FormatPlanError::ResamplingNotAllowed)
        );
    }

    #[test]
    fn empty_backend_capabilities_are_rejected() {
        assert_eq!(
            OutputCapabilities::new(vec![]),
            Err(FormatPlanError::NoSupportedFormats)
        );
    }
}
