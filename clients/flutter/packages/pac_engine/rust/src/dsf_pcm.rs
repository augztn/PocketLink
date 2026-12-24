//! Bounded sequential DSF-to-PCM reader.

use crate::dsd_pcm::{DsdPcmBuffer, DsdPcmConfig, DsdPcmError, DsdPcmStream};
use crate::dsf_stream::{DsfStream, DsfStreamError};
use std::fmt;
use std::io::{Read, Seek};

#[derive(Debug)]
pub enum DsfPcmError {
    Source(DsfStreamError),
    Pcm(DsdPcmError),
    InvalidChunkCapacity,
    SeekOutOfRange { requested: u64, total: u64 },
    SeekAlignmentUnsupported,
    AllocationFailed,
}

impl fmt::Display for DsfPcmError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Source(error) => write!(f, "DSF source failed: {error}"),
            Self::Pcm(error) => write!(f, "DSF-to-PCM conversion failed: {error}"),
            Self::InvalidChunkCapacity => write!(f, "DSF PCM chunk capacity is invalid"),
            Self::SeekOutOfRange { requested, total } => write!(
                f,
                "DSF seek frame {requested} exceeds {total} output frames"
            ),
            Self::SeekAlignmentUnsupported => write!(
                f,
                "DSF block boundaries cannot preserve the DSD decimation phase for seeking"
            ),
            Self::AllocationFailed => write!(f, "could not allocate bounded DSF block buffers"),
        }
    }
}

impl std::error::Error for DsfPcmError {}

impl From<DsfStreamError> for DsfPcmError {
    fn from(error: DsfStreamError) -> Self {
        Self::Source(error)
    }
}

impl From<DsdPcmError> for DsfPcmError {
    fn from(error: DsdPcmError) -> Self {
        Self::Pcm(error)
    }
}

/// Reads DSF channel blocks, interleaves channels and reverses DSF's LSB-first
/// bit order before feeding the shared MSB-first DSD FIR converter.
pub struct DsfPcmReader<R> {
    source: DsfStream<R>,
    stream: DsdPcmStream,
    block_index: u64,
    raw_scratch: Vec<u8>,
    interleaved_scratch: Vec<u8>,
    output_sample_rate_hz: u32,
    channels: u16,
    remaining_output_frames: usize,
    discard_output_frames: usize,
    config: DsdPcmConfig,
    finished: bool,
}

impl<R: Read + Seek> DsfPcmReader<R> {
    pub fn open(
        reader: R,
        config: DsdPcmConfig,
        max_input_chunk_bytes: usize,
    ) -> Result<Self, DsfPcmError> {
        Self::from_stream(DsfStream::open(reader)?, config, max_input_chunk_bytes)
    }

    pub fn from_stream(
        source: DsfStream<R>,
        config: DsdPcmConfig,
        max_input_chunk_bytes: usize,
    ) -> Result<Self, DsfPcmError> {
        let info = source.info().clone();
        let channels = usize::from(info.channels);
        let block_size = usize::try_from(info.block_size_per_channel)
            .map_err(|_| DsfPcmError::InvalidChunkCapacity)?;
        let capacity = block_size
            .checked_mul(channels)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        if channels == 0 || capacity == 0 || capacity > max_input_chunk_bytes {
            return Err(DsfPcmError::InvalidChunkCapacity);
        }

        let stream = DsdPcmStream::new(info.sample_rate_hz, info.channels, config, capacity)?;
        let decimation = info.sample_rate_hz / config.output_sample_rate_hz;
        let remaining_output_frames =
            usize::try_from(info.sample_count_per_channel / u64::from(decimation))
                .map_err(|_| DsdPcmError::SizeOverflow)?;
        let mut raw_scratch = Vec::new();
        raw_scratch
            .try_reserve_exact(capacity)
            .map_err(|_| DsfPcmError::AllocationFailed)?;
        raw_scratch.resize(capacity, 0);
        let mut interleaved_scratch = Vec::new();
        interleaved_scratch
            .try_reserve_exact(capacity)
            .map_err(|_| DsfPcmError::AllocationFailed)?;
        interleaved_scratch.resize(capacity, 0);

        Ok(Self {
            source,
            stream,
            block_index: 0,
            raw_scratch,
            interleaved_scratch,
            output_sample_rate_hz: config.output_sample_rate_hz,
            channels: info.channels,
            remaining_output_frames,
            discard_output_frames: 0,
            config,
            finished: false,
        })
    }

    pub fn sample_rate_hz(&self) -> u32 {
        self.output_sample_rate_hz
    }

    pub fn channels(&self) -> u16 {
        self.channels
    }

    pub fn info(&self) -> &crate::dsf_stream::DsfStreamInfo {
        self.source.info()
    }

    /// Seek to a PCM frame by restarting the FIR with enough preceding DSD
    /// history to reproduce the target samples. DSF blocks must preserve the
    /// decimation phase; unsupported block layouts fail rather than misaligning
    /// the PCM timeline.
    pub fn seek_to_output_frame(&mut self, frame: u64) -> Result<(), DsfPcmError> {
        let info = self.source.info();
        let decimation = u64::from(info.sample_rate_hz / self.config.output_sample_rate_hz);
        let total_frames = info.sample_count_per_channel / decimation;
        if frame > total_frames {
            return Err(DsfPcmError::SeekOutOfRange {
                requested: frame,
                total: total_frames,
            });
        }
        let block_bits = u64::from(info.block_size_per_channel)
            .checked_mul(8)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        // If a DSF channel-block boundary does not land on the PCM
        // decimation grid, restarting at that block would shift the FIR phase.
        // Replay from the beginning instead; this is slower but preserves the
        // exact sample timeline and FIR history for every legal block size.
        let (start_block, start_output_frame) = if block_bits == 0 || block_bits % decimation != 0 {
            (0, 0)
        } else {
            // The 127-tap FIR has a 63-bit half-window. Starting one PCM frame
            // before the target provides its complete left-side history.
            let warmup_bit = frame
                .saturating_sub(1)
                .checked_mul(decimation)
                .ok_or(DsfPcmError::InvalidChunkCapacity)?;
            let start_block = warmup_bit / block_bits;
            let start_bit = start_block
                .checked_mul(block_bits)
                .ok_or(DsfPcmError::InvalidChunkCapacity)?;
            (start_block, start_bit / decimation)
        };
        let start_frame =
            usize::try_from(start_output_frame).map_err(|_| DsfPcmError::InvalidChunkCapacity)?;
        let total_frames =
            usize::try_from(total_frames).map_err(|_| DsfPcmError::InvalidChunkCapacity)?;

        self.stream = DsdPcmStream::new(
            info.sample_rate_hz,
            info.channels,
            self.config,
            self.raw_scratch.len(),
        )?;
        self.block_index = start_block;
        self.remaining_output_frames = total_frames
            .checked_sub(start_frame)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        self.discard_output_frames = usize::try_from(frame - start_output_frame)
            .map_err(|_| DsfPcmError::InvalidChunkCapacity)?;
        self.finished = false;
        Ok(())
    }

    fn discard_seek_preroll(&mut self, mut samples: Vec<f32>) -> Result<Vec<f32>, DsfPcmError> {
        if self.discard_output_frames == 0 {
            return Ok(samples);
        }
        let channels = usize::from(self.channels);
        if samples.len() % channels != 0 {
            return Err(DsfPcmError::InvalidChunkCapacity);
        }
        let frames = self.discard_output_frames.min(samples.len() / channels);
        let samples_to_discard = frames
            .checked_mul(channels)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        samples.drain(..samples_to_discard);
        self.discard_output_frames -= frames;
        Ok(samples)
    }

    fn limit_output(&mut self, mut samples: Vec<f32>) -> Result<Vec<f32>, DsfPcmError> {
        let channels = usize::from(self.channels);
        if samples.len() % channels != 0 {
            return Err(DsfPcmError::InvalidChunkCapacity);
        }
        let available_frames = samples.len() / channels;
        let output_frames = available_frames.min(self.remaining_output_frames);
        samples.truncate(
            output_frames
                .checked_mul(channels)
                .ok_or(DsfPcmError::InvalidChunkCapacity)?,
        );
        self.remaining_output_frames -= output_frames;
        Ok(samples)
    }

    pub fn read_next(&mut self) -> Result<Option<DsdPcmBuffer>, DsfPcmError> {
        if self.finished {
            return Ok(None);
        }

        if self.block_index >= self.source.info().block_count {
            let tail = self.stream.flush()?;
            let samples = self.limit_output(tail)?;
            let samples = self.discard_seek_preroll(samples)?;
            self.finished = true;
            return Ok(Some(DsdPcmBuffer {
                sample_rate_hz: self.output_sample_rate_hz,
                channels: self.channels,
                samples,
            }));
        }

        let read = self
            .source
            .read_block_into(self.block_index, &mut self.raw_scratch)?;
        let channels = usize::from(self.channels);
        if read == 0 || read % channels != 0 {
            return Err(DsfPcmError::InvalidChunkCapacity);
        }
        let bytes_per_channel = read / channels;
        for (byte_index, interleaved_frame) in self.interleaved_scratch[..read]
            .chunks_exact_mut(channels)
            .enumerate()
        {
            for (channel, output_byte) in interleaved_frame.iter_mut().enumerate() {
                let source_index = channel * bytes_per_channel + byte_index;
                *output_byte = self.raw_scratch[source_index].reverse_bits();
            }
        }

        let info = self.source.info();
        let block_bits = u64::from(info.block_size_per_channel)
            .checked_mul(8)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        let first_bit = self
            .block_index
            .checked_mul(block_bits)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        let remaining_bits = info
            .sample_count_per_channel
            .checked_sub(first_bit)
            .ok_or(DsfPcmError::InvalidChunkCapacity)?;
        let valid_bits = remaining_bits.min(block_bits);
        let valid_bits_last_byte = ((valid_bits - 1) % 8 + 1) as u8;
        let samples = self.stream.process_chunk_with_valid_bits(
            &self.interleaved_scratch[..read],
            valid_bits_last_byte,
        )?;
        let samples = self.limit_output(samples)?;
        let samples = self.discard_seek_preroll(samples)?;
        self.block_index += 1;

        Ok(Some(DsdPcmBuffer {
            sample_rate_hz: self.output_sample_rate_hz,
            channels: self.channels,
            samples,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsd_container::DsdContainer;
    use std::io::Cursor;

    fn chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&((payload.len() as u64) + 12).to_le_bytes());
        output.extend_from_slice(payload);
    }

    fn fixture(sample_count: u64, block_size: u32) -> Vec<u8> {
        let blocks = sample_count.div_ceil(u64::from(block_size) * 8);
        let mut format = Vec::new();
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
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
    fn streams_dsf_blocks_with_channel_interleave_and_bit_order_conversion() {
        let file = fixture(255, 4);
        let expected = crate::dsd_pcm::convert(
            &DsdContainer::parse(&file).unwrap(),
            DsdPcmConfig::new(44_100, 3),
        )
        .unwrap();
        let mut reader =
            DsfPcmReader::open(Cursor::new(file), DsdPcmConfig::new(44_100, 3), 8).unwrap();
        let mut actual = Vec::new();
        let mut frames = 0;
        while let Some(block) = reader.read_next().unwrap() {
            assert_eq!(block.sample_rate_hz, 44_100);
            assert_eq!(block.channels, 2);
            frames += block.frames();
            actual.extend(block.samples);
        }
        assert_eq!(frames, 3);
        assert_eq!(actual.len(), expected.samples.len());
        for (actual, expected) in actual.iter().zip(expected.samples.iter()) {
            assert!((actual - expected).abs() < 1e-6, "{actual} != {expected}");
        }
        assert!(reader.read_next().unwrap().is_none());
    }

    #[test]
    fn seeks_with_fir_preroll_and_matches_the_uninterrupted_decode() {
        let file = fixture(1023, 8);
        let expected = crate::dsd_pcm::convert(
            &DsdContainer::parse(&file).unwrap(),
            DsdPcmConfig::new(44_100, 15),
        )
        .unwrap();
        let mut reader =
            DsfPcmReader::open(Cursor::new(file), DsdPcmConfig::new(44_100, 15), 16).unwrap();

        reader.seek_to_output_frame(5).unwrap();
        let mut actual = Vec::new();
        while let Some(block) = reader.read_next().unwrap() {
            actual.extend(block.samples);
        }
        assert_eq!(actual.len(), (15 - 5) * 2);
        for (actual, expected) in actual.iter().zip(&expected.samples[10..]) {
            assert!((actual - expected).abs() < 1e-6, "{actual} != {expected}");
        }
    }

    #[test]
    fn replays_unaligned_dsf_blocks_and_preserves_decimation_phase_on_seek() {
        let file = fixture(255, 5);
        let expected = crate::dsd_pcm::convert(
            &DsdContainer::parse(&file).unwrap(),
            DsdPcmConfig::new(44_100, 3),
        )
        .unwrap();
        let mut reader =
            DsfPcmReader::open(Cursor::new(file), DsdPcmConfig::new(44_100, 3), 10).unwrap();

        reader.seek_to_output_frame(1).unwrap();
        let mut actual = Vec::new();
        while let Some(block) = reader.read_next().unwrap() {
            actual.extend(block.samples);
        }
        assert_eq!(actual.len(), 2 * 2);
        for (actual, expected) in actual.iter().zip(&expected.samples[2..]) {
            assert!((actual - expected).abs() < 1e-6, "{actual} != {expected}");
        }
    }

    #[test]
    fn rejects_block_groups_larger_than_the_configured_input_buffer() {
        let result = DsfPcmReader::open(
            Cursor::new(fixture(255, 4)),
            DsdPcmConfig::new(44_100, 3),
            7,
        );
        assert!(matches!(result, Err(DsfPcmError::InvalidChunkCapacity)));
    }
}
