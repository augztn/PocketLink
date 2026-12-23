//! AIFF PCM reader for PocketLink Audio Core.
//!
//! Supports big-endian signed integer PCM at 16, 24 and 32 bits, with the
//! canonical mono/stereo/5.1/7.1 channel order. Samples are byte-swapped into
//! caller-owned little-endian output buffers; no per-read allocation occurs.

use crate::source::{PcmSource, PcmSourceError};
use crate::{ChannelLayout, PcmFormat, PcmFormatError, SampleEncoding};
use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AiffError {
    Truncated(&'static str),
    InvalidContainer(&'static str),
    MissingCommonChunk,
    MissingSoundChunk,
    DuplicateCommonChunk,
    DuplicateSoundChunk,
    UnsupportedCompression,
    UnsupportedChannels(u16),
    UnsupportedBitDepth(u16),
    UnsupportedSampleRate,
    InvalidSoundOffset,
    InvalidPcmFormat(PcmFormatError),
}
impl fmt::Display for AiffError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Truncated(part) => write!(f, "truncated AIFF {part}"),
            Self::InvalidContainer(reason) => write!(f, "invalid AIFF container: {reason}"),
            Self::MissingCommonChunk => write!(f, "AIFF COMM chunk is missing"),
            Self::MissingSoundChunk => write!(f, "AIFF SSND chunk is missing"),
            Self::DuplicateCommonChunk => write!(f, "AIFF contains multiple COMM chunks"),
            Self::DuplicateSoundChunk => write!(f, "AIFF contains multiple SSND chunks"),
            Self::UnsupportedCompression => write!(
                f,
                "AIFF compression is not supported; only uncompressed AIFF is accepted"
            ),
            Self::UnsupportedChannels(channels) => {
                write!(f, "unsupported AIFF channel count: {channels}")
            }
            Self::UnsupportedBitDepth(bits) => write!(f, "unsupported AIFF sample depth: {bits}"),
            Self::UnsupportedSampleRate => write!(f, "unsupported AIFF sample rate"),
            Self::InvalidSoundOffset => write!(f, "AIFF sound offset exceeds SSND payload"),
            Self::InvalidPcmFormat(error) => write!(f, "invalid AIFF PCM format: {error}"),
        }
    }
}
impl std::error::Error for AiffError {}

#[derive(Debug, Clone, Copy)]
pub struct AiffPcmSource<'a> {
    format: PcmFormat,
    data: &'a [u8],
    frames: u64,
    replay_gain_db: Option<f64>,
}
impl<'a> AiffPcmSource<'a> {
    pub fn parse(file: &'a [u8]) -> Result<Self, AiffError> {
        if file.len() < 12 {
            return Err(AiffError::Truncated("FORM header"));
        }
        if &file[..4] != b"FORM" || &file[8..12] != b"AIFF" {
            return Err(AiffError::InvalidContainer("expected FORM/AIFF signature"));
        }
        let form_size = be_u32(file, 4)? as usize;
        let end = 8usize
            .checked_add(form_size)
            .ok_or(AiffError::InvalidContainer("FORM size overflow"))?;
        if end > file.len() || end < 12 {
            return Err(AiffError::Truncated("FORM payload"));
        }

        let mut cursor = 12usize;
        let mut common = None;
        let mut sound = None;
        let mut replay_gain_db = None;
        while cursor < end {
            if end - cursor < 8 {
                return Err(AiffError::Truncated("chunk header"));
            }
            let id = &file[cursor..cursor + 4];
            let size = be_u32(file, cursor + 4)? as usize;
            let start = cursor + 8;
            let finish = start
                .checked_add(size)
                .ok_or(AiffError::InvalidContainer("chunk size overflow"))?;
            if finish > end {
                return Err(AiffError::Truncated("chunk payload"));
            }
            match id {
                b"COMM" => {
                    if common.is_some() {
                        return Err(AiffError::DuplicateCommonChunk);
                    }
                    if size < 18 {
                        return Err(AiffError::Truncated("COMM chunk"));
                    }
                    let channels = be_u16(file, start)?;
                    let frames = be_u32(file, start + 2)? as u64;
                    let bits = be_u16(file, start + 6)?;
                    let rate = extended80_to_u32(&file[start + 8..start + 18])?;
                    let layout = match channels {
                        1 => ChannelLayout::Mono,
                        2 => ChannelLayout::Stereo,
                        6 => ChannelLayout::Surround5_1,
                        8 => ChannelLayout::Surround7_1,
                        other => return Err(AiffError::UnsupportedChannels(other)),
                    };
                    let encoding = match bits {
                        16 => SampleEncoding::PcmS16Le,
                        24 => SampleEncoding::Pcm24LePacked,
                        32 => SampleEncoding::PcmS32Le,
                        other => return Err(AiffError::UnsupportedBitDepth(other)),
                    };
                    let format = PcmFormat::new(rate, layout, encoding)
                        .map_err(AiffError::InvalidPcmFormat)?;
                    common = Some((format, frames));
                }
                b"ID3 " | b"id3 " if replay_gain_db.is_none() => {
                    replay_gain_db = crate::replay_gain::replay_gain_from_id3(
                        &file[start..finish],
                    );
                }
                b"SSND" => {
                    if sound.is_some() {
                        return Err(AiffError::DuplicateSoundChunk);
                    }
                    if size < 8 {
                        return Err(AiffError::Truncated("SSND chunk"));
                    }
                    let offset = be_u32(file, start)? as usize;
                    let data_start = start
                        .checked_add(8)
                        .and_then(|v| v.checked_add(offset))
                        .ok_or(AiffError::InvalidSoundOffset)?;
                    if data_start > finish {
                        return Err(AiffError::InvalidSoundOffset);
                    }
                    sound = Some(data_start..finish);
                }
                _ => {}
            }
            cursor = finish
                .checked_add(size & 1)
                .ok_or(AiffError::InvalidContainer("chunk padding overflow"))?;
            if cursor > end {
                return Err(AiffError::Truncated("chunk padding"));
            }
        }
        let (format, declared_frames) = common.ok_or(AiffError::MissingCommonChunk)?;
        let range = sound.ok_or(AiffError::MissingSoundChunk)?;
        let data = &file[range];
        let frame_bytes = format
            .bytes_per_frame()
            .map_err(AiffError::InvalidPcmFormat)?;
        let expected = usize::try_from(declared_frames)
            .ok()
            .and_then(|n| n.checked_mul(frame_bytes))
            .ok_or(AiffError::InvalidContainer("AIFF frame count overflow"))?;
        if data.len() < expected {
            return Err(AiffError::Truncated("SSND sample data"));
        }
        if data.len() != expected {
            return Err(AiffError::InvalidContainer(
                "SSND sample data length does not match COMM frame count",
            ));
        }
        Ok(Self {
            format,
            data,
            frames: declared_frames,
            replay_gain_db,
        })
    }
    pub const fn format(&self) -> PcmFormat {
        self.format
    }
    pub const fn frame_count(&self) -> u64 {
        self.frames
    }

    pub const fn replay_gain_db(&self) -> Option<f64> {
        self.replay_gain_db
    }
    pub fn into_reader(self) -> AiffPcmReader<'a> {
        AiffPcmReader {
            source: self,
            position: 0,
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct AiffPcmReader<'a> {
    source: AiffPcmSource<'a>,
    position: u64,
}
impl AiffPcmReader<'_> {
    pub const fn replay_gain_db(&self) -> Option<f64> {
        self.source.replay_gain_db()
    }
}

impl PcmSource for AiffPcmReader<'_> {
    fn format(&self) -> PcmFormat {
        self.source.format
    }
    fn total_frames(&self) -> u64 {
        self.source.frames
    }
    fn position_frames(&self) -> u64 {
        self.position
    }
    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        if frame > self.source.frames {
            return Err(PcmSourceError::SeekOutOfRange {
                requested_frame: frame,
                total_frames: self.source.frames,
            });
        }
        self.position = frame;
        Ok(())
    }
    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError> {
        self.source
            .format
            .validate_buffer(destination)
            .map_err(PcmSourceError::InvalidDestination)?;
        let frame_bytes = self
            .source
            .format
            .bytes_per_frame()
            .map_err(|_| PcmSourceError::OffsetOverflow)?;
        let remaining = self.source.frames.saturating_sub(self.position);
        let frames = remaining.min((destination.len() / frame_bytes) as u64) as usize;
        if frames == 0 {
            return Ok(0);
        }
        let start = (self.position as usize)
            .checked_mul(frame_bytes)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let bytes = frames
            .checked_mul(frame_bytes)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let input = &self.source.data[start..start + bytes];
        let sample_bytes = self.source.format.encoding.bytes_per_sample();
        for (src, dst) in input
            .chunks_exact(sample_bytes)
            .zip(destination[..bytes].chunks_exact_mut(sample_bytes))
        {
            for i in 0..sample_bytes {
                dst[i] = src[sample_bytes - 1 - i];
            }
        }
        self.position += frames as u64;
        Ok(frames)
    }
}

fn be_u16(bytes: &[u8], at: usize) -> Result<u16, AiffError> {
    let value = bytes
        .get(at..at + 2)
        .ok_or(AiffError::Truncated("integer"))?;
    Ok(u16::from_be_bytes([value[0], value[1]]))
}
fn be_u32(bytes: &[u8], at: usize) -> Result<u32, AiffError> {
    let value = bytes
        .get(at..at + 4)
        .ok_or(AiffError::Truncated("integer"))?;
    Ok(u32::from_be_bytes([value[0], value[1], value[2], value[3]]))
}
fn extended80_to_u32(bytes: &[u8]) -> Result<u32, AiffError> {
    if bytes.len() != 10 {
        return Err(AiffError::Truncated("80-bit sample rate"));
    }
    let sign_exp = u16::from_be_bytes([bytes[0], bytes[1]]);
    let exponent = sign_exp & 0x7fff;
    let mantissa = u64::from_be_bytes(
        bytes[2..10]
            .try_into()
            .map_err(|_| AiffError::UnsupportedSampleRate)?,
    );
    if sign_exp & 0x8000 != 0 || exponent == 0 || exponent == 0x7fff || mantissa & (1u64 << 63) == 0
    {
        return Err(AiffError::UnsupportedSampleRate);
    }
    let shift = exponent as i32 - 16383 - 63;
    let value = if shift >= 0 {
        let shift = shift as u32;
        let mantissa = mantissa as u128;
        if shift >= 128 || mantissa > (u128::MAX >> shift) {
            return Err(AiffError::UnsupportedSampleRate);
        }
        mantissa << shift
    } else {
        let shift = (-shift) as u32;
        if shift < 64 && (mantissa & ((1u64 << shift) - 1)) != 0 {
            return Err(AiffError::UnsupportedSampleRate);
        }
        if shift >= 128 {
            0
        } else {
            (mantissa as u128) >> shift
        }
    };
    let rate = u32::try_from(value).map_err(|_| AiffError::UnsupportedSampleRate)?;
    if !(8_000..=384_000).contains(&rate) {
        return Err(AiffError::UnsupportedSampleRate);
    }
    Ok(rate)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixture() -> Vec<u8> {
        // 1-channel, 1-frame, 16-bit, 44.1 kHz AIFF.
        let mut v = Vec::new();
        v.extend_from_slice(b"FORM");
        v.extend_from_slice(&48u32.to_be_bytes());
        v.extend_from_slice(b"AIFF");
        v.extend_from_slice(b"COMM");
        v.extend_from_slice(&18u32.to_be_bytes());
        v.extend_from_slice(&1u16.to_be_bytes());
        v.extend_from_slice(&1u32.to_be_bytes());
        v.extend_from_slice(&16u16.to_be_bytes());
        v.extend_from_slice(&[0x40, 0x0e, 0xac, 0x44, 0, 0, 0, 0, 0, 0]);
        v.extend_from_slice(b"SSND");
        v.extend_from_slice(&10u32.to_be_bytes());
        v.extend_from_slice(&0u32.to_be_bytes());
        v.extend_from_slice(&0u32.to_be_bytes());
        v.extend_from_slice(&[0x12, 0x34]);
        v
    }
    #[test]
    fn extracts_track_replay_gain_from_id3_chunk() {
        let mut frame_payload = vec![3];
        frame_payload.extend_from_slice(b"REPLAYGAIN_TRACK_GAIN");
        frame_payload.push(0);
        frame_payload.extend_from_slice(b"-5 dB");
        let frame_size = frame_payload.len();
        let mut id3 = b"ID3".to_vec();
        id3.extend_from_slice(&[4, 0, 0]);
        let tag_size = frame_size + 10;
        id3.extend_from_slice(&[
            ((tag_size >> 21) & 0x7f) as u8,
            ((tag_size >> 14) & 0x7f) as u8,
            ((tag_size >> 7) & 0x7f) as u8,
            (tag_size & 0x7f) as u8,
        ]);
        id3.extend_from_slice(b"TXXX");
        id3.extend_from_slice(&[
            ((frame_size >> 21) & 0x7f) as u8,
            ((frame_size >> 14) & 0x7f) as u8,
            ((frame_size >> 7) & 0x7f) as u8,
            (frame_size & 0x7f) as u8,
            0,
            0,
        ]);
        id3.extend_from_slice(&frame_payload);

        let mut bytes = fixture();
        let mut chunk = b"ID3 ".to_vec();
        chunk.extend_from_slice(&(id3.len() as u32).to_be_bytes());
        chunk.extend_from_slice(&id3);
        if id3.len() % 2 == 1 {
            chunk.push(0);
        }
        bytes.splice(12..12, chunk);
        let form_size = (bytes.len() - 8) as u32;
        bytes[4..8].copy_from_slice(&form_size.to_be_bytes());

        let reader = AiffPcmSource::parse(&bytes).unwrap().into_reader();
        assert_eq!(reader.replay_gain_db(), Some(-5.0));
    }

    #[test]
    fn parses_and_converts_big_endian_pcm_to_little_endian() {
        let bytes = fixture();
        let mut reader = AiffPcmSource::parse(&bytes).unwrap().into_reader();
        assert_eq!(reader.format().sample_rate_hz, 44_100);
        assert_eq!(reader.total_frames(), 1);
        let mut out = [0u8; 2];
        assert_eq!(reader.read_frames(&mut out).unwrap(), 1);
        assert_eq!(out, [0x34, 0x12]);
    }
    #[test]
    fn rejects_missing_odd_chunk_padding() {
        let mut bytes = fixture();
        // Append a one-byte metadata chunk without its required pad byte.
        bytes.extend_from_slice(b"ANNO");
        bytes.extend_from_slice(&1u32.to_be_bytes());
        bytes.push(0xaa);
        bytes[4..8].copy_from_slice(&57u32.to_be_bytes());
        assert!(matches!(
            AiffPcmSource::parse(&bytes),
            Err(AiffError::Truncated("chunk padding"))
        ));
    }

    #[test]
    fn rejects_duplicate_common_chunk() {
        let mut bytes = fixture();
        let common = bytes[12..38].to_vec();
        bytes.splice(38..38, common);
        bytes[4..8].copy_from_slice(&74u32.to_be_bytes());
        assert!(matches!(
            AiffPcmSource::parse(&bytes),
            Err(AiffError::DuplicateCommonChunk)
        ));
    }

    #[test]
    fn rejects_duplicate_sound_chunk() {
        let mut bytes = fixture();
        let sound = bytes[38..56].to_vec();
        bytes.extend_from_slice(&sound);
        bytes[4..8].copy_from_slice(&66u32.to_be_bytes());
        assert!(matches!(
            AiffPcmSource::parse(&bytes),
            Err(AiffError::DuplicateSoundChunk)
        ));
    }

    #[test]
    fn rejects_fractional_sample_rates() {
        let mut bytes = fixture();
        // The least-significant mantissa bit makes 44,100 Hz fractional.
        bytes[37] = 1;
        assert!(matches!(
            AiffPcmSource::parse(&bytes),
            Err(AiffError::UnsupportedSampleRate)
        ));
    }

    #[test]
    fn rejects_non_aiff_signature() {
        assert!(matches!(
            AiffPcmSource::parse(b"RIFFbad!WAVE"),
            Err(AiffError::InvalidContainer(_))
        ));
    }
}
