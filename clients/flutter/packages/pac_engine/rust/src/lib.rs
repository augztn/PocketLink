//! PocketLink Audio Core (PAC).
//!
//! Developed by Augztn.
//!
//! This crate starts with the native PCM contract and output lifecycle. It
//! intentionally contains no platform output backend yet: Android AudioTrack
//! and direct USB UAC are separate implementations to be added behind the
//! same native boundary. PCM remains in native memory and is never transported
//! through Flutter platform channels.

use std::fmt;

/// Supported signed little-endian interleaved PCM encodings.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SampleEncoding {
    PcmS16Le,
    Pcm24LePacked,
    PcmS32Le,
}

impl SampleEncoding {
    pub const fn bytes_per_sample(self) -> usize {
        match self {
            Self::PcmS16Le => 2,
            Self::Pcm24LePacked => 3,
            Self::PcmS32Le => 4,
        }
    }
}

/// A complete interleaved PCM stream format.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PcmFormat {
    pub sample_rate_hz: u32,
    pub channels: u8,
    pub encoding: SampleEncoding,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmFormatError {
    UnsupportedSampleRate(u32),
    UnsupportedChannelCount(u8),
    FrameSizeOverflow,
    PartialFrame { buffer_bytes: usize, frame_bytes: usize },
}

impl fmt::Display for PcmFormatError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedSampleRate(rate) => {
                write!(f, "unsupported PCM sample rate: {rate} Hz")
            }
            Self::UnsupportedChannelCount(channels) => {
                write!(f, "unsupported PCM channel count: {channels}")
            }
            Self::FrameSizeOverflow => write!(f, "PCM frame size overflow"),
            Self::PartialFrame { buffer_bytes, frame_bytes } => write!(
                f,
                "PCM buffer length {buffer_bytes} is not aligned to {frame_bytes}-byte frames"
            ),
        }
    }
}

impl std::error::Error for PcmFormatError {}

impl PcmFormat {
    pub fn new(
        sample_rate_hz: u32,
        channels: u8,
        encoding: SampleEncoding,
    ) -> Result<Self, PcmFormatError> {
        if !(8_000..=384_000).contains(&sample_rate_hz) {
            return Err(PcmFormatError::UnsupportedSampleRate(sample_rate_hz));
        }
        if !matches!(channels, 1 | 2 | 6 | 8) {
            return Err(PcmFormatError::UnsupportedChannelCount(channels));
        }
        let format = Self { sample_rate_hz, channels, encoding };
        format.bytes_per_frame()?;
        Ok(format)
    }

    pub fn bytes_per_frame(self) -> Result<usize, PcmFormatError> {
        self.encoding
            .bytes_per_sample()
            .checked_mul(self.channels as usize)
            .ok_or(PcmFormatError::FrameSizeOverflow)
    }

    pub fn validate_buffer(self, pcm: &[u8]) -> Result<(), PcmFormatError> {
        let frame_bytes = self.bytes_per_frame()?;
        if pcm.len() % frame_bytes != 0 {
            return Err(PcmFormatError::PartialFrame {
                buffer_bytes: pcm.len(),
                frame_bytes,
            });
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EngineState {
    Stopped,
    Ready,
    Playing,
    Paused,
}

/// Native output boundary. Implementations must consume the provided slice
/// synchronously or copy it into their own bounded native queue before return.
pub trait PcmOutputBackend {
    fn backend_name(&self) -> &'static str;
    fn start(&mut self, format: PcmFormat) -> Result<(), String>;
    fn write(&mut self, pcm: &[u8]) -> Result<(), String>;
    fn play(&mut self) -> Result<(), String>;
    fn pause(&mut self) -> Result<(), String>;
    fn flush(&mut self) -> Result<(), String>;
    fn stop(&mut self) -> Result<(), String>;
}

/// Output lifecycle owner. Decoding, queueing and source resolution are
/// separate native subsystems and are not implemented by this scaffold.
pub struct AudioCore<B: PcmOutputBackend> {
    backend: B,
    state: EngineState,
    format: Option<PcmFormat>,
}

impl<B: PcmOutputBackend> AudioCore<B> {
    pub fn new(backend: B) -> Self {
        Self { backend, state: EngineState::Stopped, format: None }
    }

    pub fn state(&self) -> EngineState {
        self.state
    }

    pub fn active_format(&self) -> Option<PcmFormat> {
        self.format
    }

    pub fn backend_name(&self) -> &'static str {
        self.backend.backend_name()
    }

    pub fn prepare(&mut self, format: PcmFormat) -> Result<(), String> {
        self.state = EngineState::Stopped;
        self.format = None;
        if let Err(start_error) = self.backend.start(format) {
            let cleanup = self.backend.stop();
            return Err(match cleanup {
                Ok(()) => start_error,
                Err(cleanup_error) => {
                    format!("{start_error}; output cleanup also failed: {cleanup_error}")
                }
            });
        }
        self.format = Some(format);
        self.state = EngineState::Ready;
        Ok(())
    }

    pub fn write_pcm(&mut self, pcm: &[u8]) -> Result<(), String> {
        if !matches!(self.state, EngineState::Ready | EngineState::Playing) {
            return Err("PAC output must be prepared before PCM is written".into());
        }
        self.format
            .ok_or_else(|| "PAC has no active PCM format".to_string())?
            .validate_buffer(pcm)
            .map_err(|error| error.to_string())?;
        self.backend.write(pcm)
    }

    pub fn play(&mut self) -> Result<(), String> {
        if !matches!(self.state, EngineState::Ready | EngineState::Paused) {
            return Err("PAC output is not ready to play".into());
        }
        self.backend.play()?;
        self.state = EngineState::Playing;
        Ok(())
    }

    pub fn pause(&mut self) -> Result<(), String> {
        if self.state != EngineState::Playing {
            return Ok(());
        }
        self.backend.pause()?;
        self.state = EngineState::Paused;
        Ok(())
    }

    pub fn flush(&mut self) -> Result<(), String> {
        if self.state == EngineState::Stopped {
            return Ok(());
        }
        self.backend.flush()?;
        self.state = EngineState::Ready;
        Ok(())
    }

    pub fn stop(&mut self) -> Result<(), String> {
        let result = self.backend.stop();
        self.state = EngineState::Stopped;
        self.format = None;
        result
    }

    pub fn into_backend(self) -> B {
        self.backend
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct FakeOutput {
        state: &'static str,
        fail_start: bool,
        stop_calls: usize,
        writes: usize,
    }

    impl PcmOutputBackend for FakeOutput {
        fn backend_name(&self) -> &'static str { "fake" }
        fn start(&mut self, _format: PcmFormat) -> Result<(), String> {
            if self.fail_start { return Err("start failed".into()); }
            self.state = "started";
            Ok(())
        }
        fn write(&mut self, _pcm: &[u8]) -> Result<(), String> {
            self.writes += 1;
            Ok(())
        }
        fn play(&mut self) -> Result<(), String> { self.state = "playing"; Ok(()) }
        fn pause(&mut self) -> Result<(), String> { self.state = "paused"; Ok(()) }
        fn flush(&mut self) -> Result<(), String> { self.state = "flushed"; Ok(()) }
        fn stop(&mut self) -> Result<(), String> {
            self.stop_calls += 1;
            self.state = "stopped";
            Ok(())
        }
    }

    fn stereo_24_96() -> PcmFormat {
        PcmFormat::new(96_000, 2, SampleEncoding::Pcm24LePacked).unwrap()
    }

    #[test]
    fn packed_24_bit_frame_alignment_is_exact() {
        let format = stereo_24_96();
        assert_eq!(format.bytes_per_frame().unwrap(), 6);
        assert!(format.validate_buffer(&[0; 600]).is_ok());
        assert!(matches!(
            format.validate_buffer(&[0; 601]),
            Err(PcmFormatError::PartialFrame { .. })
        ));
    }

    #[test]
    fn invalid_rates_and_channel_layouts_are_rejected() {
        assert_eq!(
            PcmFormat::new(7_999, 2, SampleEncoding::PcmS16Le),
            Err(PcmFormatError::UnsupportedSampleRate(7_999))
        );
        assert_eq!(
            PcmFormat::new(48_000, 3, SampleEncoding::PcmS16Le),
            Err(PcmFormatError::UnsupportedChannelCount(3))
        );
    }

    #[test]
    fn lifecycle_and_pcm_write_validation() {
        let mut core = AudioCore::new(FakeOutput::default());
        assert!(core.write_pcm(&[0; 4]).is_err());
        core.prepare(PcmFormat::new(48_000, 2, SampleEncoding::PcmS16Le).unwrap()).unwrap();
        assert_eq!(core.state(), EngineState::Ready);
        assert!(core.write_pcm(&[0; 3]).is_err());
        core.write_pcm(&[0; 8]).unwrap();
        core.play().unwrap();
        assert_eq!(core.state(), EngineState::Playing);
        core.pause().unwrap();
        assert_eq!(core.state(), EngineState::Paused);
        core.play().unwrap();
        core.flush().unwrap();
        assert_eq!(core.state(), EngineState::Ready);
        core.stop().unwrap();
        assert_eq!(core.state(), EngineState::Stopped);
        assert_eq!(core.active_format(), None);
        let backend = core.into_backend();
        assert_eq!(backend.writes, 1);
        assert_eq!(backend.stop_calls, 1);
    }

    #[test]
    fn failed_prepare_cleans_up_backend_and_keeps_stopped_state() {
        let backend = FakeOutput { fail_start: true, ..FakeOutput::default() };
        let mut core = AudioCore::new(backend);
        assert!(core.prepare(stereo_24_96()).is_err());
        assert_eq!(core.state(), EngineState::Stopped);
        assert_eq!(core.active_format(), None);
        assert_eq!(core.into_backend().stop_calls, 1);
    }
}
