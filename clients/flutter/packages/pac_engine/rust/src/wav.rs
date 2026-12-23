//! Clean-room RIFF/WAVE PCM source parser for PocketLink Audio Core.
//!
//! This module validates container metadata and borrows the PCM payload from
//! the caller's input buffer. It performs no allocation and does not decode or
//! resample samples. The caller owns the input bytes for the source lifetime.

use crate::{ChannelLayout, PcmFormat, PcmFormatError, SampleEncoding};
use std::fmt;
use std::io::{Read, Seek, SeekFrom};

const RIFF_HEADER_BYTES: usize = 12;
const CHUNK_HEADER_BYTES: usize = 8;
const WAVE_FORMAT_PCM: u16 = 0x0001;
const WAVE_FORMAT_EXTENSIBLE: u16 = 0xfffe;
const PCM_SUBFORMAT_GUID: [u8; 16] = [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71,
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WavError {
    Truncated(&'static str),
    InvalidContainer(&'static str),
    MissingFormatChunk,
    MissingDataChunk,
    DuplicateFormatChunk,
    UnsupportedEncoding(u16),
    UnsupportedBitDepth(u16),
    UnsupportedChannelCount(u16),
    UnsupportedChannelMask(u32),
    UnsupportedValidBits {
        valid_bits: u16,
        container_bits: u16,
    },
    InvalidExtensibleFormat,
    InvalidBlockAlign {
        expected: u16,
        actual: u16,
    },
    InvalidByteRate {
        expected: u32,
        actual: u32,
    },
    EmptyPcmData,
    PartialPcmFrame {
        data_bytes: u64,
        frame_bytes: usize,
    },
    InvalidPcmFormat(PcmFormatError),
    Io(String),
}

impl fmt::Display for WavError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Truncated(part) => write!(f, "truncated WAVE {part}"),
            Self::InvalidContainer(reason) => write!(f, "invalid RIFF/WAVE container: {reason}"),
            Self::MissingFormatChunk => write!(f, "WAVE file has no fmt chunk"),
            Self::MissingDataChunk => write!(f, "WAVE file has no data chunk"),
            Self::DuplicateFormatChunk => write!(f, "WAVE file contains multiple fmt chunks"),
            Self::UnsupportedEncoding(tag) => write!(f, "unsupported WAVE encoding tag: 0x{tag:04x}"),
            Self::UnsupportedBitDepth(bits) => write!(f, "unsupported WAVE PCM bit depth: {bits}"),
            Self::UnsupportedChannelCount(channels) => write!(f, "unsupported WAVE channel count: {channels}"),
            Self::UnsupportedChannelMask(mask) => write!(f, "unsupported WAVE channel mask: 0x{mask:08x}"),
            Self::UnsupportedValidBits { valid_bits, container_bits } => write!(
                f,
                "WAVE valid bits ({valid_bits}) do not match supported container bits ({container_bits})"
            ),
            Self::InvalidExtensibleFormat => write!(f, "invalid WAVE_FORMAT_EXTENSIBLE metadata"),
            Self::InvalidBlockAlign { expected, actual } => write!(
                f,
                "WAVE block alignment is {actual} bytes; expected {expected}"
            ),
            Self::InvalidByteRate { expected, actual } => write!(
                f,
                "WAVE byte rate is {actual}; expected {expected}"
            ),
            Self::EmptyPcmData => write!(f, "WAVE PCM data chunk is empty"),
            Self::PartialPcmFrame { data_bytes, frame_bytes } => write!(
                f,
                "WAVE data length {data_bytes} is not aligned to {frame_bytes}-byte PCM frames"
            ),
            Self::InvalidPcmFormat(error) => write!(f, "invalid WAVE PCM format: {error}"),
            Self::Io(error) => write!(f, "WAVE source I/O failed: {error}"),
        }
    }
}

impl std::error::Error for WavError {}

#[derive(Debug, Clone, Copy)]
struct FormatChunk {
    format: PcmFormat,
    block_align: u16,
    byte_rate: u32,
}

/// Parsed, uncompressed WAVE PCM source. The sample data remains borrowed from
/// the original file buffer; no PCM payload copy is made by this parser.
#[derive(Debug, Clone, Copy)]
pub struct WavPcmSource<'a> {
    format: PcmFormat,
    pcm_data: &'a [u8],
    frame_count: u64,
    replay_gain_db: Option<f64>,
}

impl<'a> WavPcmSource<'a> {
    pub fn parse(file: &'a [u8]) -> Result<Self, WavError> {
        if file.len() < RIFF_HEADER_BYTES {
            return Err(WavError::Truncated("RIFF header"));
        }
        if &file[0..4] != b"RIFF" || &file[8..12] != b"WAVE" {
            return Err(WavError::InvalidContainer("expected RIFF/WAVE signature"));
        }

        let riff_size = read_u32(file, 4)?;
        if riff_size < 4 {
            return Err(WavError::InvalidContainer(
                "RIFF size is smaller than the WAVE form type",
            ));
        }
        let riff_end = 8usize
            .checked_add(riff_size as usize)
            .ok_or(WavError::InvalidContainer("RIFF size overflow"))?;
        if riff_end > file.len() {
            return Err(WavError::Truncated("RIFF payload"));
        }

        let mut cursor = RIFF_HEADER_BYTES;
        let mut format_chunk: Option<FormatChunk> = None;
        let mut data_range: Option<std::ops::Range<usize>> = None;
        let mut replay_gain_db = None;

        while cursor < riff_end {
            if riff_end - cursor < CHUNK_HEADER_BYTES {
                return Err(WavError::Truncated("chunk header"));
            }
            let chunk_id = &file[cursor..cursor + 4];
            let chunk_size = read_u32(file, cursor + 4)? as usize;
            let payload_start = cursor + CHUNK_HEADER_BYTES;
            let payload_end = payload_start
                .checked_add(chunk_size)
                .ok_or(WavError::InvalidContainer("chunk size overflow"))?;
            if payload_end > riff_end {
                return Err(WavError::Truncated("chunk payload"));
            }

            match chunk_id {
                b"fmt " => {
                    if format_chunk.is_some() {
                        return Err(WavError::DuplicateFormatChunk);
                    }
                    format_chunk = Some(parse_format_chunk(&file[payload_start..payload_end])?);
                }
                b"data" if data_range.is_none() => {
                    data_range = Some(payload_start..payload_end);
                }
                b"id3 " | b"ID3 " if replay_gain_db.is_none() => {
                    replay_gain_db = crate::replay_gain::replay_gain_from_id3(
                        &file[payload_start..payload_end],
                    );
                }
                _ => {}
            }

            let padded_end = payload_end
                .checked_add(chunk_size & 1)
                .ok_or(WavError::InvalidContainer("chunk padding overflow"))?;
            if padded_end > riff_end {
                return Err(WavError::Truncated("chunk padding"));
            }
            cursor = padded_end;
        }

        let format_chunk = format_chunk.ok_or(WavError::MissingFormatChunk)?;
        let data_range = data_range.ok_or(WavError::MissingDataChunk)?;
        let pcm_data = &file[data_range];
        if pcm_data.is_empty() {
            return Err(WavError::EmptyPcmData);
        }

        let frame_bytes = format_chunk
            .format
            .bytes_per_frame()
            .map_err(WavError::InvalidPcmFormat)?;
        if pcm_data.len() % frame_bytes != 0 {
            return Err(WavError::PartialPcmFrame {
                data_bytes: pcm_data.len() as u64,
                frame_bytes,
            });
        }
        let expected_align = u16::try_from(frame_bytes).map_err(|_| {
            WavError::InvalidContainer("PCM frame size exceeds WAVE block alignment")
        })?;
        if format_chunk.block_align != expected_align {
            return Err(WavError::InvalidBlockAlign {
                expected: expected_align,
                actual: format_chunk.block_align,
            });
        }
        let expected_byte_rate = format_chunk
            .format
            .sample_rate_hz
            .checked_mul(expected_align as u32)
            .ok_or(WavError::InvalidContainer("WAVE byte rate overflow"))?;
        if format_chunk.byte_rate != expected_byte_rate {
            return Err(WavError::InvalidByteRate {
                expected: expected_byte_rate,
                actual: format_chunk.byte_rate,
            });
        }

        Ok(Self {
            format: format_chunk.format,
            pcm_data,
            frame_count: (pcm_data.len() / frame_bytes) as u64,
            replay_gain_db,
        })
    }

    pub const fn format(&self) -> PcmFormat {
        self.format
    }

    pub const fn frame_count(&self) -> u64 {
        self.frame_count
    }

    pub const fn replay_gain_db(&self) -> Option<f64> {
        self.replay_gain_db
    }

    pub const fn pcm_data(&self) -> &'a [u8] {
        self.pcm_data
    }

    pub fn duration_nanos(&self) -> u128 {
        (self.frame_count as u128 * 1_000_000_000u128) / self.format.sample_rate_hz as u128
    }
}

/// Seekable, allocation-free reader over a parsed WAVE PCM source.
#[derive(Debug, Clone, Copy)]
pub struct WavPcmReader<'a> {
    source: WavPcmSource<'a>,
    position_frames: u64,
}

impl<'a> WavPcmSource<'a> {
    pub fn into_reader(self) -> WavPcmReader<'a> {
        WavPcmReader {
            source: self,
            position_frames: 0,
        }
    }
}

impl WavPcmReader<'_> {
    pub const fn replay_gain_db(&self) -> Option<f64> {
        self.source.replay_gain_db()
    }
}

impl crate::source::PcmSource for WavPcmReader<'_> {
    fn format(&self) -> PcmFormat {
        self.source.format
    }

    fn total_frames(&self) -> u64 {
        self.source.frame_count
    }

    fn position_frames(&self) -> u64 {
        self.position_frames
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), crate::source::PcmSourceError> {
        if frame > self.source.frame_count {
            return Err(crate::source::PcmSourceError::SeekOutOfRange {
                requested_frame: frame,
                total_frames: self.source.frame_count,
            });
        }
        self.position_frames = frame;
        Ok(())
    }

    fn read_frames(
        &mut self,
        destination: &mut [u8],
    ) -> Result<usize, crate::source::PcmSourceError> {
        let frame_bytes = self
            .source
            .format
            .bytes_per_frame()
            .map_err(crate::source::PcmSourceError::InvalidDestination)?;
        if destination.len() % frame_bytes != 0 {
            return Err(crate::source::PcmSourceError::InvalidDestination(
                PcmFormatError::PartialFrame {
                    buffer_bytes: destination.len(),
                    frame_bytes,
                },
            ));
        }

        let requested_frames = destination.len() / frame_bytes;
        let remaining_frames = self.source.frame_count - self.position_frames;
        let frames_to_read = (requested_frames as u64).min(remaining_frames) as usize;
        let bytes_to_read = frames_to_read
            .checked_mul(frame_bytes)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        let start_frame = usize::try_from(self.position_frames)
            .map_err(|_| crate::source::PcmSourceError::OffsetOverflow)?;
        let start_byte = start_frame
            .checked_mul(frame_bytes)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        let end_byte = start_byte
            .checked_add(bytes_to_read)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        let source_bytes = self
            .source
            .pcm_data
            .get(start_byte..end_byte)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;

        destination[..bytes_to_read].copy_from_slice(source_bytes);
        self.position_frames += frames_to_read as u64;
        Ok(frames_to_read)
    }
}

/// Streaming WAVE reader for files, SAF-backed readers and other seekable inputs.
/// Metadata parsing uses a fixed-size stack buffer; PCM is read only when the
/// producer worker requests frames, so large files are not loaded into memory.
pub struct SeekableWavReader<R> {
    reader: R,
    format: PcmFormat,
    data_start: u64,
    frame_count: u64,
    position_frames: u64,
}

impl<R: Read + Seek> SeekableWavReader<R> {
    pub fn open(mut reader: R) -> Result<Self, WavError> {
        let file_len = reader
            .seek(SeekFrom::End(0))
            .map_err(|error| WavError::Io(error.to_string()))?;
        if file_len < RIFF_HEADER_BYTES as u64 {
            return Err(WavError::Truncated("RIFF header"));
        }

        reader
            .seek(SeekFrom::Start(0))
            .map_err(|error| WavError::Io(error.to_string()))?;
        let mut header = [0u8; RIFF_HEADER_BYTES];
        reader
            .read_exact(&mut header)
            .map_err(|error| WavError::Io(error.to_string()))?;
        if &header[0..4] != b"RIFF" || &header[8..12] != b"WAVE" {
            return Err(WavError::InvalidContainer("expected RIFF/WAVE signature"));
        }

        let riff_size = u32::from_le_bytes([header[4], header[5], header[6], header[7]]);
        if riff_size < 4 {
            return Err(WavError::InvalidContainer(
                "RIFF size is smaller than the WAVE form type",
            ));
        }
        let riff_end = 8u64
            .checked_add(riff_size as u64)
            .ok_or(WavError::InvalidContainer("RIFF size overflow"))?;
        if riff_end > file_len {
            return Err(WavError::Truncated("RIFF payload"));
        }

        let mut cursor = RIFF_HEADER_BYTES as u64;
        let mut format_chunk: Option<FormatChunk> = None;
        let mut data_range: Option<(u64, u64)> = None;

        while cursor < riff_end {
            if riff_end - cursor < CHUNK_HEADER_BYTES as u64 {
                return Err(WavError::Truncated("chunk header"));
            }
            reader
                .seek(SeekFrom::Start(cursor))
                .map_err(|error| WavError::Io(error.to_string()))?;
            let mut chunk_header = [0u8; CHUNK_HEADER_BYTES];
            reader
                .read_exact(&mut chunk_header)
                .map_err(|error| WavError::Io(error.to_string()))?;
            let chunk_size = u32::from_le_bytes([
                chunk_header[4],
                chunk_header[5],
                chunk_header[6],
                chunk_header[7],
            ]) as u64;
            let payload_start = cursor + CHUNK_HEADER_BYTES as u64;
            let payload_end = payload_start
                .checked_add(chunk_size)
                .ok_or(WavError::InvalidContainer("chunk size overflow"))?;
            if payload_end > riff_end {
                return Err(WavError::Truncated("chunk payload"));
            }

            match &chunk_header[0..4] {
                b"fmt " => {
                    if format_chunk.is_some() {
                        return Err(WavError::DuplicateFormatChunk);
                    }
                    if chunk_size > 4096 {
                        return Err(WavError::InvalidContainer(
                            "fmt chunk exceeds 4096-byte parser limit",
                        ));
                    }
                    let mut fmt_bytes = [0u8; 4096];
                    reader
                        .seek(SeekFrom::Start(payload_start))
                        .map_err(|error| WavError::Io(error.to_string()))?;
                    let fmt_len = chunk_size as usize;
                    reader
                        .read_exact(&mut fmt_bytes[..fmt_len])
                        .map_err(|error| WavError::Io(error.to_string()))?;
                    format_chunk = Some(parse_format_chunk(&fmt_bytes[..fmt_len])?);
                }
                b"data" if data_range.is_none() => {
                    data_range = Some((payload_start, chunk_size));
                }
                _ => {}
            }

            let padded_end = payload_end
                .checked_add(chunk_size & 1)
                .ok_or(WavError::InvalidContainer("chunk padding overflow"))?;
            if padded_end > riff_end {
                return Err(WavError::Truncated("chunk padding"));
            }
            cursor = padded_end;
        }

        let format_chunk = format_chunk.ok_or(WavError::MissingFormatChunk)?;
        let (data_start, data_bytes) = data_range.ok_or(WavError::MissingDataChunk)?;
        if data_bytes == 0 {
            return Err(WavError::EmptyPcmData);
        }
        let frame_bytes = format_chunk
            .format
            .bytes_per_frame()
            .map_err(WavError::InvalidPcmFormat)?;
        if data_bytes % frame_bytes as u64 != 0 {
            return Err(WavError::PartialPcmFrame {
                data_bytes,
                frame_bytes,
            });
        }
        let expected_align = u16::try_from(frame_bytes).map_err(|_| {
            WavError::InvalidContainer("PCM frame size exceeds WAVE block alignment")
        })?;
        if format_chunk.block_align != expected_align {
            return Err(WavError::InvalidBlockAlign {
                expected: expected_align,
                actual: format_chunk.block_align,
            });
        }
        let expected_byte_rate = format_chunk
            .format
            .sample_rate_hz
            .checked_mul(expected_align as u32)
            .ok_or(WavError::InvalidContainer("WAVE byte rate overflow"))?;
        if format_chunk.byte_rate != expected_byte_rate {
            return Err(WavError::InvalidByteRate {
                expected: expected_byte_rate,
                actual: format_chunk.byte_rate,
            });
        }

        reader
            .seek(SeekFrom::Start(data_start))
            .map_err(|error| WavError::Io(error.to_string()))?;
        Ok(Self {
            reader,
            format: format_chunk.format,
            data_start,
            frame_count: data_bytes / frame_bytes as u64,
            position_frames: 0,
        })
    }
}

impl<R: Read + Seek> crate::source::PcmSource for SeekableWavReader<R> {
    fn format(&self) -> PcmFormat {
        self.format
    }

    fn total_frames(&self) -> u64 {
        self.frame_count
    }

    fn position_frames(&self) -> u64 {
        self.position_frames
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), crate::source::PcmSourceError> {
        if frame > self.frame_count {
            return Err(crate::source::PcmSourceError::SeekOutOfRange {
                requested_frame: frame,
                total_frames: self.frame_count,
            });
        }
        let frame_bytes = self
            .format
            .bytes_per_frame()
            .map_err(crate::source::PcmSourceError::InvalidDestination)?;
        let byte_offset = frame
            .checked_mul(frame_bytes as u64)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        let absolute = self
            .data_start
            .checked_add(byte_offset)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        self.reader
            .seek(SeekFrom::Start(absolute))
            .map_err(|error| crate::source::PcmSourceError::Io(error.to_string()))?;
        self.position_frames = frame;
        Ok(())
    }

    fn read_frames(
        &mut self,
        destination: &mut [u8],
    ) -> Result<usize, crate::source::PcmSourceError> {
        let frame_bytes = self
            .format
            .bytes_per_frame()
            .map_err(crate::source::PcmSourceError::InvalidDestination)?;
        if destination.len() % frame_bytes != 0 {
            return Err(crate::source::PcmSourceError::InvalidDestination(
                PcmFormatError::PartialFrame {
                    buffer_bytes: destination.len(),
                    frame_bytes,
                },
            ));
        }
        let requested_frames = destination.len() / frame_bytes;
        let remaining_frames = self.frame_count - self.position_frames;
        let frames_to_read = (requested_frames as u64).min(remaining_frames) as usize;
        let bytes_to_read = frames_to_read
            .checked_mul(frame_bytes)
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        if bytes_to_read == 0 {
            return Ok(0);
        }
        let read_start = self
            .data_start
            .checked_add(
                self.position_frames
                    .checked_mul(frame_bytes as u64)
                    .ok_or(crate::source::PcmSourceError::OffsetOverflow)?,
            )
            .ok_or(crate::source::PcmSourceError::OffsetOverflow)?;
        if let Err(read_error) = self.reader.read_exact(&mut destination[..bytes_to_read]) {
            // Read::read_exact may consume a prefix before failing. Restore the
            // underlying cursor so a transient I/O error cannot silently shift
            // every subsequent frame in the stream.
            return match self.reader.seek(SeekFrom::Start(read_start)) {
                Ok(_) => Err(crate::source::PcmSourceError::Io(read_error.to_string())),
                Err(restore_error) => Err(crate::source::PcmSourceError::Io(format!(
                    "PCM read failed ({read_error}); restoring source position also failed ({restore_error})"
                ))),
            };
        }
        self.position_frames += frames_to_read as u64;
        Ok(frames_to_read)
    }
}

fn parse_format_chunk(bytes: &[u8]) -> Result<FormatChunk, WavError> {
    if bytes.len() < 16 {
        return Err(WavError::Truncated("fmt chunk"));
    }

    let format_tag = read_u16(bytes, 0)?;
    let channels = read_u16(bytes, 2)?;
    let sample_rate = read_u32(bytes, 4)?;
    let byte_rate = read_u32(bytes, 8)?;
    let block_align = read_u16(bytes, 12)?;
    let container_bits = read_u16(bytes, 14)?;

    let (valid_bits, channel_mask) = match format_tag {
        WAVE_FORMAT_PCM => (container_bits, None),
        WAVE_FORMAT_EXTENSIBLE => {
            if bytes.len() < 40 {
                return Err(WavError::InvalidExtensibleFormat);
            }
            let extension_size = read_u16(bytes, 16)?;
            if extension_size < 22 || bytes.len() < 18 + extension_size as usize {
                return Err(WavError::InvalidExtensibleFormat);
            }
            let valid_bits = read_u16(bytes, 18)?;
            let channel_mask = read_u32(bytes, 20)?;
            let subformat = &bytes[24..40];
            if subformat != PCM_SUBFORMAT_GUID {
                return Err(WavError::UnsupportedEncoding(read_u16(subformat, 0)?));
            }
            (valid_bits, Some(channel_mask))
        }
        other => return Err(WavError::UnsupportedEncoding(other)),
    };

    if valid_bits != container_bits {
        return Err(WavError::UnsupportedValidBits {
            valid_bits,
            container_bits,
        });
    }

    let channel_layout = match (channels, channel_mask) {
        (1, None) | (1, Some(0x0000_0004)) => ChannelLayout::Mono,
        (2, None) | (2, Some(0x0000_0003)) => ChannelLayout::Stereo,
        (6, Some(0x0000_003f)) => ChannelLayout::Surround5_1,
        (8, Some(0x0000_063f)) => ChannelLayout::Surround7_1,
        (1 | 2 | 6 | 8, Some(mask)) => return Err(WavError::UnsupportedChannelMask(mask)),
        (other, _) => return Err(WavError::UnsupportedChannelCount(other)),
    };

    let encoding = match container_bits {
        16 => SampleEncoding::PcmS16Le,
        24 => SampleEncoding::Pcm24LePacked,
        32 => SampleEncoding::PcmS32Le,
        other => return Err(WavError::UnsupportedBitDepth(other)),
    };

    let format = PcmFormat::new(sample_rate, channel_layout, encoding)
        .map_err(WavError::InvalidPcmFormat)?;
    Ok(FormatChunk {
        format,
        block_align,
        byte_rate,
    })
}

fn read_u16(bytes: &[u8], offset: usize) -> Result<u16, WavError> {
    let slice = bytes
        .get(offset..offset + 2)
        .ok_or(WavError::Truncated("integer field"))?;
    Ok(u16::from_le_bytes([slice[0], slice[1]]))
}

fn read_u32(bytes: &[u8], offset: usize) -> Result<u32, WavError> {
    let slice = bytes
        .get(offset..offset + 4)
        .ok_or(WavError::Truncated("integer field"))?;
    Ok(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chunk(id: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(id);
        out.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        out.extend_from_slice(payload);
        if payload.len() % 2 == 1 {
            out.push(0);
        }
        out
    }

    fn pcm_fmt(channels: u16, rate: u32, bits: u16) -> Vec<u8> {
        let bytes_per_sample = bits / 8;
        let align = channels * bytes_per_sample;
        let mut out = Vec::new();
        out.extend_from_slice(&WAVE_FORMAT_PCM.to_le_bytes());
        out.extend_from_slice(&channels.to_le_bytes());
        out.extend_from_slice(&rate.to_le_bytes());
        out.extend_from_slice(&(rate * align as u32).to_le_bytes());
        out.extend_from_slice(&align.to_le_bytes());
        out.extend_from_slice(&bits.to_le_bytes());
        out
    }

    fn wave(chunks: &[Vec<u8>]) -> Vec<u8> {
        let mut payload = b"WAVE".to_vec();
        for chunk in chunks {
            payload.extend_from_slice(chunk);
        }
        let mut file = b"RIFF".to_vec();
        file.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        file.extend_from_slice(&payload);
        file
    }

    fn extensible_fmt(channels: u16, rate: u32, bits: u16, mask: u32) -> Vec<u8> {
        let align = channels * (bits / 8);
        let mut out = Vec::new();
        out.extend_from_slice(&WAVE_FORMAT_EXTENSIBLE.to_le_bytes());
        out.extend_from_slice(&channels.to_le_bytes());
        out.extend_from_slice(&rate.to_le_bytes());
        out.extend_from_slice(&(rate * align as u32).to_le_bytes());
        out.extend_from_slice(&align.to_le_bytes());
        out.extend_from_slice(&bits.to_le_bytes());
        out.extend_from_slice(&22u16.to_le_bytes());
        out.extend_from_slice(&bits.to_le_bytes());
        out.extend_from_slice(&mask.to_le_bytes());
        out.extend_from_slice(&PCM_SUBFORMAT_GUID);
        out
    }

    #[test]
    fn extracts_track_replay_gain_from_id3_chunk() {
        let mut frame_payload = vec![3];
        frame_payload.extend_from_slice(b"REPLAYGAIN_TRACK_GAIN");
        frame_payload.push(0);
        frame_payload.extend_from_slice(b"-4.5 dB");
        let size = frame_payload.len();
        let mut id3 = b"ID3".to_vec();
        id3.extend_from_slice(&[4, 0, 0]);
        let tag_size = size + 10;
        id3.extend_from_slice(&[
            ((tag_size >> 21) & 0x7f) as u8,
            ((tag_size >> 14) & 0x7f) as u8,
            ((tag_size >> 7) & 0x7f) as u8,
            (tag_size & 0x7f) as u8,
        ]);
        id3.extend_from_slice(b"TXXX");
        id3.extend_from_slice(&[
            ((size >> 21) & 0x7f) as u8,
            ((size >> 14) & 0x7f) as u8,
            ((size >> 7) & 0x7f) as u8,
            (size & 0x7f) as u8,
            0,
            0,
        ]);
        id3.extend_from_slice(&frame_payload);

        let file = wave(&[
            chunk(b"fmt ", &pcm_fmt(1, 44_100, 16)),
            chunk(b"id3 ", &id3),
            chunk(b"data", &[0, 0]),
        ]);
        let reader = WavPcmSource::parse(&file).unwrap().into_reader();
        assert_eq!(reader.replay_gain_db(), Some(-4.5));
    }

    #[test]
    fn parses_classic_24_bit_stereo_and_borrows_data() {
        let fmt = chunk(b"fmt ", &pcm_fmt(2, 96_000, 24));
        let samples = vec![0x5a; 6 * 100];
        let data = chunk(b"data", &samples);
        let file = wave(&[fmt, data]);
        let parsed = WavPcmSource::parse(&file).unwrap();

        assert_eq!(parsed.format().sample_rate_hz, 96_000);
        assert_eq!(parsed.format().channels(), 2);
        assert_eq!(parsed.format().encoding, SampleEncoding::Pcm24LePacked);
        assert_eq!(parsed.frame_count(), 100);
        assert_eq!(parsed.pcm_data(), samples.as_slice());
        assert_eq!(
            parsed.pcm_data().as_ptr(),
            file[parsed.pcm_data().as_ptr() as usize - file.as_ptr() as usize..].as_ptr()
        );
    }

    #[test]
    fn parses_extensible_51_channel_layout() {
        let fmt = chunk(b"fmt ", &extensible_fmt(6, 48_000, 16, 0x3f));
        let data = chunk(b"data", &[0; 12]);
        let file = wave(&[fmt, data]);
        let parsed = WavPcmSource::parse(&file).unwrap();
        assert_eq!(parsed.format().channel_layout, ChannelLayout::Surround5_1);
        assert_eq!(parsed.frame_count(), 1);
    }

    #[test]
    fn permits_data_chunk_before_format_chunk_and_skips_odd_unknown_chunk() {
        let data = chunk(b"data", &[0; 4]);
        let junk = chunk(b"JUNK", &[1, 2, 3]);
        let fmt = chunk(b"fmt ", &pcm_fmt(2, 44_100, 16));
        let file = wave(&[data, junk, fmt]);
        let parsed = WavPcmSource::parse(&file).unwrap();
        assert_eq!(parsed.frame_count(), 1);
        assert_eq!(parsed.format().sample_rate_hz, 44_100);
    }

    #[test]
    fn rejects_truncated_chunk_and_partial_frame() {
        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let mut file = wave(&[fmt, chunk(b"data", &[0; 4])]);
        file.pop();
        assert!(matches!(
            WavPcmSource::parse(&file),
            Err(WavError::Truncated(_))
        ));

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let parsed = wave(&[fmt, chunk(b"data", &[0; 3])]);
        assert!(matches!(
            WavPcmSource::parse(&parsed),
            Err(WavError::PartialPcmFrame { .. })
        ));
    }

    #[test]
    fn rejects_compressed_audio_and_unsupported_bit_depth() {
        let mut compressed = pcm_fmt(2, 48_000, 16);
        compressed[0..2].copy_from_slice(&0x0003u16.to_le_bytes());
        assert!(matches!(
            WavPcmSource::parse(&wave(&[
                chunk(b"fmt ", &compressed),
                chunk(b"data", &[0; 4])
            ])),
            Err(WavError::UnsupportedEncoding(3))
        ));

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 8));
        assert!(matches!(
            WavPcmSource::parse(&wave(&[fmt, chunk(b"data", &[0; 2])])),
            Err(WavError::UnsupportedBitDepth(8))
        ));
    }

    #[test]
    fn rejects_malformed_extensible_channel_mask() {
        let fmt = chunk(b"fmt ", &extensible_fmt(6, 48_000, 16, 0x33));
        let data = chunk(b"data", &[0; 12]);
        assert!(matches!(
            WavPcmSource::parse(&wave(&[fmt, data])),
            Err(WavError::UnsupportedChannelMask(0x33))
        ));
    }

    #[test]
    fn rejects_invalid_byte_rate_and_duplicate_format_chunks() {
        let mut invalid = pcm_fmt(2, 48_000, 16);
        invalid[8..12].copy_from_slice(&1u32.to_le_bytes());
        assert!(matches!(
            WavPcmSource::parse(&wave(&[chunk(b"fmt ", &invalid), chunk(b"data", &[0; 4]),])),
            Err(WavError::InvalidByteRate { .. })
        ));

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        assert_eq!(
            WavPcmSource::parse(&wave(&[fmt.clone(), fmt, chunk(b"data", &[0; 4])])).unwrap_err(),
            WavError::DuplicateFormatChunk
        );
    }

    #[test]
    fn wav_reader_reads_seeks_and_stops_at_end_of_stream() {
        use crate::source::PcmSource;

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let samples = [1, 2, 3, 4, 5, 6, 7, 8];
        let data = chunk(b"data", &samples);
        let file = wave(&[fmt, data]);
        let source = WavPcmSource::parse(&file).unwrap();
        let mut reader = source.into_reader();

        let mut first = [0; 8];
        assert_eq!(reader.read_frames(&mut first).unwrap(), 2);
        assert_eq!(first, [1, 2, 3, 4, 5, 6, 7, 8]);
        assert_eq!(reader.position_frames(), 2);

        reader.seek_frame(1).unwrap();
        let mut last = [0; 4];
        assert_eq!(reader.read_frames(&mut last).unwrap(), 1);
        assert_eq!(last, [5, 6, 7, 8]);
        assert_eq!(reader.read_frames(&mut last).unwrap(), 0);
        assert_eq!(reader.position_frames(), 2);
    }

    #[test]
    fn wav_reader_rejects_partial_destination_and_out_of_range_seek() {
        use crate::source::{PcmSource, PcmSourceError};

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let file = wave(&[fmt, chunk(b"data", &[0; 8])]);
        let mut reader = WavPcmSource::parse(&file).unwrap().into_reader();

        let mut partial = [0; 3];
        assert!(matches!(
            reader.read_frames(&mut partial),
            Err(PcmSourceError::InvalidDestination(
                PcmFormatError::PartialFrame { .. }
            ))
        ));
        assert_eq!(
            reader.seek_frame(3),
            Err(PcmSourceError::SeekOutOfRange {
                requested_frame: 3,
                total_frames: 2
            })
        );
        reader.seek_frame(2).unwrap();
        assert_eq!(reader.read_frames(&mut [0; 4]).unwrap(), 0);
    }

    #[test]
    fn wav_source_pumps_into_bounded_ring_with_backpressure() {
        use crate::source::{pump_source_once, PcmPumpOutcome, PcmSource};
        use crate::{PcmRingBuffer, SessionId};

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let samples = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];
        let file = wave(&[fmt, chunk(b"data", &samples)]);
        let mut source = WavPcmSource::parse(&file).unwrap().into_reader();
        let format = source.format();
        let session = SessionId(77);
        let (mut producer, mut consumer) = PcmRingBuffer::create(session, format, 2).unwrap();
        let mut scratch = [0; 16];

        assert_eq!(
            pump_source_once(&mut source, &mut producer, session, &mut scratch).unwrap(),
            PcmPumpOutcome::Produced { frames: 2 }
        );
        assert_eq!(source.position_frames(), 2);

        assert_eq!(
            pump_source_once(&mut source, &mut producer, session, &mut scratch).unwrap(),
            PcmPumpOutcome::Backpressure
        );
        assert_eq!(source.position_frames(), 2);

        let mut output = [0; 8];
        assert_eq!(consumer.pop_into(session, &mut output).unwrap(), 8);
        assert_eq!(&output, &samples[..8]);

        assert_eq!(
            pump_source_once(&mut source, &mut producer, session, &mut scratch).unwrap(),
            PcmPumpOutcome::Produced { frames: 2 }
        );
        assert_eq!(source.position_frames(), 4);

        assert_eq!(consumer.pop_into(session, &mut output).unwrap(), 8);
        assert_eq!(&output, &samples[8..]);
        assert_eq!(
            pump_source_once(&mut source, &mut producer, session, &mut scratch).unwrap(),
            PcmPumpOutcome::EndOfStream
        );
    }

    #[test]
    fn cancelled_source_pump_does_not_consume_or_publish_frames() {
        use crate::source::{
            pump_source_once_cancellable, PcmCancellation, PcmPumpError, PcmSource,
        };
        use crate::{PcmRingBuffer, SessionId};

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let samples = [1, 2, 3, 4, 5, 6, 7, 8];
        let file = wave(&[fmt, chunk(b"data", &samples)]);
        let mut source = WavPcmSource::parse(&file).unwrap().into_reader();
        let session = SessionId(91);
        let (mut producer, mut consumer) =
            PcmRingBuffer::create(session, source.format(), 4).unwrap();
        let cancellation = PcmCancellation::new();
        cancellation.cancel();
        let mut scratch = [0; 8];

        assert_eq!(
            pump_source_once_cancellable(
                &mut source,
                &mut producer,
                session,
                &mut scratch,
                &cancellation,
            ),
            Err(PcmPumpError::Cancelled)
        );
        assert_eq!(source.position_frames(), 0);
        let mut output = [0; 8];
        assert_eq!(consumer.pop_into(session, &mut output).unwrap(), 0);
    }

    #[test]
    fn source_pump_rejects_mismatched_session_and_format_before_reading() {
        use crate::source::{pump_source_once, PcmPumpError, PcmSource};
        use crate::{ChannelLayout, PcmRingBuffer, SampleEncoding, SessionId};

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let file = wave(&[fmt, chunk(b"data", &[0; 8])]);
        let mut source = WavPcmSource::parse(&file).unwrap().into_reader();
        let format = source.format();
        let session = SessionId(21);
        let (mut producer, _consumer) = PcmRingBuffer::create(session, format, 4).unwrap();
        let mut scratch = [0; 8];

        assert!(matches!(
            pump_source_once(&mut source, &mut producer, SessionId(22), &mut scratch),
            Err(PcmPumpError::Queue(crate::PcmQueueError::StaleSession))
        ));
        assert_eq!(source.position_frames(), 0);

        let (mut mismatched, _consumer) = PcmRingBuffer::create(
            session,
            PcmFormat::new(48_000, ChannelLayout::Stereo, SampleEncoding::Pcm24LePacked).unwrap(),
            4,
        )
        .unwrap();
        assert_eq!(
            pump_source_once(&mut source, &mut mismatched, session, &mut scratch),
            Err(PcmPumpError::FormatMismatch)
        );
        assert_eq!(source.position_frames(), 0);
    }

    #[test]
    fn seekable_wav_reader_streams_without_loading_pcm_payload() {
        use crate::source::PcmSource;
        use std::io::Cursor;

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 96_000, 24));
        let samples: Vec<u8> = (0..60).collect();
        let file = wave(&[fmt, chunk(b"data", &samples)]);
        let mut reader = SeekableWavReader::open(Cursor::new(file)).unwrap();

        assert_eq!(reader.format().sample_rate_hz, 96_000);
        assert_eq!(reader.total_frames(), 10);

        let mut first = [0; 18];
        assert_eq!(reader.read_frames(&mut first).unwrap(), 3);
        assert_eq!(&first, &samples[..18]);
        assert_eq!(reader.position_frames(), 3);

        reader.seek_frame(8).unwrap();
        let mut tail = [0; 18];
        assert_eq!(reader.read_frames(&mut tail).unwrap(), 2);
        assert_eq!(&tail[..12], &samples[48..]);
        assert_eq!(reader.position_frames(), 10);
        assert_eq!(reader.read_frames(&mut tail).unwrap(), 0);
    }

    #[test]
    fn seekable_wav_reader_restores_frame_cursor_after_partial_io_failure() {
        use crate::source::{PcmSource, PcmSourceError};
        use std::io::{self, Cursor, Read, Seek, SeekFrom};

        struct FailOnceReader {
            inner: Cursor<Vec<u8>>,
            fail_at: u64,
            failed: bool,
        }

        impl Read for FailOnceReader {
            fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
                if !self.failed && self.inner.position() >= self.fail_at {
                    self.failed = true;
                    return Err(io::Error::other("injected read failure"));
                }
                let until_failure = if self.failed {
                    buffer.len()
                } else {
                    self.fail_at.saturating_sub(self.inner.position()) as usize
                };
                if until_failure == 0 {
                    return Err(io::Error::other("injected read failure"));
                }
                let count = buffer.len().min(until_failure);
                self.inner.read(&mut buffer[..count])
            }
        }

        impl Seek for FailOnceReader {
            fn seek(&mut self, position: SeekFrom) -> io::Result<u64> {
                self.inner.seek(position)
            }
        }

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let samples = vec![1, 2, 3, 4, 5, 6, 7, 8];
        let file = wave(&[fmt, chunk(b"data", &samples)]);
        let data_start = file.len() as u64 - samples.len() as u64;
        let reader = FailOnceReader {
            inner: Cursor::new(file),
            fail_at: data_start + 4,
            failed: false,
        };
        let mut reader = SeekableWavReader::open(reader).unwrap();
        let mut output = [0; 8];

        assert!(matches!(
            reader.read_frames(&mut output),
            Err(PcmSourceError::Io(_))
        ));
        assert_eq!(reader.position_frames(), 0);
        assert_eq!(reader.read_frames(&mut output).unwrap(), 2);
        assert_eq!(output, samples.as_slice());
        assert_eq!(reader.position_frames(), 2);
    }

    #[test]
    fn seekable_wav_reader_rejects_invalid_destination_and_seek() {
        use crate::source::{PcmSource, PcmSourceError};
        use std::io::Cursor;

        let fmt = chunk(b"fmt ", &pcm_fmt(2, 48_000, 16));
        let file = wave(&[fmt, chunk(b"data", &[0; 8])]);
        let mut reader = SeekableWavReader::open(Cursor::new(file)).unwrap();
        let mut partial = [0; 3];

        assert!(matches!(
            reader.read_frames(&mut partial),
            Err(PcmSourceError::InvalidDestination(
                PcmFormatError::PartialFrame { .. }
            ))
        ));
        assert_eq!(
            reader.seek_frame(3),
            Err(PcmSourceError::SeekOutOfRange {
                requested_frame: 3,
                total_frames: 2
            })
        );
    }
}
