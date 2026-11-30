//! Container and codec dispatch for PocketLink Audio Core.
//!
//! The registry is intentionally explicit: a format is reported as supported
//! only when a concrete source implementation can open it. New decoders should
//! be added as independent source variants without changing the PCM pipeline.

use crate::aiff::{AiffError, AiffPcmReader, AiffPcmSource};
use crate::source::{PcmSource, PcmSourceError};
use crate::wav::{WavError, WavPcmReader, WavPcmSource};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AudioOpenError {
    UnsupportedContainer,
    Wav(WavError),
    Aiff(AiffError),
}

impl std::fmt::Display for AudioOpenError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::UnsupportedContainer => write!(f, "unsupported audio container; no PAC decoder is registered"),
            Self::Wav(error) => write!(f, "WAVE decoder rejected the source: {error}"),
            Self::Aiff(error) => write!(f, "AIFF decoder rejected the source: {error}"),
        }
    }
}

impl std::error::Error for AudioOpenError {}

/// An opened source backed by a registered PAC container/codec reader.
pub enum AudioSource<'a> {
    Wav(WavPcmReader<'a>),
    Aiff(AiffPcmReader<'a>),
}

impl AudioSource<'_> {
    pub fn container_name(&self) -> &'static str {
        match self {
            Self::Wav(_) => "RIFF/WAVE",
            Self::Aiff(_) => "FORM/AIFF",
        }
    }
}

impl PcmSource for AudioSource<'_> {
    fn format(&self) -> crate::PcmFormat {
        match self {
            Self::Wav(source) => source.format(),
            Self::Aiff(source) => source.format(),
        }
    }

    fn total_frames(&self) -> u64 {
        match self {
            Self::Wav(source) => source.total_frames(),
            Self::Aiff(source) => source.total_frames(),
        }
    }

    fn position_frames(&self) -> u64 {
        match self {
            Self::Wav(source) => source.position_frames(),
            Self::Aiff(source) => source.position_frames(),
        }
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        match self {
            Self::Wav(source) => source.seek_frame(frame),
            Self::Aiff(source) => source.seek_frame(frame),
        }
    }

    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError> {
        match self {
            Self::Wav(source) => source.read_frames(destination),
            Self::Aiff(source) => source.read_frames(destination),
        }
    }
}

/// Open audio using signature-based dispatch. File extensions are deliberately
/// not trusted for decoder selection. Only registered and implemented formats
/// are accepted; unknown formats fail closed instead of being misidentified.
pub fn open_audio(bytes: &[u8]) -> Result<AudioSource<'_>, AudioOpenError> {
    if bytes.starts_with(b"FORM") && bytes.get(8..12) == Some(&b"AIFF"[..]) {
        let source = AiffPcmSource::parse(bytes).map_err(AudioOpenError::Aiff)?;
        return Ok(AudioSource::Aiff(source.into_reader()));
    }
    if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(&b"WAVE"[..]) {
        let source = WavPcmSource::parse(bytes).map_err(AudioOpenError::Wav)?;
        return Ok(AudioSource::Wav(source.into_reader()));
    }
    Err(AudioOpenError::UnsupportedContainer)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ChannelLayout, SampleEncoding};

    fn pcm_wav() -> Vec<u8> {
        let samples = [0x34u8, 0x12, 0xcc, 0xed];
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&40u32.to_le_bytes());
        bytes.extend_from_slice(b"WAVEfmt ");
        bytes.extend_from_slice(&16u32.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&2u16.to_le_bytes());
        bytes.extend_from_slice(&48_000u32.to_le_bytes());
        bytes.extend_from_slice(&192_000u32.to_le_bytes());
        bytes.extend_from_slice(&4u16.to_le_bytes());
        bytes.extend_from_slice(&16u16.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&(samples.len() as u32).to_le_bytes());
        bytes.extend_from_slice(&samples);
        bytes
    }

    #[test]
    fn dispatches_wav_by_signature_and_exposes_pcm_source_contract() {
        let bytes = pcm_wav();
        let mut source = open_audio(&bytes).unwrap();
        assert_eq!(source.container_name(), "RIFF/WAVE");
        assert_eq!(source.format().sample_rate_hz, 48_000);
        assert_eq!(source.format().channel_layout, ChannelLayout::Stereo);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
        assert_eq!(source.total_frames(), 1);

        let mut output = [0u8; 4];
        assert_eq!(source.read_frames(&mut output).unwrap(), 1);
        assert_eq!(output, [0x34, 0x12, 0xcc, 0xed]);
    }

    #[test]
    fn dispatches_aiff_by_signature() {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"FORM");
        bytes.extend_from_slice(&48u32.to_be_bytes());
        bytes.extend_from_slice(b"AIFFCOMM");
        bytes.extend_from_slice(&18u32.to_be_bytes());
        bytes.extend_from_slice(&1u16.to_be_bytes());
        bytes.extend_from_slice(&1u32.to_be_bytes());
        bytes.extend_from_slice(&16u16.to_be_bytes());
        bytes.extend_from_slice(&[0x40, 0x0e, 0xac, 0x44, 0, 0, 0, 0, 0, 0]);
        bytes.extend_from_slice(b"SSND");
        bytes.extend_from_slice(&10u32.to_be_bytes());
        bytes.extend_from_slice(&0u32.to_be_bytes());
        bytes.extend_from_slice(&0u32.to_be_bytes());
        bytes.extend_from_slice(&[0x12, 0x34]);

        let mut source = open_audio(&bytes).unwrap();
        assert_eq!(source.container_name(), "FORM/AIFF");
        let mut pcm = [0u8; 2];
        assert_eq!(source.read_frames(&mut pcm).unwrap(), 1);
        assert_eq!(pcm, [0x34, 0x12]);
    }

    #[test]
    fn rejects_unknown_containers_instead_of_guessing_from_extensions() {
        assert!(matches!(
            open_audio(b"fLaC\0\0\00"),
            Err(AudioOpenError::UnsupportedContainer)
        ));
    }

    #[test]
    fn reports_malformed_wav_as_a_decoder_error() {
        assert!(matches!(
            open_audio(b"RIFFbad!WAVE"),
            Err(AudioOpenError::Wav(_))
        ));
    }
}
