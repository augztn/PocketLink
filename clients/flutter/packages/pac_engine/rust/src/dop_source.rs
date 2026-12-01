//! Bounded DoP PCM source for DSD-flagged WavPack, DSF and DSDIFF streams, including DST frames.
//!
//! DoP is a packed-S24 carrier, not ordinary PCM. This source is only useful
//! when the Android output has an exact USB BIT_PERFECT mixer profile.

use crate::dop::DopEncoder;
use crate::dsdiff_stream::{DsdiffCompression, DsdiffStream};
use crate::dsf_stream::DsfStream;
use crate::source::{PcmSource, PcmSourceError};
use crate::wavpack_source::WavpackDsdReader;
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use std::io::{Read, Seek};

const MAX_DOP_FRAMES_PER_READ: usize = 4096;
const MAX_WAVPACK_DOP_FRAMES_PER_READ: usize = 2048;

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
    Wavpack {
        reader: WavpackDsdReader,
    },
    DsdiffDst {
        stream: DsdiffStream<R>,
        frame_index: usize,
        frame_scratch: Vec<u8>,
        decoded_frame: Vec<u8>,
        decoded_offset: usize,
        decoder: Box<dst_decoder::decoder::DstDecoder>,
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
                    let valid_per_channel =
                        (*remaining_channel_bytes).min(*block_size as u64) as usize;
                    let required = valid_per_channel
                        .checked_mul(channels)
                        .ok_or(PcmSourceError::OffsetOverflow)?;
                    pending.clear();
                    if pending.capacity() < required {
                        return Err(PcmSourceError::Decode(
                            "PAC DoP DSF block exceeded its preallocated buffer.".into(),
                        ));
                    }
                    if valid_per_channel % 2 != 0 {
                        return Err(PcmSourceError::Decode(
                            "PAC DoP DSF block is not aligned to complete 16-bit channel samples."
                                .into(),
                        ));
                    }
                    for byte_index in (0..valid_per_channel).step_by(2) {
                        for channel in 0..channels {
                            let channel_offset = channel * *block_size + byte_index;
                            pending.push(raw[channel_offset].reverse_bits());
                            pending.push(raw[channel_offset + 1].reverse_bits());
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
            } => {
                let read = stream
                    .read_dsd_into(*payload_offset, output)
                    .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
                *payload_offset = payload_offset
                    .checked_add(read as u64)
                    .ok_or(PcmSourceError::OffsetOverflow)?;
                reorder_dsd_pairs_for_dop(&mut output[..read], channels)?;
                Ok(read)
            }
            Self::Wavpack { reader } => {
                let read = reader
                    .read_dsd_bytes(output)
                    .map_err(PcmSourceError::Decode)?;
                reorder_dsd_pairs_for_dop(&mut output[..read], channels)?;
                Ok(read)
            }
            Self::DsdiffDst {
                stream,
                frame_index,
                frame_scratch,
                decoded_frame,
                decoded_offset,
                decoder,
            } => {
                let mut written = 0usize;
                while written < output.len() {
                    if *decoded_offset < decoded_frame.len() {
                        let count =
                            (decoded_frame.len() - *decoded_offset).min(output.len() - written);
                        output[written..written + count].copy_from_slice(
                            &decoded_frame[*decoded_offset..*decoded_offset + count],
                        );
                        *decoded_offset += count;
                        written += count;
                        continue;
                    }
                    let Some(location) = stream.info().dst_frames.get(*frame_index).copied() else {
                        break;
                    };
                    let compressed = stream
                        .read_dst_frame_into(*frame_index, frame_scratch)
                        .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
                    let decoded = decoder
                        .decode_frame(&frame_scratch[..compressed], decoded_frame)
                        .map_err(|error| {
                            PcmSourceError::Decode(format!(
                                "DST frame {} failed: {error}",
                                *frame_index
                            ))
                        })?;
                    if decoded != decoded_frame.len() {
                        return Err(PcmSourceError::Decode(format!(
                            "DST frame {} decoded {decoded} bytes; expected {}.",
                            *frame_index,
                            decoded_frame.len()
                        )));
                    }
                    if let Some(expected) = location.expected_crc32 {
                        let actual = crate::dst_decode::crc32_ieee(decoded_frame);
                        if actual != expected {
                            return Err(PcmSourceError::Decode(format!(
                                "DST frame {} CRC32 mismatch: expected {expected:08x}, got {actual:08x}.",
                                *frame_index
                            )));
                        }
                    }
                    reorder_dsd_pairs_for_dop(decoded_frame, channels)?;
                    *frame_index += 1;
                    *decoded_offset = 0;
                }
                Ok(written)
            }
        }
    }
}

/// Convert channel-interleaved DSD byte frames into the per-channel
/// two-byte groups consumed by one DoP carrier frame. DSF's channel-block
/// reader already performs this normalization.
fn reorder_dsd_pairs_for_dop(bytes: &mut [u8], channels: usize) -> Result<(), PcmSourceError> {
    if !(1..=8).contains(&channels) {
        return Err(PcmSourceError::Decode(
            "PAC DoP channel count is outside the supported range.".into(),
        ));
    }
    let frame_bytes = channels
        .checked_mul(2)
        .ok_or(PcmSourceError::OffsetOverflow)?;
    if bytes.len() % frame_bytes != 0 {
        return Err(PcmSourceError::Decode(
            "PAC DSD input is not aligned to complete DoP frames.".into(),
        ));
    }

    let mut first = [0u8; 8];
    let mut second = [0u8; 8];
    for frame in bytes.chunks_exact_mut(frame_bytes) {
        first[..channels].copy_from_slice(&frame[..channels]);
        second[..channels].copy_from_slice(&frame[channels..]);
        for channel in 0..channels {
            frame[channel * 2] = first[channel];
            frame[channel * 2 + 1] = second[channel];
        }
    }
    Ok(())
}

/// Sequential DoP source for DSD-flagged WavPack, DSF and DSDIFF containers.
/// Container-specific channel and bit ordering is normalized before marker framing.
pub struct DopPcmSource<R> {
    input: DsdInput<R>,
    format: PcmFormat,
    total_frames: u64,
    position_frames: u64,
    channels: usize,
    max_frames_per_read: usize,
    encoder: DopEncoder,
    dsd_scratch: Vec<u8>,
}

impl<R: Read + Seek> DopPcmSource<R> {
    pub fn open_dsf(reader: R) -> Result<Self, String> {
        let stream = DsfStream::open(reader).map_err(|error| error.to_string())?;
        let info = stream.info().clone();
        let channels = usize::from(info.channels);
        let layout = channel_layout(info.channels)?;
        let (format, total_frames) =
            carrier_format(info.sample_rate_hz, info.sample_count_per_channel, layout)?;
        if info.sample_count_per_channel % 16 != 0 {
            return Err("DSF DSD length is not aligned to complete DoP frames.".into());
        }
        let block_size = usize::try_from(info.block_size_per_channel)
            .map_err(|_| "DSF block size exceeds addressable memory.")?;
        if block_size % 2 != 0 {
            return Err("DSF block size must be even for DoP framing.".into());
        }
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
            max_frames_per_read: MAX_DOP_FRAMES_PER_READ,
            encoder: DopEncoder::new(channels, 0x05).map_err(|error| error.to_string())?,
            dsd_scratch,
        })
    }

    pub fn open_wavpack(reader: R) -> Result<Self, String>
    where
        R: Send + Sync + 'static,
    {
        let reader = WavpackDsdReader::open(reader)?;
        let channels = reader.channels();
        let layout = channel_layout(
            u16::try_from(channels).map_err(|_| "WavPack DSD channel count is out of range.")?,
        )?;
        let sample_count = reader.total_dsd_bits_per_channel()?;
        if sample_count % 16 != 0 {
            return Err("WavPack DSD length is not aligned to complete DoP frames.".into());
        }
        let (format, total_frames) =
            carrier_format(reader.dsd_sample_rate_hz(), sample_count, layout)?;
        let scratch_len = MAX_WAVPACK_DOP_FRAMES_PER_READ
            .checked_mul(channels)
            .and_then(|value| value.checked_mul(2))
            .ok_or("DoP scratch size overflow.")?;
        let mut dsd_scratch = Vec::new();
        dsd_scratch
            .try_reserve_exact(scratch_len)
            .map_err(|_| "Could not allocate the bounded DoP input buffer.")?;
        dsd_scratch.resize(scratch_len, 0);
        Ok(Self {
            input: DsdInput::Wavpack { reader },
            format,
            total_frames,
            position_frames: 0,
            channels,
            max_frames_per_read: MAX_WAVPACK_DOP_FRAMES_PER_READ,
            encoder: DopEncoder::new(channels, 0x05).map_err(|error| error.to_string())?,
            dsd_scratch,
        })
    }

    pub fn open_dsdiff(reader: R) -> Result<Self, String> {
        let stream = DsdiffStream::open(reader).map_err(|error| error.to_string())?;
        let info = stream.info().clone();
        let channels = usize::from(info.channels);
        let layout = channel_layout(info.channels)?;
        let (input, dsd_sample_count) = match info.compression {
            DsdiffCompression::Dsd => {
                let sample_count = info
                    .sample_count_per_channel
                    .ok_or("DSDIFF DSD sample count is unavailable.")?;
                (
                    DsdInput::Dsdiff {
                        stream,
                        payload_offset: 0,
                    },
                    sample_count,
                )
            }
            DsdiffCompression::Dst => {
                if info.sample_rate_hz % 75 != 0 {
                    return Err(
                        "DSDIFF DST sample rate is not aligned to 75 frames per second.".into(),
                    );
                }
                let bits_per_frame = u64::from(info.sample_rate_hz / 75);
                let frame_count = u64::try_from(info.dst_frames.len())
                    .map_err(|_| "DSDIFF DST frame count exceeds the supported range.")?;
                let sample_count = frame_count
                    .checked_mul(bits_per_frame)
                    .ok_or("DSDIFF DST sample count overflow.")?;
                let decoder =
                    dst_decoder::decoder::DstDecoder::new(channels, info.sample_rate_hz as usize)
                        .map_err(|error| {
                        format!("Could not initialize the PAC DST decoder: {error}")
                    })?;
                let decoded_len = decoder.dsd_frame_bytes();
                let max_compressed = info
                    .dst_frames
                    .iter()
                    .map(|frame| frame.length)
                    .max()
                    .unwrap_or(0);
                if max_compressed == 0 || decoded_len == 0 {
                    return Err("DSDIFF DST stream contains an empty frame.".into());
                }
                let mut frame_scratch = Vec::new();
                frame_scratch
                    .try_reserve_exact(max_compressed)
                    .map_err(|_| "Could not allocate the bounded DST frame buffer.")?;
                frame_scratch.resize(max_compressed, 0);
                let mut decoded_frame = Vec::new();
                decoded_frame
                    .try_reserve_exact(decoded_len)
                    .map_err(|_| "Could not allocate the bounded decoded DSD frame buffer.")?;
                decoded_frame.resize(decoded_len, 0);
                (
                    DsdInput::DsdiffDst {
                        stream,
                        frame_index: 0,
                        frame_scratch,
                        decoded_frame,
                        decoded_offset: decoded_len,
                        decoder: Box::new(decoder),
                    },
                    sample_count,
                )
            }
        };
        if dsd_sample_count % 16 != 0 {
            return Err("DSDIFF DSD length is not aligned to complete DoP frames.".into());
        }
        let (format, total_frames) = carrier_format(info.sample_rate_hz, dsd_sample_count, layout)?;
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
            input,
            format,
            total_frames,
            position_frames: 0,
            channels,
            max_frames_per_read: MAX_DOP_FRAMES_PER_READ,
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
            .min(self.max_frames_per_read)
            .min(usize::try_from(self.total_frames - self.position_frames).unwrap_or(usize::MAX));
        if requested == 0 {
            return Ok(0);
        }
        let input_bytes = requested
            .checked_mul(self.channels)
            .and_then(|value| value.checked_mul(2))
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let read = self
            .input
            .read_bytes(self.channels, &mut self.dsd_scratch[..input_bytes])?;
        if read != input_bytes {
            return Err(PcmSourceError::Decode(format!(
                "DoP source ended early: expected {input_bytes} DSD bytes, read {read}."
            )));
        }
        let output_bytes = self
            .encoder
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
        assert_eq!(
            &output[..12],
            &[0x69, 0x69, 0x05, 0x96, 0x96, 0x05, 0x69, 0x69, 0xFA, 0x96, 0x96, 0xFA]
        );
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
        assert_eq!(&output[..6], &[0, 2, 0x05, 1, 3, 0x05]);
        assert_eq!(&output[6..12], &[4, 6, 0xFA, 5, 7, 0xFA]);
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);
    }

    #[test]
    fn dst_dop_decodes_one_bounded_dst_frame_and_preserves_markers() {
        let mut properties = b"SND ".to_vec();
        dsdiff_chunk(b"FS  ", &2_822_400u32.to_be_bytes(), &mut properties);
        let mut channels = 2u16.to_be_bytes().to_vec();
        channels.extend_from_slice(b"L   R   ");
        dsdiff_chunk(b"CHNL", &channels, &mut properties);
        let mut compression = b"DST ".to_vec();
        compression.push(1);
        compression.push(b'D');
        dsdiff_chunk(b"CMPR", &compression, &mut properties);
        let mut body = Vec::new();
        dsdiff_chunk(b"PROP", &properties, &mut body);
        let mut dst = Vec::new();
        let mut frame_rate = Vec::new();
        frame_rate.extend_from_slice(&1u32.to_be_bytes());
        frame_rate.extend_from_slice(&75u16.to_be_bytes());
        dsdiff_chunk(b"FRTE", &frame_rate, &mut dst);
        let mut compressed_frame = vec![0; 9_409];
        compressed_frame[1..].fill(0x69);
        dsdiff_chunk(b"DSTF", &compressed_frame, &mut dst);
        dsdiff_chunk(b"DST ", &dst, &mut body);
        let mut file = b"FRM8".to_vec();
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);

        let mut source = DopPcmSource::open_dsdiff(Cursor::new(file)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 176_400);
        assert_eq!(source.total_frames(), 2_352);
        let mut output = vec![0u8; 2_352 * 2 * 3];
        assert_eq!(source.read_frames(&mut output).unwrap(), 2_352);
        assert_eq!(
            &output[..12],
            &[0x69, 0x69, 0x05, 0x69, 0x69, 0x05, 0x69, 0x69, 0xFA, 0x69, 0x69, 0xFA]
        );
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);
    }

    #[test]
    fn rejects_non_aligned_dsd_and_unsupported_carrier_rates() {
        assert!(DopPcmSource::open_dsf(Cursor::new({
            let mut file = dsf_fixture();
            let fmt = file
                .windows(4)
                .position(|window| window == b"fmt ")
                .unwrap();
            file[fmt + 12 + 24..fmt + 12 + 32].copy_from_slice(&255u64.to_le_bytes());
            file
        }))
        .is_err());
        assert!(carrier_format(11_289_600, 1024, ChannelLayout::Stereo).is_err());
    }
}
