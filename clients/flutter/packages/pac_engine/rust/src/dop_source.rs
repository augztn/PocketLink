//! DoP PCM source for uncompressed DSF and DSDIFF streams.
//!
//! DoP is a packed-S24 carrier, not ordinary PCM. This source is only useful
//! when the Android output has an exact USB BIT_PERFECT mixer profile.

use crate::dop::DopEncoder;
use crate::dsdiff_stream::{DsdiffCompression, DsdiffStream, DsdiffStreamError};
use crate::dsf_stream::{DsfStream, DsfStreamError};
use crate::source::{PcmSource, PcmSourceError};
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use std::io::{Read, Seek};

const MAX_DOP_FRAMES_PER_READ: usize = 4096;

enum DsdInput<R> {
    Dsf {
        stream: DsfStream<R>,
        block_index: u64,
        raw: Vec<u8>,
        pending: Vec<u8>,
        pending_offset: usize,
        remaining_channel_bytes: u64,
        block_size: usize,
    },
    Dsdiff {
        stream: DsdiffStream<R>,
        payload_offset: u64,
    },
}

impl<R: Read + Seek> DsdInput<R> {
    fn read_bytes(&mut self, channels: usize, output: &mut [u8]) -> Result<usize, PcmSourceError> {
        match self {
            Self::Dsf {
                stream,
                block_index,
                raw,
                pending,
                pending_offset,
                remaining_channel_bytes,
                block_size,
            } => {
                let mut written = 0usize;
                while written < output.len() {
                    if *pending_offset < pending.len() {
                        let count = (pending.len() - *pending_offset).min(output.len() - written);
                        output[written..written + count]
                            .copy_from_slice(&pending[*pending_offset..*pending_offset + count]);
                        *pending_offset += count;
                        written += count;
                        continue;
                    }
                    if *remaining_channel_bytes == 0 {
                        break;
                    }
                    let read = stream
                        .read_block_into(*block_index, raw)
                        .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
                    let valid_per_channel = (*remaining_channel_bytes).min(*block_size as u64) as usize;
                    let required = valid_per_channel
                        .checked_mul(channels)
                        .ok_or(PcmSourceError::OffsetOverflow)?;
                    pending.clear();
                    if pending.capacity() < required {
                        return Err(PcmSourceError::Decode(
                            "PAC DoP DSF block exceeded its preallocated buffer.".into(),
                        ));
                    }
                    for byte_index in 0..valid_per_channel {
                        for channel in 0..channels {
                            pending.push(raw[channel * *block_size + byte_index].reverse_bits());
                        }
                    }
                    if read < required {
                        return Err(PcmSourceError::Decode(
                            "PAC DoP DSF block is truncated.".into(),
                        ));
                    }
                    *remaining_channel_bytes -= valid_per_channel as u64;
                    *block_index = block_index
                        .checked_add(1)
                        .ok_or(PcmSourceError::OffsetOverflow)?;
                    *pending_offset = 0;
                }
                Ok(written)
            }
            Self::Dsdiff {
                stream,
                payload_offset,
                scratch: _,
            } => {
                let read = stream
                    .read_dsd_into(*payload_offset, output)
                    .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
                *payload_offset = payload_offset
                    .checked_add(read as u64)
                    .ok_or(PcmSourceError::OffsetOverflow)?;
                Ok(read)
            }
        }
    }
}

/// Sequential DoP source for uncompressed DSD containers. DSF's channel blocks
/// and LSB-first bytes are normalized to interleaved MSB-first DSD before
/// marker framing. DSDIFF already stores interleaved MSB-first bytes.
pub struct DopPcmSource<R> {
    input: DsdInput<R>,
    format: PcmFormat,
    total_frames: u64,
    position_frames: u64,
    channels: usize,
    encoder: DopEncoder,
    dsd_scratch: Vec<u8>,
}

impl<R: Read + Seek> DopPcmSource<R> {
    pub fn open_dsf(reader: R) -> Result<Self, String> {
        let stream = DsfStream::open(reader).map_err(|error| error.to_string())?;
        let info = stream.info().clone();
        let channels = usize::from(info.channels);
        let layout = channel_layout(info.channels)?;
        let (format, total_frames) = carrier_format(info.sample_rate_hz, info.sample_count_per_channel, layout)?;
        if info.sample_count_per_channel % 16 != 0 {
            return Err("DSF DSD length is not aligned to complete DoP frames.".into());
        }
        let block_size = usize::try_from(info.block_size_per_channel)
            .map_err(|_| "DSF block size exceeds addressable memory.")?;
        let raw_len = block_size
            .checked_mul(channels)
            .ok_or("DSF block buffer size overflow.")?;
        let mut raw = Vec::new();
        raw.try_reserve_exact(raw_len)
            .map_err(|_| "Could not allocate the bounded DoP DSF block buffer.")?;
        raw.resize(raw_len, 0);
        let max_pending = block_size
            .checked_mul(channels)
            .ok_or("DSF pending buffer size overflow.")?;
        let mut pending = Vec::new();
        pending
            .try_reserve_exact(max_pending)
            .map_err(|_| "Could not allocate the bounded DoP DSF interleave buffer.")?;
        let scratch_len = MAX_DOP_FRAMES_PER_READ
            .checked_mul(channels)
            .and_then(|value| value.checked_mul(2))
            .ok_or("DoP scratch size overflow.")?;
        let mut dsd_scratch = Vec::new();
        dsd_scratch
            .try_reserve_exact(scratch_len)
            .map_err(|_| "Could not allocate the bounded DoP input buffer.")?;
        dsd_scratch.resize(scratch_len, 0);
        Ok(Self {
            input: DsdInput::Dsf {
                stream,
                block_index: 0,
                raw,
                pending,
                pending_offset: 0,
                remaining_channel_bytes: info.sample_count_per_channel / 8,
                block_size,
            },
            format,
            total_frames,
            position_frames: 0,
            channels,
            encoder: DopEncoder::new(channels, 0x05).map_err(|error| error.to_string())?,
            dsd_scratch,
        })
    }

    pub fn open_dsdiff(reader: R) -> Result<Self, String> {
        let stream = DsdiffStream::open(reader).map_err(|error| error.to_string())?;
        let info = stream.info().clone();
        if info.compression != DsdiffCompression::Dsd {
            return Err("DoP currently requires uncompressed DSDIFF; DST DoP is not supported.".into());
        }
        let sample_count = info
            .sample_count_per_channel
            .ok_or("DSDIFF DSD sample count is unavailable.")?;
        if sample_count % 16 != 0 {
            return Err("DSDIFF DSD length is not aligned to complete DoP frames.".into());
        }
        let channels = usize::from(info.channels);
        let layout = channel_layout(info.channels)?;
        let (format, total_frames) = carrier_format(info.sample_rate_hz, sample_count, layout)?;
        let scratch_len = MAX_DOP_FRAMES_PER_READ
            .checked_mul(channels)
            .and_then(|value| value.checked_mul(2))
            .ok_or("DoP scratch size overflow.")?;
        let mut dsd_scratch = Vec::new();
        dsd_scratch
            .try_reserve_exact(scratch_len)
            .map_err(|_| "Could not allocate the bounded DoP input buffer.")?;
        dsd_scratch.resize(scratch_len, 0);
        Ok(Self {
            input: DsdInput::Dsdiff {
                stream,
                payload_offset: 0,
            },
            format,
            total_frames,
            position_frames: 0,
            channels,
            encoder: DopEncoder::new(channels, 0x05).map_err(|error| error.to_string())?,
            dsd_scratch,
        })
    }
}

impl<R: Read + Seek> PcmSource for DopPcmSource<R> {
    fn format(&self) -> PcmFormat {
        self.format
    }

    fn total_frames(&self) -> u64 {
        self.total_frames
    }

    fn position_frames(&self) -> u64 {
        self.position_frames
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        if frame > self.total_frames {
            return Err(PcmSourceError::SeekOutOfRange {
                requested_frame: frame,
                total_frames: self.total_frames,
            });
        }
        Err(PcmSourceError::Decode(
            "seeking is not supported for sequential DoP DSD sources.".into(),
        ))
    }

    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError> {
        let frame_bytes = self
            .format
            .bytes_per_frame()
            .map_err(PcmSourceError::InvalidDestination)?;
        if destination.len() % frame_bytes != 0 {
            return Err(PcmSourceError::InvalidDestination(
                crate::PcmFormatError::PartialFrame {
                    buffer_bytes: destination.len(),
                    frame_bytes,
                },
            ));
        }
        let requested = (destination.len() / frame_bytes)
            .min(MAX_DOP_FRAMES_PER_READ)
            .min(usize::try_from(self.total_frames - self.position_frames).unwrap_or(usize::MAX));
        if requested == 0 {
            return Ok(0);
        }
        let input_bytes = requested
            .checked_mul(self.channels)
            .and_then(|value| value.checked_mul(2))
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let read = self.input.read_bytes(self.channels, &mut self.dsd_scratch[..input_bytes])?;
        if read != input_bytes {
            return Err(PcmSourceError::Decode(format!(
                "DoP source ended early: expected {input_bytes} DSD bytes, read {read}."
            )));
        }
        let output_bytes = self.encoder
            .process(&self.dsd_scratch[..input_bytes], destination)
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        if output_bytes != requested * frame_bytes {
            return Err(PcmSourceError::Decode(
                "DoP encoder returned an unexpected PCM block length.".into(),
            ));
        }
        self.position_frames = self
            .position_frames
            .checked_add(requested as u64)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        Ok(requested)
    }
}

fn channel_layout(channels: u16) -> Result<ChannelLayout, String> {
    match channels {
        1 => Ok(ChannelLayout::Mono),
        2 => Ok(ChannelLayout::Stereo),
        _ => Err(format!(
            "PAC DoP output currently supports mono/stereo, not {channels} channels."
        )),
    }
}

fn carrier_format(
    dsd_sample_rate_hz: u32,
    dsd_sample_count: u64,
    layout: ChannelLayout,
) -> Result<(PcmFormat, u64), String> {
    if dsd_sample_rate_hz % 16 != 0 {
        return Err("DSD sample rate cannot be represented as a DoP carrier.".into());
    }
    let carrier_rate = dsd_sample_rate_hz / 16;
    if !(8_000..=384_000).contains(&carrier_rate) {
        return Err(format!(
            "DoP carrier rate {carrier_rate} Hz is outside Android AudioTrack's supported PAC range."
        ));
    }
    let total_frames = dsd_sample_count / 16;
    let format = PcmFormat::new(carrier_rate, layout, SampleEncoding::Pcm24LePacked)
        .map_err(|error| error.to_string())?;
    Ok((format, total_frames))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn dsf_chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&((payload.len() as u64) + 12).to_le_bytes());
        output.extend_from_slice(payload);
    }

    fn dsf_fixture() -> Vec<u8> {
        let mut format = Vec::new();
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
        format.extend_from_slice(&2_822_400u32.to_le_bytes());
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&256u64.to_le_bytes());
        format.extend_from_slice(&4u32.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());
        let mut body = Vec::new();
        dsf_chunk(b"fmt ", &format, &mut body);
        let mut data = Vec::new();
        for _ in 0..8 {
            data.extend_from_slice(&[0x96; 4]);
            data.extend_from_slice(&[0x69; 4]);
        }
        dsf_chunk(b"data", &data, &mut body);
        let file_size = 28 + body.len() as u64;
        let mut file = b"DSD ".to_vec();
        file.extend_from_slice(&28u64.to_le_bytes());
        file.extend_from_slice(&file_size.to_le_bytes());
        file.extend_from_slice(&0u64.to_le_bytes());
        file.extend_from_slice(&body);
        file
    }

    fn dsdiff_chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&(payload.len() as u64).to_be_bytes());
        output.extend_from_slice(payload);
        if payload.len() % 2 != 0 {
            output.push(0);
        }
    }

    fn dsdiff_fixture() -> Vec<u8> {
        let mut properties = b"SND ".to_vec();
        let mut sample_rate = Vec::new();
        sample_rate.extend_from_slice(&2_822_400u32.to_be_bytes());
        dsdiff_chunk(b"FS  ", &sample_rate, &mut properties);
        let mut channels = 2u16.to_be_bytes().to_vec();
        channels.extend_from_slice(b"L   R   ");
        dsdiff_chunk(b"CHNL", &channels, &mut properties);
        let mut compression = b"DSD ".to_vec();
        compression.push(0);
        dsdiff_chunk(b"CMPR", &compression, &mut properties);
        let mut body = Vec::new();
        dsdiff_chunk(b"PROP", &properties, &mut body);
        let samples: Vec<u8> = (0..64).map(|index| index as u8).collect();
        dsdiff_chunk(b"DSD ", &samples, &mut body);
        let mut file = b"FRM8".to_vec();
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);
        file
    }

    #[test]
    fn dsf_dop_reverses_bits_interleaves_channels_and_alternates_markers() {
        let mut source = DopPcmSource::open_dsf(Cursor::new(dsf_fixture())).unwrap();
        assert_eq!(source.format().sample_rate_hz, 176_400);
        assert_eq!(source.format().encoding, SampleEncoding::Pcm24LePacked);
        assert_eq!(source.total_frames(), 16);
        let mut output = vec![0u8; 16 * 2 * 3];
        assert_eq!(source.read_frames(&mut output).unwrap(), 16);
        assert_eq!(&output[..12], &[0x69, 0x69, 0x05, 0x96, 0x96, 0x05, 0x69, 0x69, 0xFA, 0x96, 0x96, 0xFA]);
        assert_eq!(output[2], 0x05);
        assert_eq!(output[8], 0xFA);
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);
    }

    #[test]
    fn dsdiff_dop_preserves_interleaved_bytes_and_marker_phase() {
        let mut source = DopPcmSource::open_dsdiff(Cursor::new(dsdiff_fixture())).unwrap();
        assert_eq!(source.format().sample_rate_hz, 176_400);
        assert_eq!(source.total_frames(), 16);
        let mut output = vec![0u8; 16 * 2 * 3];
        assert_eq!(source.read_frames(&mut output).unwrap(), 16);
        assert_eq!(&output[..6], &[0, 1, 0x05, 2, 3, 0x05]);
        assert_eq!(&output[6..12], &[4, 5, 0xFA, 6, 7, 0xFA]);
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);
    }

    #[test]
    fn rejects_non_aligned_dsd_and_unsupported_carrier_rates() {
        assert!(DopPcmSource::open_dsf(Cursor::new({
            let mut file = dsf_fixture();
            let fmt = file.windows(4).position(|window| window == b"fmt ").unwrap();
            file[fmt + 12 + 24..fmt + 12 + 32].copy_from_slice(&255u64.to_le_bytes());
            file
        })).is_err());
        assert!(carrier_format(11_289_600, 1024, ChannelLayout::Stereo).is_err());
    }
}
