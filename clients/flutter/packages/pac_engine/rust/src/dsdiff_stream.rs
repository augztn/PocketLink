//! Seekable, bounded-memory DSDIFF/DFF metadata and DST frame index.
//!
//! The parser reads chunk headers and format metadata only. DSD audio remains
//! in the source; DST frames are indexed by file offset and can be read into
//! caller-owned scratch storage on demand.

use std::fmt;
use std::io::{self, Read, Seek, SeekFrom};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DsdiffCompression {
    Dsd,
    Dst,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DstFrameLocation {
    pub offset: u64,
    pub length: usize,
    pub expected_crc32: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DsdiffStreamInfo {
    pub sample_rate_hz: u32,
    pub channels: u16,
    pub compression: DsdiffCompression,
    pub data_offset: u64,
    pub data_length: u64,
    pub sample_count_per_channel: Option<u64>,
    pub dst_frame_rate: Option<u16>,
    pub dst_frames: Vec<DstFrameLocation>,
}

#[derive(Debug)]
pub enum DsdiffStreamError {
    Io(io::Error),
    InvalidSignature,
    Truncated(&'static str),
    InvalidChunk(&'static str),
    UnsupportedCompression([u8; 4]),
    InvalidFormat(&'static str),
    FrameIndexOutOfRange(usize),
    FrameBufferTooSmall { required: usize, actual: usize },
    DsdPayloadOffsetOutOfRange { offset: u64, length: u64 },
    TooManyFrames { declared: u32, maximum: usize },
    SizeOverflow,
    AllocationFailed,
}

impl fmt::Display for DsdiffStreamError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(error) => write!(f, "DSDIFF I/O error: {error}"),
            Self::InvalidSignature => write!(f, "invalid DSDIFF FRM8 signature"),
            Self::Truncated(part) => write!(f, "truncated DSDIFF stream: {part}"),
            Self::InvalidChunk(part) => write!(f, "invalid DSDIFF chunk: {part}"),
            Self::UnsupportedCompression(id) => write!(f, "unsupported DSDIFF compression: {id:?}"),
            Self::InvalidFormat(part) => write!(f, "unsupported DSDIFF format: {part}"),
            Self::FrameIndexOutOfRange(index) => {
                write!(f, "DST frame index {index} is out of range")
            }
            Self::FrameBufferTooSmall { required, actual } => write!(
                f,
                "DST frame buffer has {actual} bytes; {required} bytes are required"
            ),
            Self::DsdPayloadOffsetOutOfRange { offset, length } => write!(
                f,
                "DSD payload offset {offset} exceeds payload length {length}"
            ),
            Self::TooManyFrames { declared, maximum } => write!(
                f,
                "DSDIFF declares {declared} DST frames; configured maximum is {maximum}"
            ),
            Self::SizeOverflow => write!(f, "DSDIFF offset or size overflow"),
            Self::AllocationFailed => write!(f, "could not allocate bounded DST frame index"),
        }
    }
}

impl std::error::Error for DsdiffStreamError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            _ => None,
        }
    }
}

impl From<io::Error> for DsdiffStreamError {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DsdiffStreamConfig {
    /// Bounds index memory for hostile or malformed FRTE frame counts.
    pub max_dst_frames: usize,
}

impl Default for DsdiffStreamConfig {
    fn default() -> Self {
        Self {
            max_dst_frames: 1_000_000,
        }
    }
}

pub struct DsdiffStream<R> {
    reader: R,
    info: DsdiffStreamInfo,
}

impl<R: Read + Seek> DsdiffStream<R> {
    pub fn open(reader: R) -> Result<Self, DsdiffStreamError> {
        Self::open_with_config(reader, DsdiffStreamConfig::default())
    }

    pub fn open_with_config(
        mut reader: R,
        config: DsdiffStreamConfig,
    ) -> Result<Self, DsdiffStreamError> {
        let file_length = reader.seek(SeekFrom::End(0))?;
        if file_length < 16 {
            return Err(DsdiffStreamError::Truncated("FRM8 header"));
        }
        reader.seek(SeekFrom::Start(0))?;
        let mut header = [0u8; 16];
        reader.read_exact(&mut header)?;
        if &header[..4] != b"FRM8" || &header[12..16] != b"DSD " {
            return Err(DsdiffStreamError::InvalidSignature);
        }
        let form_size = u64::from_be_bytes(header[4..12].try_into().unwrap());
        let form_end = 12u64
            .checked_add(form_size)
            .ok_or(DsdiffStreamError::SizeOverflow)?;
        if form_size < 4 || form_end > file_length {
            return Err(DsdiffStreamError::Truncated("FRM8 form"));
        }

        let mut sample_rate = None;
        let mut channels = None;
        let mut compression = None;
        let mut data = None;
        let mut dst_frame_rate = None;
        let mut dst_frames = Vec::new();
        let mut offset = 16u64;

        while offset < form_end {
            let (id, payload_start, payload_end, next) =
                read_chunk_header(&mut reader, offset, form_end, "top-level chunk")?;
            match &id {
                b"PROP" => {
                    if payload_end - payload_start < 4 {
                        return Err(DsdiffStreamError::InvalidChunk("PROP SND form"));
                    }
                    reader.seek(SeekFrom::Start(payload_start))?;
                    let mut snd = [0; 4];
                    reader.read_exact(&mut snd)?;
                    if &snd != b"SND " {
                        return Err(DsdiffStreamError::InvalidChunk("PROP is not SND"));
                    }
                    let mut property_offset = payload_start + 4;
                    while property_offset < payload_end {
                        let (property_id, start, end, property_next) = read_chunk_header(
                            &mut reader,
                            property_offset,
                            payload_end,
                            "property",
                        )?;
                        let property_length = end - start;
                        match &property_id {
                            b"FS  " if property_length >= 4 => {
                                sample_rate = Some(read_u32(&mut reader, start)?);
                            }
                            b"CHNL" if property_length >= 2 => {
                                channels = Some(read_u16(&mut reader, start)?);
                            }
                            b"CMPR" if property_length >= 5 => {
                                reader.seek(SeekFrom::Start(start))?;
                                let mut prefix = [0u8; 5];
                                reader.read_exact(&mut prefix)?;
                                let mut id = [0u8; 4];
                                id.copy_from_slice(&prefix[..4]);
                                let name_length = usize::from(prefix[4]);
                                if property_length < 5 + name_length as u64 {
                                    return Err(DsdiffStreamError::Truncated("CMPR name"));
                                }
                                compression = Some(match &id {
                                    b"DSD " => DsdiffCompression::Dsd,
                                    b"DST " => DsdiffCompression::Dst,
                                    _ => return Err(DsdiffStreamError::UnsupportedCompression(id)),
                                });
                            }
                            _ => {}
                        }
                        property_offset = property_next;
                    }
                }
                b"DSD " => {
                    if compression != Some(DsdiffCompression::Dsd) || data.is_some() {
                        return Err(DsdiffStreamError::InvalidChunk("DSD payload/compression"));
                    }
                    data = Some((payload_start, payload_end - payload_start));
                }
                b"DST " => {
                    if compression != Some(DsdiffCompression::Dst) || data.is_some() {
                        return Err(DsdiffStreamError::InvalidChunk("DST payload/compression"));
                    }
                    let (rate, frames) = index_dst_frames(
                        &mut reader,
                        payload_start,
                        payload_end,
                        config.max_dst_frames,
                    )?;
                    dst_frame_rate = Some(rate);
                    dst_frames = frames;
                    data = Some((payload_start, payload_end - payload_start));
                }
                _ => {}
            }
            offset = next;
        }

        let sample_rate_hz = sample_rate.ok_or(DsdiffStreamError::InvalidFormat("missing FS"))?;
        let channels = channels.ok_or(DsdiffStreamError::InvalidFormat("missing CHNL"))?;
        if !(1..=8).contains(&channels) || sample_rate_hz == 0 {
            return Err(DsdiffStreamError::InvalidFormat(
                "channel count or sample rate",
            ));
        }
        let compression = compression.ok_or(DsdiffStreamError::InvalidFormat("missing CMPR"))?;
        let (data_offset, data_length) =
            data.ok_or(DsdiffStreamError::InvalidFormat("missing audio data"))?;
        if compression == DsdiffCompression::Dsd && data_length % u64::from(channels) != 0 {
            return Err(DsdiffStreamError::InvalidFormat(
                "interleaved DSD payload length",
            ));
        }
        let sample_count_per_channel = if compression == DsdiffCompression::Dsd {
            Some(
                (data_length / u64::from(channels))
                    .checked_mul(8)
                    .ok_or(DsdiffStreamError::SizeOverflow)?,
            )
        } else {
            None
        };

        Ok(Self {
            reader,
            info: DsdiffStreamInfo {
                sample_rate_hz,
                channels,
                compression,
                data_offset,
                data_length,
                sample_count_per_channel,
                dst_frame_rate,
                dst_frames,
            },
        })
    }

    pub fn info(&self) -> &DsdiffStreamInfo {
        &self.info
    }

    /// Read a bounded range of uncompressed, channel-interleaved DSD bytes.
    /// Returns the number of bytes read; the caller owns and sizes the buffer.
    pub fn read_dsd_into(
        &mut self,
        payload_offset: u64,
        output: &mut [u8],
    ) -> Result<usize, DsdiffStreamError> {
        if self.info.compression != DsdiffCompression::Dsd {
            return Err(DsdiffStreamError::InvalidChunk(
                "uncompressed DSD read requested for a non-DSD payload",
            ));
        }
        if payload_offset > self.info.data_length {
            return Err(DsdiffStreamError::DsdPayloadOffsetOutOfRange {
                offset: payload_offset,
                length: self.info.data_length,
            });
        }
        let remaining = self.info.data_length - payload_offset;
        let length = usize::try_from(remaining.min(output.len() as u64))
            .map_err(|_| DsdiffStreamError::SizeOverflow)?;
        if length == 0 {
            return Ok(0);
        }
        let absolute = self
            .info
            .data_offset
            .checked_add(payload_offset)
            .ok_or(DsdiffStreamError::SizeOverflow)?;
        self.reader.seek(SeekFrom::Start(absolute))?;
        self.reader.read_exact(&mut output[..length])?;
        Ok(length)
    }

    /// Read a single indexed DSTF payload into caller-owned memory.
    /// The buffer is not resized or allocated by this method.
    pub fn read_dst_frame_into(
        &mut self,
        index: usize,
        output: &mut [u8],
    ) -> Result<usize, DsdiffStreamError> {
        let frame = *self
            .info
            .dst_frames
            .get(index)
            .ok_or(DsdiffStreamError::FrameIndexOutOfRange(index))?;
        if output.len() < frame.length {
            return Err(DsdiffStreamError::FrameBufferTooSmall {
                required: frame.length,
                actual: output.len(),
            });
        }
        self.reader.seek(SeekFrom::Start(frame.offset))?;
        self.reader.read_exact(&mut output[..frame.length])?;
        Ok(frame.length)
    }
}

fn read_chunk_header<R: Read + Seek>(
    reader: &mut R,
    offset: u64,
    parent_end: u64,
    label: &'static str,
) -> Result<([u8; 4], u64, u64, u64), DsdiffStreamError> {
    if parent_end.saturating_sub(offset) < 12 {
        return Err(DsdiffStreamError::Truncated(label));
    }
    reader.seek(SeekFrom::Start(offset))?;
    let mut header = [0u8; 12];
    reader.read_exact(&mut header)?;
    let mut id = [0u8; 4];
    id.copy_from_slice(&header[..4]);
    let size = u64::from_be_bytes(header[4..12].try_into().unwrap());
    let start = offset
        .checked_add(12)
        .ok_or(DsdiffStreamError::SizeOverflow)?;
    let end = start
        .checked_add(size)
        .ok_or(DsdiffStreamError::SizeOverflow)?;
    let next = end
        .checked_add(size & 1)
        .ok_or(DsdiffStreamError::SizeOverflow)?;
    if next > parent_end {
        return Err(DsdiffStreamError::Truncated(label));
    }
    Ok((id, start, end, next))
}

fn index_dst_frames<R: Read + Seek>(
    reader: &mut R,
    start: u64,
    end: u64,
    maximum: usize,
) -> Result<(u16, Vec<DstFrameLocation>), DsdiffStreamError> {
    let (id, frte_start, frte_end, next) = read_chunk_header(reader, start, end, "DST FRTE")?;
    if &id != b"FRTE" || frte_end - frte_start != 6 {
        return Err(DsdiffStreamError::InvalidChunk(
            "FRTE must be first and six bytes",
        ));
    }
    reader.seek(SeekFrom::Start(frte_start))?;
    let mut frte = [0u8; 6];
    reader.read_exact(&mut frte)?;
    let declared = u32::from_be_bytes(frte[..4].try_into().unwrap());
    let rate = u16::from_be_bytes(frte[4..].try_into().unwrap());
    if declared == 0 || rate != 75 {
        return Err(DsdiffStreamError::InvalidChunk("FRTE frame count or rate"));
    }
    if declared as u64 > maximum as u64 {
        return Err(DsdiffStreamError::TooManyFrames { declared, maximum });
    }
    let mut frames = Vec::new();
    frames
        .try_reserve_exact(declared as usize)
        .map_err(|_| DsdiffStreamError::AllocationFailed)?;
    let mut offset = next;
    while offset < end {
        let (id, payload_start, payload_end, chunk_next) =
            read_chunk_header(reader, offset, end, "DST local chunk")?;
        let length = usize::try_from(payload_end - payload_start)
            .map_err(|_| DsdiffStreamError::SizeOverflow)?;
        match &id {
            b"DSTF" => {
                if length == 0 || frames.len() >= declared as usize {
                    return Err(DsdiffStreamError::InvalidChunk("DSTF count or size"));
                }
                frames.push(DstFrameLocation {
                    offset: payload_start,
                    length,
                    expected_crc32: None,
                });
            }
            b"DSTC" => {
                if length != 4 {
                    return Err(DsdiffStreamError::InvalidChunk("DSTC size"));
                }
                let frame = frames
                    .last_mut()
                    .ok_or(DsdiffStreamError::InvalidChunk("DSTC without DSTF"))?;
                if frame.expected_crc32.is_some() {
                    return Err(DsdiffStreamError::InvalidChunk("duplicate DSTC"));
                }
                let crc = read_u32(reader, payload_start)?;
                frame.expected_crc32 = Some(crc);
            }
            _ => {
                return Err(DsdiffStreamError::InvalidChunk(
                    "unsupported DST local chunk",
                ))
            }
        }
        offset = chunk_next;
    }
    if frames.len() != declared as usize {
        return Err(DsdiffStreamError::InvalidChunk("DST frame count mismatch"));
    }
    let crc_count = frames
        .iter()
        .filter(|frame| frame.expected_crc32.is_some())
        .count();
    if crc_count != 0 && crc_count != frames.len() {
        return Err(DsdiffStreamError::InvalidChunk(
            "incomplete DSTC checksum set",
        ));
    }
    Ok((rate, frames))
}

fn read_u16<R: Read + Seek>(reader: &mut R, offset: u64) -> Result<u16, DsdiffStreamError> {
    reader.seek(SeekFrom::Start(offset))?;
    let mut bytes = [0; 2];
    reader.read_exact(&mut bytes)?;
    Ok(u16::from_be_bytes(bytes))
}

fn read_u32<R: Read + Seek>(reader: &mut R, offset: u64) -> Result<u32, DsdiffStreamError> {
    reader.seek(SeekFrom::Start(offset))?;
    let mut bytes = [0; 4];
    reader.read_exact(&mut bytes)?;
    Ok(u32::from_be_bytes(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn chunk(id: &[u8; 4], payload: &[u8], out: &mut Vec<u8>) {
        out.extend_from_slice(id);
        out.extend_from_slice(&(payload.len() as u64).to_be_bytes());
        out.extend_from_slice(payload);
        if payload.len() & 1 != 0 {
            out.push(0);
        }
    }

    fn fixture(compression: &[u8; 4], audio: &[u8]) -> Vec<u8> {
        let mut props = Vec::new();
        props.extend_from_slice(b"SND ");
        let mut fs = Vec::new();
        fs.extend_from_slice(&2_822_400u32.to_be_bytes());
        chunk(b"FS  ", &fs, &mut props);
        let mut ch = Vec::new();
        ch.extend_from_slice(&2u16.to_be_bytes());
        ch.extend_from_slice(&[b'L'; 4]);
        ch.extend_from_slice(&[b'R'; 4]);
        chunk(b"CHNL", &ch, &mut props);
        let mut cmpr = compression.to_vec();
        cmpr.push(0);
        chunk(b"CMPR", &cmpr, &mut props);
        let mut body = Vec::new();
        chunk(b"PROP", &props, &mut body);
        chunk(
            if compression == b"DSD " {
                b"DSD "
            } else {
                b"DST "
            },
            audio,
            &mut body,
        );
        let mut file = Vec::new();
        file.extend_from_slice(b"FRM8");
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);
        file
    }

    fn dst_payload() -> Vec<u8> {
        let mut dst = Vec::new();
        let mut frte = Vec::new();
        frte.extend_from_slice(&2u32.to_be_bytes());
        frte.extend_from_slice(&75u16.to_be_bytes());
        chunk(b"FRTE", &frte, &mut dst);
        chunk(b"DSTF", &[1, 2, 3], &mut dst);
        chunk(b"DSTC", &0x12345678u32.to_be_bytes(), &mut dst);
        chunk(b"DSTF", &[4, 5, 6, 7], &mut dst);
        chunk(b"DSTC", &0x87654321u32.to_be_bytes(), &mut dst);
        dst
    }

    #[test]
    fn indexes_dst_frames_without_reading_frame_payloads_into_memory() {
        let file = fixture(b"DST ", &dst_payload());
        let mut stream = DsdiffStream::open(Cursor::new(file.clone())).unwrap();
        assert_eq!(stream.info().dst_frames.len(), 2);
        assert_eq!(stream.info().dst_frames[0].length, 3);
        assert_eq!(stream.info().dst_frames[0].expected_crc32, Some(0x12345678));
        let mut frame = [0; 4];
        assert_eq!(stream.read_dst_frame_into(1, &mut frame).unwrap(), 4);
        assert_eq!(&frame, &[4, 5, 6, 7]);
        assert!(matches!(
            stream.read_dst_frame_into(2, &mut frame),
            Err(DsdiffStreamError::FrameIndexOutOfRange(2))
        ));
    }

    #[test]
    fn indexes_uncompressed_dsd_without_loading_payload() {
        let file = fixture(b"DSD ", &[0x11; 64]);
        let stream = DsdiffStream::open(Cursor::new(file)).unwrap();
        assert_eq!(stream.info().sample_count_per_channel, Some(256));
        assert_eq!(stream.info().data_length, 64);
    }

    #[test]
    fn reads_uncompressed_dsd_in_bounded_chunks() {
        let file = fixture(b"DSD ", &[0x11; 64]);
        let mut stream = DsdiffStream::open(Cursor::new(file)).unwrap();
        let mut first = [0; 7];
        assert_eq!(stream.read_dsd_into(3, &mut first).unwrap(), 7);
        assert_eq!(first, [0x11; 7]);
        let mut tail = [0; 8];
        assert_eq!(stream.read_dsd_into(60, &mut tail).unwrap(), 4);
        assert_eq!(&tail[..4], &[0x11; 4]);
        assert_eq!(stream.read_dsd_into(64, &mut tail).unwrap(), 0);
    }

    #[test]
    fn rejects_dsd_reads_outside_payload_and_on_dst_streams() {
        let file = fixture(b"DSD ", &[0x11; 8]);
        let mut stream = DsdiffStream::open(Cursor::new(file)).unwrap();
        assert!(matches!(
            stream.read_dsd_into(9, &mut [0; 1]),
            Err(DsdiffStreamError::DsdPayloadOffsetOutOfRange {
                offset: 9,
                length: 8
            })
        ));

        let file = fixture(b"DST ", &dst_payload());
        let mut stream = DsdiffStream::open(Cursor::new(file)).unwrap();
        assert!(matches!(
            stream.read_dsd_into(0, &mut [0; 1]),
            Err(DsdiffStreamError::InvalidChunk(_))
        ));
    }

    #[test]
    fn rejects_declared_dst_frame_count_above_configured_bound() {
        let mut dst = Vec::new();
        let mut frte = Vec::new();
        frte.extend_from_slice(&100u32.to_be_bytes());
        frte.extend_from_slice(&75u16.to_be_bytes());
        chunk(b"FRTE", &frte, &mut dst);
        let file = fixture(b"DST ", &dst);
        let result = DsdiffStream::open_with_config(
            Cursor::new(file),
            DsdiffStreamConfig { max_dst_frames: 10 },
        );
        assert!(matches!(
            result,
            Err(DsdiffStreamError::TooManyFrames {
                declared: 100,
                maximum: 10
            })
        ));
    }

    #[test]
    fn rejects_partial_dstc_checksum_sets() {
        let mut dst = Vec::new();
        let mut frte = Vec::new();
        frte.extend_from_slice(&2u32.to_be_bytes());
        frte.extend_from_slice(&75u16.to_be_bytes());
        chunk(b"FRTE", &frte, &mut dst);
        chunk(b"DSTF", &[1], &mut dst);
        chunk(b"DSTC", &1u32.to_be_bytes(), &mut dst);
        chunk(b"DSTF", &[2], &mut dst);
        let file = fixture(b"DST ", &dst);
        assert!(matches!(
            DsdiffStream::open(Cursor::new(file)),
            Err(DsdiffStreamError::InvalidChunk(
                "incomplete DSTC checksum set"
            ))
        ));
    }
}
