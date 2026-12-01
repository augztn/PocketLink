//! Seekable, bounded-memory DSF metadata and channel-block reader.

use std::fmt;
use std::io::{self, Read, Seek, SeekFrom};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DsfStreamInfo {
    pub sample_rate_hz: u32,
    pub channels: u16,
    pub sample_count_per_channel: u64,
    pub block_size_per_channel: u32,
    pub block_count: u64,
    pub data_offset: u64,
    pub data_length: u64,
}

#[derive(Debug)]
pub enum DsfStreamError {
    Io(io::Error),
    InvalidSignature,
    Truncated(&'static str),
    InvalidChunk(&'static str),
    UnsupportedFormat(&'static str),
    InvalidChannelCount(u16),
    InvalidSampleRate,
    InvalidSampleCount,
    BlockSizeTooLarge { requested: usize, maximum: usize },
    BlockIndexOutOfRange(u64),
    BufferTooSmall { required: usize, actual: usize },
    SizeOverflow,
}

impl fmt::Display for DsfStreamError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(error) => write!(f, "DSF I/O error: {error}"),
            Self::InvalidSignature => write!(f, "invalid DSF DSD signature"),
            Self::Truncated(part) => write!(f, "truncated DSF stream: {part}"),
            Self::InvalidChunk(part) => write!(f, "invalid DSF chunk: {part}"),
            Self::UnsupportedFormat(part) => write!(f, "unsupported DSF format: {part}"),
            Self::InvalidChannelCount(channels) => {
                write!(f, "unsupported DSF channel count: {channels}")
            }
            Self::InvalidSampleRate => write!(f, "invalid DSF sample rate"),
            Self::InvalidSampleCount => write!(f, "invalid DSF sample count"),
            Self::BlockSizeTooLarge { requested, maximum } => write!(
                f,
                "DSF channel block is {requested} bytes; configured maximum is {maximum}"
            ),
            Self::BlockIndexOutOfRange(index) => {
                write!(f, "DSF block index {index} is out of range")
            }
            Self::BufferTooSmall { required, actual } => write!(
                f,
                "DSF block buffer has {actual} bytes; {required} bytes are required"
            ),
            Self::SizeOverflow => write!(f, "DSF offset or size overflow"),
        }
    }
}

impl std::error::Error for DsfStreamError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            _ => None,
        }
    }
}

impl From<io::Error> for DsfStreamError {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DsfStreamConfig {
    /// Prevent untrusted fmt chunks from forcing very large scratch buffers.
    pub max_block_size_per_channel: usize,
}

impl Default for DsfStreamConfig {
    fn default() -> Self {
        Self {
            max_block_size_per_channel: 1024 * 1024,
        }
    }
}

pub struct DsfStream<R> {
    reader: R,
    info: DsfStreamInfo,
}

impl<R: Read + Seek> DsfStream<R> {
    pub fn open(reader: R) -> Result<Self, DsfStreamError> {
        Self::open_with_config(reader, DsfStreamConfig::default())
    }

    pub fn open_with_config(
        mut reader: R,
        config: DsfStreamConfig,
    ) -> Result<Self, DsfStreamError> {
        let actual_length = reader.seek(SeekFrom::End(0))?;
        if actual_length < 28 {
            return Err(DsfStreamError::Truncated("DSF header"));
        }

        reader.seek(SeekFrom::Start(0))?;
        let mut header = [0u8; 28];
        reader.read_exact(&mut header)?;
        if &header[..4] != b"DSD " {
            return Err(DsfStreamError::InvalidSignature);
        }
        let header_size = u64::from_le_bytes(header[4..12].try_into().unwrap());
        let file_size = u64::from_le_bytes(header[12..20].try_into().unwrap());
        if header_size != 28 || file_size < header_size || file_size > actual_length {
            return Err(DsfStreamError::InvalidChunk("DSF header size"));
        }

        let mut format = None;
        let mut data = None;
        let mut offset = header_size;
        while offset < file_size {
            if file_size - offset < 12 {
                return Err(DsfStreamError::Truncated("DSF chunk header"));
            }
            reader.seek(SeekFrom::Start(offset))?;
            let mut chunk_header = [0u8; 12];
            reader.read_exact(&mut chunk_header)?;
            let id = &chunk_header[..4];
            let chunk_size = u64::from_le_bytes(chunk_header[4..12].try_into().unwrap());
            if chunk_size < 12 {
                return Err(DsfStreamError::InvalidChunk("chunk size"));
            }
            let chunk_end = offset
                .checked_add(chunk_size)
                .ok_or(DsfStreamError::SizeOverflow)?;
            if chunk_end > file_size {
                return Err(DsfStreamError::Truncated("chunk payload"));
            }

            match id {
                b"fmt " => {
                    if format.is_some() {
                        return Err(DsfStreamError::InvalidChunk("duplicate fmt chunk"));
                    }
                    if chunk_size < 52 {
                        return Err(DsfStreamError::Truncated("fmt chunk"));
                    }
                    let mut fields = [0u8; 40];
                    reader.read_exact(&mut fields)?;
                    let version = read_u32_le(&fields, 0);
                    let format_id = read_u32_le(&fields, 4);
                    let channels_raw = read_u32_le(&fields, 12);
                    let sample_rate_hz = read_u32_le(&fields, 16);
                    let bits_per_sample = read_u32_le(&fields, 20);
                    let sample_count_per_channel = read_u64_le(&fields, 24);
                    let block_size_per_channel = read_u32_le(&fields, 32);
                    if version != 1 || format_id != 0 || bits_per_sample != 1 {
                        return Err(DsfStreamError::UnsupportedFormat("fmt fields"));
                    }
                    let channels = u16::try_from(channels_raw)
                        .map_err(|_| DsfStreamError::InvalidChannelCount(u16::MAX))?;
                    if !(1..=8).contains(&channels) {
                        return Err(DsfStreamError::InvalidChannelCount(channels));
                    }
                    if sample_rate_hz == 0 {
                        return Err(DsfStreamError::InvalidSampleRate);
                    }
                    if sample_count_per_channel == 0 || block_size_per_channel == 0 {
                        return Err(DsfStreamError::InvalidSampleCount);
                    }
                    let block_size = usize::try_from(block_size_per_channel)
                        .map_err(|_| DsfStreamError::SizeOverflow)?;
                    if block_size > config.max_block_size_per_channel {
                        return Err(DsfStreamError::BlockSizeTooLarge {
                            requested: block_size,
                            maximum: config.max_block_size_per_channel,
                        });
                    }
                    format = Some((
                        sample_rate_hz,
                        channels,
                        sample_count_per_channel,
                        block_size_per_channel,
                    ));
                }
                b"data" => {
                    if data.is_some() {
                        return Err(DsfStreamError::InvalidChunk("duplicate data chunk"));
                    }
                    data = Some((offset + 12, chunk_size - 12));
                }
                _ => {}
            }
            offset = chunk_end;
        }

        let (sample_rate_hz, channels, sample_count_per_channel, block_size_per_channel) =
            format.ok_or(DsfStreamError::InvalidChunk("missing fmt chunk"))?;
        let (data_offset, data_length) =
            data.ok_or(DsfStreamError::InvalidChunk("missing data chunk"))?;
        let bits_per_block = u64::from(block_size_per_channel)
            .checked_mul(8)
            .ok_or(DsfStreamError::SizeOverflow)?;
        let block_count = sample_count_per_channel
            .checked_add(bits_per_block - 1)
            .ok_or(DsfStreamError::SizeOverflow)?
            / bits_per_block;
        let required_data_length = block_count
            .checked_mul(u64::from(block_size_per_channel))
            .and_then(|length| length.checked_mul(u64::from(channels)))
            .ok_or(DsfStreamError::SizeOverflow)?;
        if data_length < required_data_length {
            return Err(DsfStreamError::Truncated("channel block data"));
        }

        Ok(Self {
            reader,
            info: DsfStreamInfo {
                sample_rate_hz,
                channels,
                sample_count_per_channel,
                block_size_per_channel,
                block_count,
                data_offset,
                data_length,
            },
        })
    }

    pub fn info(&self) -> &DsfStreamInfo {
        &self.info
    }

    /// Read one channel-block group into caller-owned channel-planar storage.
    ///
    /// The returned byte count is the number of bytes written. The final block
    /// may be shorter than the configured per-channel block size.
    pub fn read_block_into(
        &mut self,
        block_index: u64,
        output: &mut [u8],
    ) -> Result<usize, DsfStreamError> {
        if block_index >= self.info.block_count {
            return Err(DsfStreamError::BlockIndexOutOfRange(block_index));
        }
        let block_bits = u64::from(self.info.block_size_per_channel)
            .checked_mul(8)
            .ok_or(DsfStreamError::SizeOverflow)?;
        let first_bit = block_index
            .checked_mul(block_bits)
            .ok_or(DsfStreamError::SizeOverflow)?;
        let remaining_bits = self.info.sample_count_per_channel - first_bit;
        let valid_bits = remaining_bits.min(block_bits);
        let bytes_per_channel = usize::try_from(
            valid_bits
                .checked_add(7)
                .ok_or(DsfStreamError::SizeOverflow)?
                / 8,
        )
        .map_err(|_| DsfStreamError::SizeOverflow)?;
        let required = bytes_per_channel
            .checked_mul(usize::from(self.info.channels))
            .ok_or(DsfStreamError::SizeOverflow)?;
        if output.len() < required {
            return Err(DsfStreamError::BufferTooSmall {
                required,
                actual: output.len(),
            });
        }

        for channel in 0..usize::from(self.info.channels) {
            let block_number = block_index
                .checked_mul(u64::from(self.info.channels))
                .and_then(|base| base.checked_add(channel as u64))
                .ok_or(DsfStreamError::SizeOverflow)?;
            let relative_offset = block_number
                .checked_mul(u64::from(self.info.block_size_per_channel))
                .ok_or(DsfStreamError::SizeOverflow)?;
            let absolute_offset = self
                .info
                .data_offset
                .checked_add(relative_offset)
                .ok_or(DsfStreamError::SizeOverflow)?;
            self.reader.seek(SeekFrom::Start(absolute_offset))?;
            let start = channel * bytes_per_channel;
            self.reader
                .read_exact(&mut output[start..start + bytes_per_channel])?;
        }

        Ok(required)
    }
}

fn read_u32_le(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(bytes[offset..offset + 4].try_into().unwrap())
}

fn read_u64_le(bytes: &[u8], offset: usize) -> u64 {
    u64::from_le_bytes(bytes[offset..offset + 8].try_into().unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&((payload.len() as u64) + 12).to_le_bytes());
        output.extend_from_slice(payload);
    }

    fn fixture(sample_count: u64, block_size: u32) -> Vec<u8> {
        let channels = 2u32;
        let blocks = (sample_count + u64::from(block_size) * 8 - 1)
            / (u64::from(block_size) * 8);
        let mut format = Vec::new();
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
        format.extend_from_slice(&channels.to_le_bytes());
        format.extend_from_slice(&2_822_400u32.to_le_bytes());
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&sample_count.to_le_bytes());
        format.extend_from_slice(&block_size.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());

        let mut body = Vec::new();
        chunk(b"fmt ", &format, &mut body);
        let mut data = Vec::new();
        for _ in 0..blocks {
            let start = data.len();
            data.resize(start + block_size as usize, 0x96);
            let start = data.len();
            data.resize(start + block_size as usize, 0x69);
        }
        chunk(b"data", &data, &mut body);

        let file_size = 28 + body.len() as u64;
        let mut file = b"DSD ".to_vec();
        file.extend_from_slice(&28u64.to_le_bytes());
        file.extend_from_slice(&file_size.to_le_bytes());
        file.extend_from_slice(&0u64.to_le_bytes());
        file.extend_from_slice(&body);
        file
    }

    #[test]
    fn parses_and_reads_channel_blocks_without_loading_the_file() {
        let mut stream = DsfStream::open(Cursor::new(fixture(255, 4))).unwrap();
        assert_eq!(stream.info().sample_rate_hz, 2_822_400);
        assert_eq!(stream.info().channels, 2);
        assert_eq!(stream.info().block_count, 8);
        let mut block = [0; 8];
        assert_eq!(stream.read_block_into(0, &mut block).unwrap(), 8);
        assert_eq!(&block[..4], &[0x96; 4]);
        assert_eq!(&block[4..], &[0x69; 4]);
        assert!(matches!(
            stream.read_block_into(8, &mut block),
            Err(DsfStreamError::BlockIndexOutOfRange(8))
        ));
    }

    #[test]
    fn rejects_short_block_buffers_and_oversized_blocks() {
        let mut stream = DsfStream::open(Cursor::new(fixture(255, 4))).unwrap();
        assert!(matches!(
            stream.read_block_into(0, &mut [0; 7]),
            Err(DsfStreamError::BufferTooSmall {
                required: 8,
                actual: 7
            })
        ));
        let result = DsfStream::open_with_config(
            Cursor::new(fixture(255, 4)),
            DsfStreamConfig {
                max_block_size_per_channel: 2,
            },
        );
        assert!(matches!(
            result,
            Err(DsfStreamError::BlockSizeTooLarge {
                requested: 4,
                maximum: 2
            })
        ));
    }

    #[test]
    fn rejects_truncated_channel_block_payload() {
        let mut file = fixture(255, 4);
        file.truncate(file.len() - 1);
        assert!(DsfStream::open(Cursor::new(file)).is_err());
    }
}
