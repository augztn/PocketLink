//! Bounded metadata and payload inspection for uncompressed DSD containers.
//!
//! This module parses DSF and DSDIFF/DFF container structure. It does not
//! decode DST frames or convert DSD to PCM; those are separate processing
//! stages. Payload slices borrow the caller's input and are never copied.

use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DsdContainerKind {
    Dsf,
    Dsdiff,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DsdCompression {
    /// Uncompressed one-bit DSD payload.
    Dsd,
    /// DST-compressed payload. A DST decoder is still required.
    Dst,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DsdBitOrder {
    /// DSF stores DSD bits least-significant-bit first within each byte.
    LeastSignificantBitFirst,
    /// DSDIFF stores DSD bits most-significant-bit first within each byte.
    MostSignificantBitFirst,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DsdContainerInfo {
    pub kind: DsdContainerKind,
    pub compression: DsdCompression,
    pub sample_rate_hz: u32,
    pub channels: u16,
    /// Number of one-bit samples per channel. DST DSDIFF may not expose this
    /// directly in the parsed frame payload, so it is optional.
    pub sample_count_per_channel: Option<u64>,
    pub bit_order: DsdBitOrder,
    /// DSF stores channel blocks; DSDIFF stores channel-interleaved bytes.
    pub block_size_per_channel: Option<u32>,
    pub data_offset: usize,
    pub data_len: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DsdContainerError {
    Truncated(&'static str),
    InvalidSignature,
    InvalidChunk(&'static str),
    UnsupportedFormat(&'static str),
    InvalidChannelCount(u16),
    InvalidSampleRate,
    InvalidSampleCount,
    MissingFormatChunk,
    MissingDataChunk,
    MissingCompression,
    UnsupportedCompression([u8; 4]),
    OffsetOverflow,
}

impl fmt::Display for DsdContainerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Truncated(part) => write!(f, "truncated DSD container: {part}"),
            Self::InvalidSignature => write!(f, "invalid DSF or DSDIFF signature"),
            Self::InvalidChunk(chunk) => write!(f, "invalid DSD container chunk: {chunk}"),
            Self::UnsupportedFormat(format) => write!(f, "unsupported DSD format: {format}"),
            Self::InvalidChannelCount(channels) => {
                write!(f, "unsupported DSD channel count: {channels}")
            }
            Self::InvalidSampleRate => write!(f, "invalid DSD sample rate"),
            Self::InvalidSampleCount => write!(f, "invalid DSD sample count"),
            Self::MissingFormatChunk => write!(f, "DSF format chunk is missing"),
            Self::MissingDataChunk => write!(f, "DSD audio data chunk is missing"),
            Self::MissingCompression => write!(f, "DSDIFF compression metadata is missing"),
            Self::UnsupportedCompression(id) => {
                write!(f, "unsupported DSDIFF compression identifier: {id:?}")
            }
            Self::OffsetOverflow => write!(f, "DSD container offset overflow"),
        }
    }
}

impl std::error::Error for DsdContainerError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DstFrame<'a> {
    /// Compressed bytes from one DSTF chunk, excluding its chunk header and pad byte.
    pub data: &'a [u8],
    /// Optional expected CRC32 for the decoded, interleaved DSD frame.
    /// This value is not verified until after DST decoding.
    pub expected_crc32: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DsdContainer<'a> {
    pub info: DsdContainerInfo,
    /// Borrowed payload. DSF block layout and bit order are preserved. For
    /// uncompressed DSDIFF this is channel-interleaved DSD; for DST it is the
    /// framed DSTF chunk region, including chunk headers and padding.
    pub data: &'a [u8],
    /// DST frames in chronological order. Empty for uncompressed DSD.
    pub dst_frames: Vec<DstFrame<'a>>,
    /// DSDIFF DST frame rate; the DSDIFF 1.5 specification requires 75 Hz.
    pub dst_frame_rate: Option<u16>,
}

impl<'a> DsdContainer<'a> {
    /// Parse DSF or DSDIFF/DFF by signature and return a borrowed payload.
    pub fn parse(bytes: &'a [u8]) -> Result<Self, DsdContainerError> {
        if bytes.starts_with(b"DSD ") {
            Self::parse_dsf(bytes)
        } else if bytes.starts_with(b"FRM8") {
            Self::parse_dsdiff(bytes)
        } else {
            Err(DsdContainerError::InvalidSignature)
        }
    }

    fn parse_dsf(bytes: &'a [u8]) -> Result<Self, DsdContainerError> {
        if bytes.len() < 28 {
            return Err(DsdContainerError::Truncated("DSF header"));
        }
        let header_size = read_u64_le(bytes, 4)?;
        let file_size = read_u64_le(bytes, 12)?;
        if header_size != 28 || file_size < header_size || file_size > bytes.len() as u64 {
            return Err(DsdContainerError::InvalidChunk("DSF header size"));
        }
        let file = &bytes[..file_size as usize];
        let mut offset = header_size as usize;
        let mut format = None;
        let mut data_range = None;

        while offset < file.len() {
            if file.len() - offset < 12 {
                return Err(DsdContainerError::Truncated("DSF chunk header"));
            }
            let id = &file[offset..offset + 4];
            let chunk_size = read_u64_le(file, offset + 4)?;
            if chunk_size < 12 {
                return Err(DsdContainerError::InvalidChunk("DSF chunk size"));
            }
            let chunk_end = offset
                .checked_add(
                    usize::try_from(chunk_size).map_err(|_| DsdContainerError::OffsetOverflow)?,
                )
                .ok_or(DsdContainerError::OffsetOverflow)?;
            if chunk_end > file.len() {
                return Err(DsdContainerError::Truncated("DSF chunk payload"));
            }
            match id {
                b"fmt " => {
                    if chunk_size < 52 {
                        return Err(DsdContainerError::Truncated("DSF fmt chunk"));
                    }
                    let payload = &file[offset + 12..chunk_end];
                    let version = read_u32_le(payload, 0)?;
                    let format_id = read_u32_le(payload, 4)?;
                    let channels = read_u32_le(payload, 12)?;
                    let sample_rate = read_u32_le(payload, 16)?;
                    let bits_per_sample = read_u32_le(payload, 20)?;
                    let sample_count = read_u64_le(payload, 24)?;
                    let block_size = read_u32_le(payload, 32)?;
                    if version != 1 || format_id != 0 || bits_per_sample != 1 {
                        return Err(DsdContainerError::UnsupportedFormat("DSF format fields"));
                    }
                    let channels = u16::try_from(channels)
                        .map_err(|_| DsdContainerError::InvalidChannelCount(u16::MAX))?;
                    validate_stream(channels, sample_rate)?;
                    if sample_count == 0 || block_size == 0 {
                        return Err(DsdContainerError::InvalidSampleCount);
                    }
                    format = Some((channels, sample_rate, sample_count, block_size));
                }
                b"data" => {
                    data_range = Some((offset + 12, chunk_end - (offset + 12)));
                }
                _ => {}
            }
            offset = chunk_end;
        }

        let (channels, sample_rate, sample_count, block_size) =
            format.ok_or(DsdContainerError::MissingFormatChunk)?;
        let (data_offset, data_len) = data_range.ok_or(DsdContainerError::MissingDataChunk)?;
        let bits_per_block = u64::from(block_size)
            .checked_mul(8)
            .ok_or(DsdContainerError::OffsetOverflow)?;
        let blocks = sample_count
            .checked_add(bits_per_block - 1)
            .ok_or(DsdContainerError::OffsetOverflow)?
            / bits_per_block;
        let minimum_payload = blocks
            .checked_mul(u64::from(block_size))
            .and_then(|value| value.checked_mul(u64::from(channels)))
            .ok_or(DsdContainerError::OffsetOverflow)?;
        if (data_len as u64) < minimum_payload {
            return Err(DsdContainerError::Truncated("DSF channel block payload"));
        }

        Ok(Self {
            info: DsdContainerInfo {
                kind: DsdContainerKind::Dsf,
                compression: DsdCompression::Dsd,
                sample_rate_hz: sample_rate,
                channels,
                sample_count_per_channel: Some(sample_count),
                bit_order: DsdBitOrder::LeastSignificantBitFirst,
                block_size_per_channel: Some(block_size),
                data_offset,
                data_len,
            },
            data: &file[data_offset..data_offset + data_len],
            dst_frames: Vec::new(),
            dst_frame_rate: None,
        })
    }

    fn parse_dsdiff(bytes: &'a [u8]) -> Result<Self, DsdContainerError> {
        if bytes.len() < 16 || &bytes[12..16] != b"DSD " {
            return Err(DsdContainerError::Truncated("DSDIFF FRM8 header"));
        }
        let form_size = read_u64_be(bytes, 4)?;
        let form_end = 12usize
            .checked_add(usize::try_from(form_size).map_err(|_| DsdContainerError::OffsetOverflow)?)
            .ok_or(DsdContainerError::OffsetOverflow)?;
        if form_size < 4 || form_end > bytes.len() {
            return Err(DsdContainerError::Truncated("DSDIFF form"));
        }

        let mut offset = 16usize;
        let mut sample_rate = None;
        let mut channels = None;
        let mut compression = None;
        let mut data_range = None;
        let mut dst_frames = Vec::new();
        let mut dst_frame_rate = None;

        while offset < form_end {
            if form_end - offset < 12 {
                return Err(DsdContainerError::Truncated("DSDIFF chunk header"));
            }
            let id = &bytes[offset..offset + 4];
            let chunk_size = read_u64_be(bytes, offset + 4)?;
            let payload_start = offset + 12;
            let payload_len =
                usize::try_from(chunk_size).map_err(|_| DsdContainerError::OffsetOverflow)?;
            let payload_end = payload_start
                .checked_add(payload_len)
                .ok_or(DsdContainerError::OffsetOverflow)?;
            if payload_end > form_end {
                return Err(DsdContainerError::Truncated("DSDIFF chunk payload"));
            }

            match id {
                b"PROP" => {
                    if payload_len < 4 || &bytes[payload_start..payload_start + 4] != b"SND " {
                        return Err(DsdContainerError::InvalidChunk("DSDIFF PROP"));
                    }
                    let mut property_offset = payload_start + 4;
                    while property_offset < payload_end {
                        if payload_end - property_offset < 12 {
                            return Err(DsdContainerError::Truncated("DSDIFF property header"));
                        }
                        let property_id = &bytes[property_offset..property_offset + 4];
                        let property_size = read_u64_be(bytes, property_offset + 4)?;
                        let property_start = property_offset + 12;
                        let property_len = usize::try_from(property_size)
                            .map_err(|_| DsdContainerError::OffsetOverflow)?;
                        let property_end = property_start
                            .checked_add(property_len)
                            .ok_or(DsdContainerError::OffsetOverflow)?;
                        if property_end > payload_end {
                            return Err(DsdContainerError::Truncated("DSDIFF property"));
                        }
                        match property_id {
                            b"FS  " if property_len >= 4 => {
                                sample_rate = Some(read_u32_be(bytes, property_start)?);
                            }
                            b"CHNL" if property_len >= 2 => {
                                channels = Some(read_u16_be(bytes, property_start)?);
                            }
                            b"CMPR" if property_len >= 5 => {
                                let mut id = [0; 4];
                                id.copy_from_slice(&bytes[property_start..property_start + 4]);
                                let name_len = bytes[property_start + 4] as usize;
                                if property_len < 5 + name_len {
                                    return Err(DsdContainerError::Truncated(
                                        "DSDIFF compression name",
                                    ));
                                }
                                compression = Some(match &id {
                                    b"DSD " => DsdCompression::Dsd,
                                    b"DST " => DsdCompression::Dst,
                                    _ => return Err(DsdContainerError::UnsupportedCompression(id)),
                                });
                            }
                            _ => {}
                        }
                        property_offset = property_end
                            .checked_add(property_len & 1)
                            .ok_or(DsdContainerError::OffsetOverflow)?;
                    }
                }
                b"DSD " => {
                    if compression != Some(DsdCompression::Dsd) {
                        return Err(DsdContainerError::InvalidChunk(
                            "DSD payload/compression mismatch",
                        ));
                    }
                    if data_range.is_some() {
                        return Err(DsdContainerError::InvalidChunk(
                            "multiple DSDIFF audio payloads",
                        ));
                    }
                    data_range = Some((payload_start, payload_len));
                }
                b"DST " => {
                    if compression != Some(DsdCompression::Dst) {
                        return Err(DsdContainerError::InvalidChunk(
                            "DST payload/compression mismatch",
                        ));
                    }
                    if data_range.is_some() {
                        return Err(DsdContainerError::InvalidChunk(
                            "multiple DSDIFF audio payloads",
                        ));
                    }
                    let (frame_rate, frames) =
                        parse_dst_sound_data(bytes, payload_start, payload_end)?;
                    dst_frame_rate = Some(frame_rate);
                    dst_frames = frames;
                    data_range = Some((payload_start, payload_len));
                }
                _ => {}
            }
            offset = payload_end
                .checked_add(payload_len & 1)
                .ok_or(DsdContainerError::OffsetOverflow)?;
        }

        let channels = channels.ok_or(DsdContainerError::MissingFormatChunk)?;
        let sample_rate = sample_rate.ok_or(DsdContainerError::MissingFormatChunk)?;
        validate_stream(channels, sample_rate)?;
        let compression = compression.ok_or(DsdContainerError::MissingCompression)?;
        let (data_offset, data_len) = data_range.ok_or(DsdContainerError::MissingDataChunk)?;
        if compression == DsdCompression::Dsd && data_len % usize::from(channels) != 0 {
            return Err(DsdContainerError::InvalidSampleCount);
        }
        let sample_count = if compression == DsdCompression::Dsd {
            Some((data_len as u64 / u64::from(channels)) * 8)
        } else {
            None
        };

        Ok(Self {
            info: DsdContainerInfo {
                kind: DsdContainerKind::Dsdiff,
                compression,
                sample_rate_hz: sample_rate,
                channels,
                sample_count_per_channel: sample_count,
                bit_order: DsdBitOrder::MostSignificantBitFirst,
                block_size_per_channel: None,
                data_offset,
                data_len,
            },
            data: &bytes[data_offset..data_offset + data_len],
            dst_frames,
            dst_frame_rate,
        })
    }
}

fn parse_dst_sound_data<'a>(
    bytes: &'a [u8],
    start: usize,
    end: usize,
) -> Result<(u16, Vec<DstFrame<'a>>), DsdContainerError> {
    let mut offset = start;
    if end.saturating_sub(offset) < 18 {
        return Err(DsdContainerError::Truncated("DST FRTE chunk"));
    }
    if &bytes[offset..offset + 4] != b"FRTE" {
        return Err(DsdContainerError::InvalidChunk("DST FRTE must be first"));
    }
    let info_size = read_u64_be(bytes, offset + 4)?;
    if info_size != 6 {
        return Err(DsdContainerError::InvalidChunk("DST FRTE size"));
    }
    let declared_frames = read_u32_be(bytes, offset + 12)?;
    let frame_rate = read_u16_be(bytes, offset + 16)?;
    if frame_rate != 75 || declared_frames == 0 {
        return Err(DsdContainerError::InvalidChunk("DST FRTE values"));
    }
    offset += 18;
    let mut frames: Vec<DstFrame<'a>> = Vec::new();
    while offset < end {
        if end - offset < 12 {
            return Err(DsdContainerError::Truncated("DST local chunk header"));
        }
        let id = &bytes[offset..offset + 4];
        let size = usize::try_from(read_u64_be(bytes, offset + 4)?)
            .map_err(|_| DsdContainerError::OffsetOverflow)?;
        let data_start = offset + 12;
        let data_end = data_start
            .checked_add(size)
            .ok_or(DsdContainerError::OffsetOverflow)?;
        let chunk_end = data_end
            .checked_add(size & 1)
            .ok_or(DsdContainerError::OffsetOverflow)?;
        if chunk_end > end {
            return Err(DsdContainerError::Truncated("DST local chunk payload"));
        }
        match id {
            b"DSTF" => {
                if size == 0 || frames.len() >= declared_frames as usize {
                    return Err(DsdContainerError::InvalidChunk("DST frame count or size"));
                }
                frames.push(DstFrame {
                    data: &bytes[data_start..data_end],
                    expected_crc32: None,
                });
            }
            b"DSTC" => {
                if size != 4 {
                    return Err(DsdContainerError::InvalidChunk("DSTC CRC size"));
                }
                let frame = frames.last_mut().ok_or(DsdContainerError::InvalidChunk(
                    "DSTC without preceding DSTF",
                ))?;
                if frame.expected_crc32.is_some() {
                    return Err(DsdContainerError::InvalidChunk("duplicate DSTC for frame"));
                }
                frame.expected_crc32 = Some(read_u32_be(bytes, data_start)?);
            }
            _ => {
                return Err(DsdContainerError::InvalidChunk(
                    "unsupported DST local chunk",
                ))
            }
        }
        offset = chunk_end;
    }
    if frames.len() != declared_frames as usize {
        return Err(DsdContainerError::InvalidChunk("DST frame count mismatch"));
    }
    let crc_frames = frames
        .iter()
        .filter(|frame| frame.expected_crc32.is_some())
        .count();
    if crc_frames != 0 && crc_frames != frames.len() {
        return Err(DsdContainerError::InvalidChunk(
            "incomplete DSTC checksum set",
        ));
    }
    Ok((frame_rate, frames))
}

fn validate_stream(channels: u16, sample_rate: u32) -> Result<(), DsdContainerError> {
    if !(1..=8).contains(&channels) {
        return Err(DsdContainerError::InvalidChannelCount(channels));
    }
    if sample_rate == 0 {
        return Err(DsdContainerError::InvalidSampleRate);
    }
    Ok(())
}

fn read_u16_be(bytes: &[u8], offset: usize) -> Result<u16, DsdContainerError> {
    let value = bytes
        .get(offset..offset + 2)
        .ok_or(DsdContainerError::Truncated("16-bit field"))?;
    Ok(u16::from_be_bytes([value[0], value[1]]))
}

fn read_u32_be(bytes: &[u8], offset: usize) -> Result<u32, DsdContainerError> {
    let value = bytes
        .get(offset..offset + 4)
        .ok_or(DsdContainerError::Truncated("32-bit field"))?;
    Ok(u32::from_be_bytes([value[0], value[1], value[2], value[3]]))
}

fn read_u64_be(bytes: &[u8], offset: usize) -> Result<u64, DsdContainerError> {
    let value = bytes
        .get(offset..offset + 8)
        .ok_or(DsdContainerError::Truncated("64-bit field"))?;
    Ok(u64::from_be_bytes([
        value[0], value[1], value[2], value[3], value[4], value[5], value[6], value[7],
    ]))
}

fn read_u32_le(bytes: &[u8], offset: usize) -> Result<u32, DsdContainerError> {
    let value = bytes
        .get(offset..offset + 4)
        .ok_or(DsdContainerError::Truncated("32-bit field"))?;
    Ok(u32::from_le_bytes([value[0], value[1], value[2], value[3]]))
}

fn read_u64_le(bytes: &[u8], offset: usize) -> Result<u64, DsdContainerError> {
    let value = bytes
        .get(offset..offset + 8)
        .ok_or(DsdContainerError::Truncated("64-bit field"))?;
    Ok(u64::from_le_bytes([
        value[0], value[1], value[2], value[3], value[4], value[5], value[6], value[7],
    ]))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dsf_fixture() -> Vec<u8> {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"DSD ");
        bytes.extend_from_slice(&28u64.to_le_bytes());
        bytes.extend_from_slice(&100u64.to_le_bytes());
        bytes.extend_from_slice(&0u64.to_le_bytes());
        bytes.extend_from_slice(b"fmt ");
        bytes.extend_from_slice(&52u64.to_le_bytes());
        bytes.extend_from_slice(&1u32.to_le_bytes());
        bytes.extend_from_slice(&0u32.to_le_bytes());
        bytes.extend_from_slice(&2u32.to_le_bytes());
        bytes.extend_from_slice(&2u32.to_le_bytes());
        bytes.extend_from_slice(&2_822_400u32.to_le_bytes());
        bytes.extend_from_slice(&1u32.to_le_bytes());
        bytes.extend_from_slice(&16u64.to_le_bytes());
        bytes.extend_from_slice(&2u32.to_le_bytes());
        bytes.extend_from_slice(&0u32.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&16u64.to_le_bytes());
        bytes.extend_from_slice(&[0x01, 0x02, 0x03, 0x04]);
        let file_size = bytes.len() as u64;
        bytes[12..20].copy_from_slice(&file_size.to_le_bytes());
        bytes
    }

    fn dsdiff_fixture(compression: &[u8; 4]) -> Vec<u8> {
        let mut properties = Vec::new();
        properties.extend_from_slice(b"SND ");
        properties.extend_from_slice(b"FS  ");
        properties.extend_from_slice(&4u64.to_be_bytes());
        properties.extend_from_slice(&2_822_400u32.to_be_bytes());
        properties.extend_from_slice(b"CHNL");
        properties.extend_from_slice(&2u64.to_be_bytes());
        properties.extend_from_slice(&2u16.to_be_bytes());
        properties.extend_from_slice(b"CMPR");
        properties.extend_from_slice(&6u64.to_be_bytes());
        properties.extend_from_slice(compression);
        properties.extend_from_slice(&[1, b'D']);
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"FRM8");
        bytes.extend_from_slice(&0u64.to_be_bytes());
        bytes.extend_from_slice(b"DSD ");
        bytes.extend_from_slice(b"PROP");
        bytes.extend_from_slice(&(properties.len() as u64).to_be_bytes());
        bytes.extend_from_slice(&properties);
        if properties.len() % 2 != 0 {
            bytes.push(0);
        }
        if compression == b"DSD " {
            bytes.extend_from_slice(b"DSD ");
            bytes.extend_from_slice(&4u64.to_be_bytes());
            bytes.extend_from_slice(&[0x80, 0x40, 0x20, 0x10]);
        } else {
            let mut dst = Vec::new();
            dst.extend_from_slice(b"FRTE");
            dst.extend_from_slice(&6u64.to_be_bytes());
            dst.extend_from_slice(&1u32.to_be_bytes());
            dst.extend_from_slice(&75u16.to_be_bytes());
            dst.extend_from_slice(b"DSTF");
            dst.extend_from_slice(&4u64.to_be_bytes());
            dst.extend_from_slice(&[0x80, 0x40, 0x20, 0x10]);
            bytes.extend_from_slice(b"DST ");
            bytes.extend_from_slice(&(dst.len() as u64).to_be_bytes());
            bytes.extend_from_slice(&dst);
        }
        let form_size = (bytes.len() - 12) as u64;
        bytes[4..12].copy_from_slice(&form_size.to_be_bytes());
        bytes
    }

    #[test]
    fn parses_dsf_metadata_and_borrows_channel_block_payload() {
        let bytes = dsf_fixture();
        let parsed = DsdContainer::parse(&bytes).unwrap();
        assert_eq!(parsed.info.kind, DsdContainerKind::Dsf);
        assert_eq!(parsed.info.sample_rate_hz, 2_822_400);
        assert_eq!(parsed.info.channels, 2);
        assert_eq!(parsed.info.sample_count_per_channel, Some(16));
        assert_eq!(parsed.info.bit_order, DsdBitOrder::LeastSignificantBitFirst);
        assert_eq!(parsed.data, &[1, 2, 3, 4]);
    }

    #[test]
    fn parses_uncompressed_dsdiff_payload_and_sample_count() {
        let bytes = dsdiff_fixture(b"DSD ");
        let parsed = DsdContainer::parse(&bytes).unwrap();
        assert_eq!(parsed.info.kind, DsdContainerKind::Dsdiff);
        assert_eq!(parsed.info.compression, DsdCompression::Dsd);
        assert_eq!(parsed.info.sample_count_per_channel, Some(16));
        assert_eq!(parsed.info.bit_order, DsdBitOrder::MostSignificantBitFirst);
        assert_eq!(parsed.data, &[0x80, 0x40, 0x20, 0x10]);
    }

    #[test]
    fn recognizes_dst_without_claiming_it_is_decoded() {
        let bytes = dsdiff_fixture(b"DST ");
        let parsed = DsdContainer::parse(&bytes).unwrap();
        assert_eq!(parsed.info.compression, DsdCompression::Dst);
        assert_eq!(parsed.info.sample_count_per_channel, None);
        assert_eq!(parsed.dst_frame_rate, Some(75));
        assert_eq!(parsed.dst_frames.len(), 1);
        assert_eq!(parsed.dst_frames[0].data, &[0x80, 0x40, 0x20, 0x10]);
        assert_eq!(parsed.dst_frames[0].expected_crc32, None);
    }

    #[test]
    fn parses_interleaved_dstc_checksum() {
        let mut bytes = dsdiff_fixture(b"DST ");
        let dst_chunk = bytes
            .windows(4)
            .rposition(|window| window == b"DST ")
            .unwrap();
        let frame_chunk = bytes
            .windows(4)
            .position(|window| window == b"DSTF")
            .unwrap();
        let crc_chunk = [
            b'D', b'S', b'T', b'C', 0, 0, 0, 0, 0, 0, 0, 4, 0x12, 0x34, 0x56, 0x78,
        ];
        let insert_at = frame_chunk + 16;
        bytes.splice(insert_at..insert_at, crc_chunk);
        let old_size = read_u64_be(&bytes, dst_chunk + 4).unwrap();
        bytes[dst_chunk + 4..dst_chunk + 12].copy_from_slice(&(old_size + 16).to_be_bytes());
        let form_size = (bytes.len() - 12) as u64;
        bytes[4..12].copy_from_slice(&form_size.to_be_bytes());

        let parsed = DsdContainer::parse(&bytes).unwrap();
        assert_eq!(parsed.dst_frames[0].expected_crc32, Some(0x1234_5678));
    }

    #[test]
    fn rejects_dst_frame_count_and_rate_mismatches() {
        let mut wrong_count = dsdiff_fixture(b"DST ");
        let frte = wrong_count
            .windows(4)
            .position(|window| window == b"FRTE")
            .unwrap();
        wrong_count[frte + 12..frte + 16].copy_from_slice(&2u32.to_be_bytes());
        assert!(matches!(
            DsdContainer::parse(&wrong_count),
            Err(DsdContainerError::InvalidChunk("DST frame count mismatch"))
        ));

        let mut wrong_rate = dsdiff_fixture(b"DST ");
        let frte = wrong_rate
            .windows(4)
            .position(|window| window == b"FRTE")
            .unwrap();
        wrong_rate[frte + 16..frte + 18].copy_from_slice(&60u16.to_be_bytes());
        assert!(matches!(
            DsdContainer::parse(&wrong_rate),
            Err(DsdContainerError::InvalidChunk("DST FRTE values"))
        ));
    }

    #[test]
    fn rejects_partial_dstc_checksum_sets() {
        let mut bytes = dsdiff_fixture(b"DST ");
        let dst_chunk = bytes
            .windows(4)
            .rposition(|window| window == b"DST ")
            .unwrap();
        let frame_chunk = bytes
            .windows(4)
            .position(|window| window == b"DSTF")
            .unwrap();
        let crc_chunk = [
            b'D', b'S', b'T', b'C', 0, 0, 0, 0, 0, 0, 0, 4, 0x12, 0x34, 0x56, 0x78,
        ];
        bytes.splice(frame_chunk + 16..frame_chunk + 16, crc_chunk);
        let second_frame = [
            b'D', b'S', b'T', b'F', 0, 0, 0, 0, 0, 0, 0, 4, 0x11, 0x22, 0x33, 0x44,
        ];
        bytes.extend_from_slice(&second_frame);
        let old_size = read_u64_be(&bytes, dst_chunk + 4).unwrap();
        bytes[dst_chunk + 4..dst_chunk + 12].copy_from_slice(&(old_size + 32).to_be_bytes());
        let form_size = (bytes.len() - 12) as u64;
        bytes[4..12].copy_from_slice(&form_size.to_be_bytes());
        let frte = bytes
            .windows(4)
            .position(|window| window == b"FRTE")
            .unwrap();
        bytes[frte + 12..frte + 16].copy_from_slice(&2u32.to_be_bytes());

        assert!(matches!(
            DsdContainer::parse(&bytes),
            Err(DsdContainerError::InvalidChunk(
                "incomplete DSTC checksum set"
            ))
        ));
    }

    #[test]
    fn rejects_truncated_and_malformed_containers() {
        assert_eq!(
            DsdContainer::parse(b"DSD "),
            Err(DsdContainerError::Truncated("DSF header"))
        );
        assert_eq!(
            DsdContainer::parse(b"FRM8bad!xxxx"),
            Err(DsdContainerError::Truncated("DSDIFF FRM8 header"))
        );
        let mut bytes = dsf_fixture();
        bytes[4..12].copy_from_slice(&u64::MAX.to_le_bytes());
        assert!(DsdContainer::parse(&bytes).is_err());
    }
}
