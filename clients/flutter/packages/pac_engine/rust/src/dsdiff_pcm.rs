//! Bounded sequential DSDIFF-to-PCM reader.

use crate::dsd_container::DstFrame;
use crate::dsd_pcm::{DsdPcmBuffer, DsdPcmConfig, DsdPcmError, DsdPcmStream};
use crate::dsdiff_stream::{DsdiffCompression, DsdiffStream, DsdiffStreamError};
use crate::dst_decode::{DstPcmStream, DstPcmStreamError};
use std::fmt;
use std::io::{Read, Seek};

#[derive(Debug)]
pub enum DsdiffPcmError {
    Source(DsdiffStreamError),
    Pcm(DsdPcmError),
    Dst(DstPcmStreamError),
    InvalidChunkCapacity,
    SeekingUnsupportedForCompression,
    SeekOutOfRange { requested: u64, total: u64 },
}

impl fmt::Display for DsdiffPcmError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Source(error) => write!(f, "DSDIFF source failed: {error}"),
            Self::Pcm(error) => write!(f, "DSD-to-PCM conversion failed: {error}"),
            Self::Dst(error) => write!(f, "DST-to-PCM conversion failed: {error}"),
            Self::InvalidChunkCapacity => {
                write!(f, "DSDIFF PCM chunk capacity is invalid")
            }
            Self::SeekingUnsupportedForCompression => {
                write!(
                    f,
                    "DSDIFF DST seeking is not supported by the current decoder"
                )
            }
            Self::SeekOutOfRange { requested, total } => {
                write!(
                    f,
                    "DSDIFF seek frame {requested} exceeds {total} output frames"
                )
            }
        }
    }
}

impl std::error::Error for DsdiffPcmError {}

impl From<DsdiffStreamError> for DsdiffPcmError {
    fn from(error: DsdiffStreamError) -> Self {
        Self::Source(error)
    }
}

impl From<DsdPcmError> for DsdiffPcmError {
    fn from(error: DsdPcmError) -> Self {
        Self::Pcm(error)
    }
}

impl From<DstPcmStreamError> for DsdiffPcmError {
    fn from(error: DstPcmStreamError) -> Self {
        Self::Dst(error)
    }
}

enum Converter {
    Dsd {
        stream: DsdPcmStream,
        offset: u64,
        scratch: Vec<u8>,
    },
    Dst {
        stream: Box<DstPcmStream>,
        frame_index: usize,
        scratch: Vec<u8>,
    },
}

/// Reads DSDIFF audio incrementally and emits interleaved float PCM.
///
/// The FIR tail is emitted once. Uncompressed DSD seeking rebuilds FIR history
/// from a preceding byte-aligned PCM frame; DST seeking remains unsupported.
pub struct DsdiffPcmReader<R> {
    source: DsdiffStream<R>,
    converter: Converter,
    output_sample_rate_hz: u32,
    channels: u16,
    remaining_output_frames: Option<usize>,
    discard_output_frames: usize,
    config: DsdPcmConfig,
    finished: bool,
}

impl<R: Read + Seek> DsdiffPcmReader<R> {
    pub fn open(
        reader: R,
        config: DsdPcmConfig,
        max_input_chunk_bytes: usize,
    ) -> Result<Self, DsdiffPcmError> {
        Self::from_stream(DsdiffStream::open(reader)?, config, max_input_chunk_bytes)
    }

    pub fn from_stream(
        source: DsdiffStream<R>,
        config: DsdPcmConfig,
        max_input_chunk_bytes: usize,
    ) -> Result<Self, DsdiffPcmError> {
        let info = source.info().clone();
        let channels = usize::from(info.channels);
        if channels == 0 || max_input_chunk_bytes < channels {
            return Err(DsdiffPcmError::InvalidChunkCapacity);
        }

        let remaining_output_frames = match info.compression {
            DsdiffCompression::Dsd => {
                let sample_count = info
                    .sample_count_per_channel
                    .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
                if config.output_sample_rate_hz == 0 {
                    return Err(DsdiffPcmError::Pcm(DsdPcmError::InvalidOutputRate));
                }
                if info.sample_rate_hz % config.output_sample_rate_hz != 0 {
                    return Err(DsdiffPcmError::Pcm(DsdPcmError::NonIntegerDecimation));
                }
                let decimation = info.sample_rate_hz / config.output_sample_rate_hz;
                Some(
                    usize::try_from(sample_count / u64::from(decimation))
                        .map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?,
                )
            }
            DsdiffCompression::Dst => {
                if config.output_sample_rate_hz == 0 {
                    return Err(DsdiffPcmError::Pcm(DsdPcmError::InvalidOutputRate));
                }
                if info.sample_rate_hz % config.output_sample_rate_hz != 0 {
                    return Err(DsdiffPcmError::Pcm(DsdPcmError::NonIntegerDecimation));
                }
                let decimation = info.sample_rate_hz / config.output_sample_rate_hz;
                let bits_per_frame = info.sample_rate_hz / 75;
                if info.dst_frame_rate != Some(75)
                    || decimation == 0
                    || bits_per_frame % decimation != 0
                {
                    return Err(DsdiffPcmError::InvalidChunkCapacity);
                }
                let frames_per_dst_frame = u64::from(bits_per_frame / decimation);
                let total_frames = u64::try_from(info.dst_frames.len())
                    .ok()
                    .and_then(|count| count.checked_mul(frames_per_dst_frame))
                    .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
                Some(
                    usize::try_from(total_frames)
                        .map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?,
                )
            },
        };

        let converter = match info.compression {
            DsdiffCompression::Dsd => {
                let capacity = max_input_chunk_bytes - max_input_chunk_bytes % channels;
                let stream =
                    DsdPcmStream::new(info.sample_rate_hz, info.channels, config, capacity)?;
                Converter::Dsd {
                    stream,
                    offset: 0,
                    scratch: vec![0; capacity],
                }
            }
            DsdiffCompression::Dst => {
                let capacity = info
                    .dst_frames
                    .iter()
                    .map(|frame| frame.length)
                    .max()
                    .ok_or(DsdiffPcmError::Dst(DstPcmStreamError::Decode(
                        crate::dst_decode::DstDecodeError::NoFrames,
                    )))?;
                let stream = Box::new(DstPcmStream::from_stream_info(&info, config)?);
                let mut scratch = Vec::new();
                scratch
                    .try_reserve_exact(capacity)
                    .map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?;
                scratch.resize(capacity, 0);
                Converter::Dst {
                    stream,
                    frame_index: 0,
                    scratch,
                }
            }
        };

        Ok(Self {
            source,
            converter,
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

    pub fn info(&self) -> &crate::dsdiff_stream::DsdiffStreamInfo {
        self.source.info()
    }

    /// Seek by rebuilding decoder and FIR state. Uncompressed DSD starts
    /// from one preceding PCM frame; DST safely replays its indexed frames
    /// from the beginning to reconstruct codec and FIR history.
    pub fn seek_to_output_frame(&mut self, frame: u64) -> Result<(), DsdiffPcmError> {
        let info = self.source.info();
        if info.compression == DsdiffCompression::Dst {
            let decimation = info.sample_rate_hz / self.config.output_sample_rate_hz;
            let bits_per_frame = info.sample_rate_hz / 75;
            if info.dst_frame_rate != Some(75)
                || decimation == 0
                || bits_per_frame % decimation != 0
            {
                return Err(DsdiffPcmError::InvalidChunkCapacity);
            }
            let frames_per_dst_frame = u64::from(bits_per_frame / decimation);
            let total_frames = u64::try_from(info.dst_frames.len())
                .ok()
                .and_then(|count| count.checked_mul(frames_per_dst_frame))
                .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
            if frame > total_frames {
                return Err(DsdiffPcmError::SeekOutOfRange {
                    requested: frame,
                    total: total_frames,
                });
            }
            let Converter::Dst {
                stream,
                frame_index,
                ..
            } = &mut self.converter
            else {
                return Err(DsdiffPcmError::SeekingUnsupportedForCompression);
            };
            *stream = Box::new(DstPcmStream::from_stream_info(info, self.config)?);
            *frame_index = 0;
            self.remaining_output_frames = Some(
                usize::try_from(total_frames - frame)
                    .map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?,
            );
            self.discard_output_frames =
                usize::try_from(frame).map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?;
            self.finished = false;
            return Ok(());
        }
        if info.compression != DsdiffCompression::Dsd {
            return Err(DsdiffPcmError::SeekingUnsupportedForCompression);
        }
        let sample_count = info
            .sample_count_per_channel
            .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
        let decimation = u64::from(info.sample_rate_hz / self.config.output_sample_rate_hz);
        if decimation == 0 || decimation % 8 != 0 {
            return Err(DsdiffPcmError::InvalidChunkCapacity);
        }
        let total_frames = sample_count / decimation;
        if frame > total_frames {
            return Err(DsdiffPcmError::SeekOutOfRange {
                requested: frame,
                total: total_frames,
            });
        }

        let start_output_frame = frame.saturating_sub(1);
        let start_bit = start_output_frame
            .checked_mul(decimation)
            .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
        let start_byte = start_bit / 8;
        let start_offset = start_byte
            .checked_mul(u64::from(info.channels))
            .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
        let total_frames =
            usize::try_from(total_frames).map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?;
        let start_output_frame = usize::try_from(start_output_frame)
            .map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?;

        let Converter::Dsd {
            stream,
            offset,
            scratch,
        } = &mut self.converter
        else {
            return Err(DsdiffPcmError::SeekingUnsupportedForCompression);
        };
        *stream = DsdPcmStream::new(
            info.sample_rate_hz,
            info.channels,
            self.config,
            scratch.len(),
        )?;
        *offset = start_offset;
        self.remaining_output_frames = Some(
            total_frames
                .checked_sub(start_output_frame)
                .ok_or(DsdiffPcmError::InvalidChunkCapacity)?,
        );
        self.discard_output_frames = usize::try_from(frame - start_output_frame as u64)
            .map_err(|_| DsdiffPcmError::InvalidChunkCapacity)?;
        self.finished = false;
        Ok(())
    }

    fn discard_seek_preroll(&mut self, mut samples: Vec<f32>) -> Result<Vec<f32>, DsdiffPcmError> {
        if self.discard_output_frames == 0 {
            return Ok(samples);
        }
        let channels = usize::from(self.channels);
        if samples.len() % channels != 0 {
            return Err(DsdiffPcmError::InvalidChunkCapacity);
        }
        let discard_frames = (samples.len() / channels).min(self.discard_output_frames);
        let discard_samples = discard_frames
            .checked_mul(channels)
            .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
        samples.drain(..discard_samples);
        self.discard_output_frames -= discard_frames;
        Ok(samples)
    }

    fn limit_output(&mut self, mut samples: Vec<f32>) -> Result<Vec<f32>, DsdiffPcmError> {
        let Some(remaining_frames) = self.remaining_output_frames.as_mut() else {
            return Ok(samples);
        };
        let channels = usize::from(self.channels);
        if samples.len() % channels != 0 {
            return Err(DsdiffPcmError::InvalidChunkCapacity);
        }
        let output_frames = (samples.len() / channels).min(*remaining_frames);
        samples.truncate(
            output_frames
                .checked_mul(channels)
                .ok_or(DsdiffPcmError::InvalidChunkCapacity)?,
        );
        *remaining_frames -= output_frames;
        Ok(samples)
    }

    pub fn read_next(&mut self) -> Result<Option<DsdPcmBuffer>, DsdiffPcmError> {
        if self.finished {
            return Ok(None);
        }

        let samples = match &mut self.converter {
            Converter::Dsd {
                stream,
                offset,
                scratch,
            } => {
                let read = self.source.read_dsd_into(*offset, scratch)?;
                if read == 0 {
                    let tail = stream.flush()?;
                    self.finished = true;
                    tail
                } else {
                    *offset = (*offset)
                        .checked_add(read as u64)
                        .ok_or(DsdiffPcmError::InvalidChunkCapacity)?;
                    stream.process_chunk(&scratch[..read])?
                }
            }
            Converter::Dst {
                stream,
                frame_index,
                scratch,
            } => {
                if *frame_index >= self.source.info().dst_frames.len() {
                    let tail = stream.flush()?;
                    self.finished = true;
                    tail.samples
                } else {
                    let index = *frame_index;
                    let metadata = self.source.info().dst_frames[index];
                    let read = self.source.read_dst_frame_into(index, scratch)?;
                    if read != metadata.length {
                        return Err(DsdiffPcmError::InvalidChunkCapacity);
                    }
                    let frame = DstFrame {
                        data: &scratch[..read],
                        expected_crc32: metadata.expected_crc32,
                    };
                    *frame_index += 1;
                    stream.process_frame(&frame)?.samples
                }
            }
        };

        let samples = self.discard_seek_preroll(samples)?;
        let samples = self.limit_output(samples)?;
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
    use std::io::Cursor;

    fn chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&(payload.len() as u64).to_be_bytes());
        output.extend_from_slice(payload);
        if payload.len() & 1 != 0 {
            output.push(0);
        }
    }

    fn fixture(payload: &[u8]) -> Vec<u8> {
        let mut properties = Vec::new();
        properties.extend_from_slice(b"SND ");
        chunk(b"FS  ", &2_822_400u32.to_be_bytes(), &mut properties);
        let mut channels = 2u16.to_be_bytes().to_vec();
        channels.extend_from_slice(b"L   R   ");
        chunk(b"CHNL", &channels, &mut properties);
        let mut compression = b"DSD ".to_vec();
        compression.push(0);
        chunk(b"CMPR", &compression, &mut properties);

        let mut body = Vec::new();
        chunk(b"PROP", &properties, &mut body);
        chunk(b"DSD ", payload, &mut body);

        let mut file = b"FRM8".to_vec();
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);
        file
    }

    #[test]
    fn streams_uncompressed_dsdiff_in_bounded_chunks_and_emits_tail() {
        let mut reader = DsdiffPcmReader::open(
            Cursor::new(fixture(&[0x69; 64])),
            DsdPcmConfig::new(44_100, 128),
            8,
        )
        .unwrap();
        let mut frames = 0;
        while let Some(block) = reader.read_next().unwrap() {
            assert_eq!(block.sample_rate_hz, 44_100);
            assert_eq!(block.channels, 2);
            frames += block.frames();
        }
        assert_eq!(frames, 4);
        assert!(reader.read_next().unwrap().is_none());
    }

    #[test]
    fn bounds_uncompressed_output_to_declared_sample_duration() {
        let mut reader = DsdiffPcmReader::open(
            Cursor::new(fixture(&[0x69; 62])),
            DsdPcmConfig::new(44_100, 128),
            8,
        )
        .unwrap();
        let mut frames = 0;
        while let Some(block) = reader.read_next().unwrap() {
            frames += block.frames();
        }
        assert_eq!(frames, 3);
    }

    #[test]
    fn rejects_zero_output_rate_without_dividing_by_zero() {
        let result = DsdiffPcmReader::open(
            Cursor::new(fixture(&[0x69; 64])),
            DsdPcmConfig::new(0, 128),
            8,
        );
        assert!(matches!(
            result,
            Err(DsdiffPcmError::Pcm(DsdPcmError::InvalidOutputRate))
        ));
    }

    #[test]
    fn rejects_chunk_capacity_smaller_than_channel_group() {
        let result = DsdiffPcmReader::open(
            Cursor::new(fixture(&[0x69; 64])),
            DsdPcmConfig::new(44_100, 128),
            1,
        );
        assert!(matches!(result, Err(DsdiffPcmError::InvalidChunkCapacity)));
    }
    #[test]
    fn uncompressed_seek_matches_the_uninterrupted_decode_slice() {
        let payload: Vec<u8> = (0..128).map(|index| (index * 37) as u8).collect();
        let config = DsdPcmConfig::new(44_100, 128);
        let mut baseline =
            DsdiffPcmReader::open(Cursor::new(fixture(&payload)), config, 16).unwrap();
        let mut expected = Vec::new();
        while let Some(block) = baseline.read_next().unwrap() {
            expected.extend(block.samples);
        }

        let mut sought = DsdiffPcmReader::open(Cursor::new(fixture(&payload)), config, 16).unwrap();
        let _ = sought.read_next().unwrap();
        sought.seek_to_output_frame(5).unwrap();
        let mut actual = Vec::new();
        while let Some(block) = sought.read_next().unwrap() {
            actual.extend(block.samples);
        }
        assert_eq!(actual, expected[5 * 2..]);
    }

    #[test]
    fn decodes_cc0_dst_feature_corpus_against_independent_dsd_reference() {
        let Some(directory) = std::env::var_os("PAC_DST_FIXTURE_DIR") else {
            return;
        };
        let Some(reference_directory) = std::env::var_os("PAC_DST_REFERENCE_DIR") else {
            return;
        };

        fn collect_dff_files(directory: &std::path::Path, paths: &mut Vec<std::path::PathBuf>) {
            for entry in
                std::fs::read_dir(directory).expect("PAC DST fixture directory must be readable")
            {
                let path = entry
                    .expect("PAC DST fixture entry must be readable")
                    .path();
                if path.is_dir() {
                    collect_dff_files(&path, paths);
                } else if path.extension().is_some_and(|extension| {
                    extension.to_string_lossy().eq_ignore_ascii_case("dff")
                }) {
                    paths.push(path);
                }
            }
        }

        let directory = std::path::PathBuf::from(directory);
        let reference_directory = std::path::PathBuf::from(reference_directory);
        let mut paths = Vec::new();
        let mut reference_paths = Vec::new();
        collect_dff_files(&directory, &mut paths);
        collect_dff_files(&reference_directory, &mut reference_paths);
        paths.sort();
        reference_paths.sort();
        assert!(
            paths.len() >= 6,
            "the CC0 DST feature image should extract stereo and multichannel tracks"
        );
        assert_eq!(
            paths.len(),
            reference_paths.len(),
            "DST and uncompressed reference extraction must produce matching track sets"
        );

        for (path, reference_path) in paths.into_iter().zip(reference_paths) {
            let relative_path = path
                .strip_prefix(&directory)
                .expect("DST track must be under its extraction root");
            assert_eq!(
                reference_path.strip_prefix(&reference_directory).unwrap(),
                relative_path,
                "DST and reference track names must match"
            );

            let file = std::fs::File::open(&path).expect("DST fixture must open");
            let source = DsdiffStream::open(file).expect("DST fixture must parse as DSDIFF");
            let info = source.info().clone();
            assert_eq!(
                info.compression,
                DsdiffCompression::Dst,
                "{}",
                path.display()
            );
            assert_eq!(info.dst_frame_rate, Some(75), "{}", path.display());
            assert!(matches!(info.channels, 2 | 6), "{}", path.display());
            assert!(!info.dst_frames.is_empty(), "{}", path.display());
            let reference_file =
                std::fs::File::open(&reference_path).expect("uncompressed reference must open");
            let reference_source = DsdiffStream::open(reference_file)
                .expect("uncompressed reference must parse as DSDIFF");
            let reference_info = reference_source.info().clone();
            assert_eq!(reference_info.compression, DsdiffCompression::Dsd);
            assert_eq!(reference_info.sample_rate_hz, info.sample_rate_hz);
            assert_eq!(reference_info.channels, info.channels);

            let output_rate = info.sample_rate_hz / 64;
            let frames_per_dst_frame = usize::try_from(info.sample_rate_hz / 75 / 64)
                .expect("DST frame output size must fit usize");
            let expected_frames = frames_per_dst_frame
                .checked_mul(info.dst_frames.len())
                .expect("DST output frame count must not overflow");
            let reference_frames = usize::try_from(
                reference_info
                    .sample_count_per_channel
                    .expect("uncompressed reference must have a sample count")
                    / 64,
            )
            .expect("reference PCM frame count must fit usize");
            assert_eq!(reference_frames, expected_frames);

            let config = DsdPcmConfig::new(output_rate, expected_frames);
            let mut dst_reader = DsdiffPcmReader::from_stream(source, config, 64 * 1024)
                .expect("PAC must initialize the streaming DST decoder");
            let mut dst_samples = Vec::new();
            let mut decoded_frames = 0usize;
            let mut decoded_blocks = 0usize;
            while let Some(block) = dst_reader
                .read_next()
                .expect("every DST frame and CRC must decode")
            {
                assert_eq!(block.sample_rate_hz, output_rate);
                assert_eq!(block.channels, info.channels);
                assert!(block.samples.iter().all(|sample| sample.is_finite()));
                decoded_frames += block.frames();
                decoded_blocks += 1;
                dst_samples.extend_from_slice(&block.samples);
            }

            let mut reference_reader =
                DsdiffPcmReader::from_stream(reference_source, config, 64 * 1024)
                    .expect("PAC must initialize the uncompressed DSD reference decoder");
            let mut reference_samples = Vec::new();
            while let Some(block) = reference_reader
                .read_next()
                .expect("uncompressed DSD reference must decode")
            {
                reference_samples.extend_from_slice(&block.samples);
            }

            assert!(
                decoded_blocks >= info.dst_frames.len(),
                "PAC did not emit every decoded DST frame for {}",
                path.display()
            );
            assert_eq!(
                decoded_frames,
                expected_frames,
                "PAC output duration differs from the DST frame timeline for {}",
                path.display()
            );
            assert_eq!(
                dst_samples,
                reference_samples,
                "DST decode does not match the independent uncompressed DSD reference for {}",
                path.display()
            );

            let seek_frame = (expected_frames / 2) as u64;
            let seek_source = DsdiffStream::open(
                std::fs::File::open(&path).expect("DST seek fixture must reopen"),
            )
            .expect("DST seek fixture must parse");
            let mut sought = DsdiffPcmReader::from_stream(seek_source, config, 64 * 1024)
                .expect("PAC must initialize the DST seek decoder");
            sought
                .seek_to_output_frame(seek_frame)
                .expect("PAC must reconstruct DST decoder and FIR state for seeking");
            let mut sought_samples = Vec::new();
            while let Some(block) = sought
                .read_next()
                .expect("PAC must decode the DST seek tail")
            {
                sought_samples.extend_from_slice(&block.samples);
            }
            let seek_sample = usize::try_from(seek_frame)
                .expect("DST seek frame must fit usize")
                * usize::from(info.channels);
            assert_eq!(
                sought_samples,
                dst_samples[seek_sample..],
                "DST seek output differs from uninterrupted decoding for {}",
                path.display()
            );
        }
    }
}
