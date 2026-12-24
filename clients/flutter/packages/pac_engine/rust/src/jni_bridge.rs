//! JNI boundary for the Android PAC decoder.
//!
//! File I/O and decoding remain on the native side. PCM is written directly
//! into a caller-owned direct ByteBuffer; it never crosses a Flutter channel.

use crate::ape_source::ApePcmSource;
use crate::decoder::{open_audio_reader, AudioSource};
use crate::dsp::DspSettings;

use crate::dop_source::DopPcmSource;
use crate::dsd_pcm::{DsdPcmBuffer, DsdPcmConfig};
use crate::dsdiff_pcm::DsdiffPcmReader;
use crate::dsdiff_stream::{DsdiffCompression, DsdiffStream};
use crate::dsf_pcm::DsfPcmReader;
use crate::dsf_stream::DsfStream;
use crate::format::{plan_output, FormatPlan, FormatRequest, OutputCapabilities};
use crate::pcm_convert::PcmDither;
use crate::pipeline::PcmProcessingPipeline;
use crate::source::{PcmSource, PcmSourceError};
use crate::wavpack_source::WavpackPcmSource;
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use jni::errors::ThrowRuntimeExAndDefault;
use jni::objects::{JByteBuffer, JObject, JString};
use jni::strings::JNIString;
use jni::sys::{jboolean, jint, jlong};
use jni::{jni_str, Env, EnvUnowned};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::os::fd::FromRawFd;
use std::panic::{catch_unwind, AssertUnwindSafe};
use symphonia::core::io::MediaSource;

struct BoundedFdSource {
    file: File,
    start: u64,
    length: u64,
    position: u64,
}

impl BoundedFdSource {
    fn new(mut file: File, offset: u64, length: i64) -> Result<Self, String> {
        let file_end = file
            .seek(SeekFrom::End(0))
            .map_err(|error| format!("PAC requires a seekable file descriptor: {error}"))?;
        if offset > file_end {
            return Err("PAC file descriptor offset exceeds the source length.".into());
        }
        let bounded_length = if length == -1 {
            file_end - offset
        } else {
            let length = u64::try_from(length).map_err(|_| {
                "PAC file descriptor length must be non-negative or unknown.".to_string()
            })?;
            let end = offset
                .checked_add(length)
                .ok_or_else(|| "PAC file descriptor range overflow.".to_string())?;
            if end > file_end {
                return Err("PAC file descriptor range exceeds the source length.".into());
            }
            length
        };
        file.seek(SeekFrom::Start(offset))
            .map_err(|error| format!("PAC could not position the file descriptor: {error}"))?;
        Ok(Self {
            file,
            start: offset,
            length: bounded_length,
            position: 0,
        })
    }
}

impl Read for BoundedFdSource {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        if self.position >= self.length || buffer.is_empty() {
            return Ok(0);
        }
        let remaining = (self.length - self.position).min(buffer.len() as u64) as usize;
        let read = self.file.read(&mut buffer[..remaining])?;
        self.position += read as u64;
        Ok(read)
    }
}

impl Seek for BoundedFdSource {
    fn seek(&mut self, from: SeekFrom) -> std::io::Result<u64> {
        let target = match from {
            SeekFrom::Start(position) => i128::from(position),
            SeekFrom::Current(delta) => i128::from(self.position) + i128::from(delta),
            SeekFrom::End(delta) => i128::from(self.length) + i128::from(delta),
        };
        if target < 0 || target > i128::from(self.length) {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "seek is outside the bounded PAC source",
            ));
        }
        let position = target as u64;
        let absolute = self.start.checked_add(position).ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "PAC source offset overflow",
            )
        })?;
        self.file.seek(SeekFrom::Start(absolute))?;
        self.position = position;
        Ok(position)
    }
}

impl MediaSource for BoundedFdSource {
    fn is_seekable(&self) -> bool {
        true
    }

    fn byte_len(&self) -> Option<u64> {
        Some(self.length)
    }
}

trait ReadSeek: Read + Seek + Send + Sync {}
impl<T: Read + Seek + Send + Sync> ReadSeek for T {}

trait DsdPcmReaderSource: Send {
    fn read_next_pcm(&mut self) -> Result<Option<DsdPcmBuffer>, String>;
    fn seek_to_output_frame(&mut self, _frame: u64) -> Result<(), String> {
        Err("Seeking is not yet supported for this streaming DSD container.".into())
    }
}

impl<R: Read + Seek + Send> DsdPcmReaderSource for DsdiffPcmReader<R> {
    fn read_next_pcm(&mut self) -> Result<Option<DsdPcmBuffer>, String> {
        self.read_next().map_err(|error| error.to_string())
    }
    fn seek_to_output_frame(&mut self, frame: u64) -> Result<(), String> {
        self.seek_to_output_frame(frame)
            .map_err(|error| error.to_string())
    }
}

impl<R: Read + Seek + Send> DsdPcmReaderSource for DsfPcmReader<R> {
    fn read_next_pcm(&mut self) -> Result<Option<DsdPcmBuffer>, String> {
        self.read_next().map_err(|error| error.to_string())
    }
    fn seek_to_output_frame(&mut self, frame: u64) -> Result<(), String> {
        self.seek_to_output_frame(frame)
            .map_err(|error| error.to_string())
    }
}

enum DecoderSource {
    Pcm(AudioSource<'static>),
    Dsd(Box<DsdPcmDecoder>),
    Dop(Box<DopPcmSource<Box<dyn ReadSeek>>>),
    Wavpack(Box<WavpackPcmSource>),
    Ape(Box<ApePcmSource<Box<dyn ReadSeek>>>),
}

struct DsdPcmDecoder {
    reader: Box<dyn DsdPcmReaderSource>,
    format: PcmFormat,
    total_frames: Option<u64>,
    position_frames: u64,
    pending_samples: Vec<f32>,
    pending_offset: usize,
    finished: bool,
}

impl DsdPcmDecoder {
    fn from_dsdiff_stream(source: DsdiffStream<Box<dyn ReadSeek>>) -> Result<Self, String> {
        let info = source.info().clone();
        let layout = Self::channel_layout(info.channels, "DSDIFF")?;
        if info.sample_rate_hz % 64 != 0 {
            return Err(
                "PAC DSDIFF sample rate cannot be converted with the current 64:1 FIR decimator."
                    .into(),
            );
        }

        let output_rate = info.sample_rate_hz / 64;
        let total_frames = match info.compression {
            DsdiffCompression::Dsd => info.sample_count_per_channel.map(|bits| bits / 64),
            DsdiffCompression::Dst => {
                let bits_per_frame = info.sample_rate_hz / 75;
                if bits_per_frame % 64 != 0 {
                    return Err(
                        "PAC DST frame size is not aligned to the 64:1 PCM decimator.".into(),
                    );
                }
                let frames = u64::try_from(info.dst_frames.len())
                    .map_err(|_| "PAC DST frame count exceeds the supported range.")?;
                Some(
                    frames
                        .checked_mul(u64::from(bits_per_frame / 64))
                        .ok_or_else(|| "PAC DST output frame count overflow.".to_string())?,
                )
            }
        };
        let maximum_frames = usize::try_from(
            total_frames
                .ok_or_else(|| "PAC DSDIFF duration metadata is unavailable.".to_string())?,
        )
        .map_err(|_| "PAC DSDIFF output frame count exceeds the supported range.")?;
        let format = PcmFormat::new(output_rate, layout, SampleEncoding::PcmS32Le)
            .map_err(|error| error.to_string())?;
        let reader = DsdiffPcmReader::from_stream(
            source,
            DsdPcmConfig::new(output_rate, maximum_frames),
            32 * 1024,
        )
        .map_err(|error| error.to_string())?;
        Ok(Self::new(Box::new(reader), format, total_frames))
    }

    fn from_dsf_stream(source: DsfStream<Box<dyn ReadSeek>>) -> Result<Self, String> {
        let info = source.info().clone();
        let layout = Self::channel_layout(info.channels, "DSF")?;
        if info.sample_rate_hz % 64 != 0 {
            return Err(
                "PAC DSF sample rate cannot be converted with the current 64:1 FIR decimator."
                    .into(),
            );
        }

        let output_rate = info.sample_rate_hz / 64;
        let total_frames = info.sample_count_per_channel / 64;
        let maximum_frames = usize::try_from(total_frames)
            .map_err(|_| "PAC DSF output frame count exceeds the supported range.")?;
        let format = PcmFormat::new(output_rate, layout, SampleEncoding::PcmS32Le)
            .map_err(|error| error.to_string())?;
        let reader = DsfPcmReader::from_stream(
            source,
            DsdPcmConfig::new(output_rate, maximum_frames),
            64 * 1024,
        )
        .map_err(|error| error.to_string())?;
        Ok(Self::new(Box::new(reader), format, Some(total_frames)))
    }

    fn channel_layout(channels: u16, container: &str) -> Result<ChannelLayout, String> {
        match channels {
            1 => Ok(ChannelLayout::Mono),
            2 => Ok(ChannelLayout::Stereo),
            _ => Err(format!(
                "PAC {container} playback currently requires mono or stereo; source has {channels} channels."
            )),
        }
    }

    fn new(
        reader: Box<dyn DsdPcmReaderSource>,
        format: PcmFormat,
        total_frames: Option<u64>,
    ) -> Self {
        Self {
            reader,
            format,
            total_frames,
            position_frames: 0,
            pending_samples: Vec::new(),
            pending_offset: 0,
            finished: false,
        }
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        let total_frames = self.total_frames.ok_or_else(|| {
            PcmSourceError::Decode("PAC cannot seek DSD without a known duration.".into())
        })?;
        if frame > total_frames {
            return Err(PcmSourceError::Decode(format!(
                "PAC DSD seek frame {frame} exceeds the track duration of {total_frames} frames."
            )));
        }
        self.reader
            .seek_to_output_frame(frame)
            .map_err(PcmSourceError::Decode)?;
        self.pending_samples.clear();
        self.pending_offset = 0;
        self.position_frames = frame;
        self.finished = false;
        Ok(())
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

        let channels = usize::from(self.format.channels());
        let maximum_frames = destination.len() / frame_bytes;
        let mut written_frames = 0usize;
        while written_frames < maximum_frames && !self.finished {
            if self.pending_offset == self.pending_samples.len() {
                self.pending_samples.clear();
                self.pending_offset = 0;
                match self
                    .reader
                    .read_next_pcm()
                    .map_err(PcmSourceError::Decode)?
                {
                    Some(block) => {
                        if block.channels as usize != channels
                            || block.samples.len() % channels != 0
                        {
                            return Err(PcmSourceError::Decode(
                                "PAC DSD converter returned an invalid PCM block.".into(),
                            ));
                        }
                        self.pending_samples = block.samples;
                        if self.pending_samples.is_empty() {
                            continue;
                        }
                    }
                    None => {
                        self.finished = true;
                        break;
                    }
                }
            }

            let remaining_frames = (self.pending_samples.len() - self.pending_offset) / channels;
            let copy_frames = remaining_frames.min(maximum_frames - written_frames);
            let sample_count = copy_frames * channels;
            for (index, sample) in self.pending_samples
                [self.pending_offset..self.pending_offset + sample_count]
                .iter()
                .enumerate()
            {
                if !sample.is_finite() {
                    return Err(PcmSourceError::Decode(
                        "PAC DSD converter produced a non-finite PCM sample.".into(),
                    ));
                }
                let scaled = (f64::from(sample.clamp(-1.0, 1.0)) * 2_147_483_648.0)
                    .round()
                    .clamp(i32::MIN as f64, i32::MAX as f64) as i32;
                let offset = (written_frames * channels + index) * 4;
                destination[offset..offset + 4].copy_from_slice(&scaled.to_le_bytes());
            }
            self.pending_offset += sample_count;
            written_frames += copy_frames;
        }

        self.position_frames = self
            .position_frames
            .checked_add(written_frames as u64)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        Ok(written_frames)
    }
}

impl DecoderSource {
    fn replay_gain_db(&self) -> Option<f64> {
        match self {
            Self::Pcm(source) => source.replay_gain_db(),
            Self::Wavpack(source) => source.replay_gain_db(),
            Self::Dsd(_) | Self::Dop(_) | Self::Ape(_) => None,
        }
    }
}

impl PcmSource for DecoderSource {
    fn format(&self) -> PcmFormat {
        match self {
            Self::Pcm(source) => source.format(),
            Self::Dsd(source) => source.format,
            Self::Dop(source) => source.format(),
            Self::Wavpack(source) => source.format(),
            Self::Ape(source) => source.format(),
        }
    }

    fn total_frames(&self) -> u64 {
        match self {
            Self::Pcm(source) => source.total_frames(),
            Self::Dsd(source) => source.total_frames.unwrap_or(0),
            Self::Dop(source) => source.total_frames(),
            Self::Wavpack(source) => source.total_frames(),
            Self::Ape(source) => source.total_frames(),
        }
    }

    fn has_known_duration(&self) -> bool {
        match self {
            Self::Pcm(source) => source.has_known_duration(),
            Self::Dsd(source) => source.total_frames.is_some(),
            Self::Dop(source) => source.has_known_duration(),
            Self::Wavpack(source) => source.has_known_duration(),
            Self::Ape(source) => source.has_known_duration(),
        }
    }

    fn position_frames(&self) -> u64 {
        match self {
            Self::Pcm(source) => source.position_frames(),
            Self::Dsd(source) => source.position_frames,
            Self::Dop(source) => source.position_frames(),
            Self::Wavpack(source) => source.position_frames(),
            Self::Ape(source) => source.position_frames(),
        }
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        match self {
            Self::Pcm(source) => source.seek_frame(frame),
            Self::Dsd(source) => source.seek_frame(frame),
            Self::Dop(source) => source.seek_frame(frame),
            Self::Wavpack(source) => source.seek_frame(frame),
            Self::Ape(source) => source.seek_frame(frame),
        }
    }

    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError> {
        match self {
            Self::Pcm(source) => source.read_frames(destination),
            Self::Dsd(source) => source.read_frames(destination),
            Self::Dop(source) => source.read_frames(destination),
            Self::Wavpack(source) => source.read_frames(destination),
            Self::Ape(source) => source.read_frames(destination),
        }
    }
}

fn has_ape_signature<R: Read + Seek>(reader: &mut R) -> Result<bool, String> {
    reader
        .seek(SeekFrom::Start(0))
        .map_err(|error| format!("PAC could not inspect the selected source: {error}"))?;
    let mut id3_header = [0u8; 10];
    let id3_offset = if reader.read_exact(&mut id3_header).is_ok() && &id3_header[..3] == b"ID3" {
        let size = (u32::from(id3_header[6] & 0x7f) << 21)
            | (u32::from(id3_header[7] & 0x7f) << 14)
            | (u32::from(id3_header[8] & 0x7f) << 7)
            | u32::from(id3_header[9] & 0x7f);
        u64::from(size)
            + if id3_header[5] & (1 << 4) != 0 {
                20
            } else {
                10
            }
    } else {
        0
    };
    reader
        .seek(SeekFrom::Start(id3_offset))
        .map_err(|error| format!("PAC could not inspect the APE header: {error}"))?;
    let mut signature = [0u8; 4];
    let matches = reader.read_exact(&mut signature).is_ok()
        && (&signature == b"MAC " || &signature == b"MACF");
    reader
        .seek(SeekFrom::Start(0))
        .map_err(|error| format!("PAC could not rewind the selected source: {error}"))?;
    Ok(matches)
}

fn open_decoder<R: MediaSource + 'static>(mut reader: R) -> Result<DecoderSource, String> {
    let mut signature = [0u8; 4];
    let read_signature = reader.read_exact(&mut signature).is_ok();
    reader
        .seek(SeekFrom::Start(0))
        .map_err(|error| format!("PAC could not rewind the selected source: {error}"))?;
    let ape_signature = has_ape_signature(&mut reader)?;

    if read_signature && &signature == b"FRM8" {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        let source = DsdiffStream::open(reader)
            .map_err(|error| format!("PAC could not open the DSDIFF source: {error}"))?;
        DsdPcmDecoder::from_dsdiff_stream(source)
            .map(|decoder| DecoderSource::Dsd(Box::new(decoder)))
    } else if read_signature && &signature == b"DSD " {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        let source = DsfStream::open(reader)
            .map_err(|error| format!("PAC could not open the DSF source: {error}"))?;
        DsdPcmDecoder::from_dsf_stream(source).map(|decoder| DecoderSource::Dsd(Box::new(decoder)))
    } else if read_signature && &signature == b"wvpk" {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        WavpackPcmSource::open(reader).map(|source| DecoderSource::Wavpack(Box::new(source)))
    } else if ape_signature {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        ApePcmSource::open(reader)
            .map(|source| DecoderSource::Ape(Box::new(source)))
            .map_err(|error| error.to_string())
    } else {
        open_audio_reader(reader)
            .map(DecoderSource::Pcm)
            .map_err(|error| format!("PAC could not decode the selected audio source: {error}"))
    }
}

fn open_dop_decoder<R: MediaSource + 'static>(mut reader: R) -> Result<DecoderSource, String> {
    let mut signature = [0u8; 4];
    let read_signature = reader.read_exact(&mut signature).is_ok();
    reader
        .seek(SeekFrom::Start(0))
        .map_err(|error| format!("PAC could not rewind the selected DoP source: {error}"))?;
    if read_signature && &signature == b"FRM8" {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        DopPcmSource::open_dsdiff(reader).map(|source| DecoderSource::Dop(Box::new(source)))
    } else if read_signature && &signature == b"DSD " {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        DopPcmSource::open_dsf(reader).map(|source| DecoderSource::Dop(Box::new(source)))
    } else if read_signature && &signature == b"wvpk" {
        let reader: Box<dyn ReadSeek> = Box::new(reader);
        DopPcmSource::open_wavpack(reader).map(|source| DecoderSource::Dop(Box::new(source)))
    } else {
        Err(
            "DoP output is currently available for DSD-flagged WavPack, DSF and DSDIFF sources."
                .into(),
        )
    }
}

fn effective_dsp_settings(
    settings: Option<DspSettings>,
    replay_gain_db: Option<f64>,
) -> Option<DspSettings> {
    match (settings, replay_gain_db) {
        (Some(settings), Some(gain_db)) => {
            let mut settings = settings;
            settings.preamp_db =
                (settings.preamp_db + gain_db.clamp(-18.0, 12.0)).clamp(-18.0, 18.0);
            settings.limiter_enabled |= gain_db > 0.0;
            Some(settings)
        }
        (Some(settings), None) => Some(settings),
        (None, Some(gain_db)) if gain_db.abs() > f64::EPSILON => Some(DspSettings {
            enabled: true,
            preamp_db: gain_db.clamp(-18.0, 12.0),
            limiter_enabled: gain_db > 0.0,
            ..DspSettings::default()
        }),
        (None, _) => None,
    }
}

struct DecoderHandle {
    source: DecoderSource,
    plan: FormatPlan,
    pipeline: PcmProcessingPipeline,
    input_scratch: Vec<u8>,
    dsp_settings: Option<DspSettings>,
    replay_gain_db: Option<f64>,
    replay_gain_enabled: bool,
    is_dop: bool,
    is_dsd: bool,
    finished: bool,
}

impl DecoderHandle {
    fn new(source: DecoderSource) -> Result<Self, String> {
        let source_format = source.format();
        let is_dop = matches!(&source, DecoderSource::Dop(_));
        let is_dsd = matches!(&source, DecoderSource::Dsd(_));
        let capabilities =
            OutputCapabilities::new(vec![source_format]).map_err(|error| error.to_string())?;
        let plan = plan_output(source_format, &capabilities, FormatRequest::raw())
            .map_err(|error| error.to_string())?;
        let pipeline =
            PcmProcessingPipeline::new(plan.clone(), 4_096, PcmDither::None, 0x5041_4301)
                .map_err(|error| error.to_string())?;
        let frame_bytes = source_format
            .bytes_per_frame()
            .map_err(|error| error.to_string())?;
        let scratch_bytes = frame_bytes
            .checked_mul(4_096)
            .ok_or_else(|| "PAC processing scratch size overflow.".to_string())?;
        let mut input_scratch = Vec::new();
        input_scratch
            .try_reserve_exact(scratch_bytes)
            .map_err(|_| "Could not allocate bounded PAC processing scratch.".to_string())?;
        input_scratch.resize(scratch_bytes, 0);
        let replay_gain_db = source.replay_gain_db();
        Ok(Self {
            source,
            plan,
            pipeline,
            input_scratch,
            dsp_settings: None,
            replay_gain_db,
            replay_gain_enabled: false,
            is_dop,
            is_dsd,
            finished: false,
        })
    }

    fn set_dsp_preset(&mut self, preset: u8) -> Result<(), String> {
        let settings = DspSettings::preset(preset)
            .ok_or_else(|| "PAC DSP preset must be between 0 and 3.".to_string())?;
        self.apply_dsp_settings(settings.enabled.then_some(settings))
    }

    // This mirrors the fixed JNI payload fields; the boundary validates its length and values.
    #[allow(clippy::too_many_arguments)]
    fn set_dsp_settings(
        &mut self,
        gains_db: [f64; 10],
        crossfeed_mix: f64,
        stereo_width: f64,
        bass_db: f64,
        treble_db: f64,
        compressor_enabled: bool,
        compressor_threshold_db: f64,
        compressor_ratio: f64,
        compressor_knee_db: f64,
        compressor_attack_ms: f64,
        compressor_release_ms: f64,
        limiter_enabled: bool,
    ) -> Result<(), String> {
        if self.is_dop || self.is_dsd {
            return Err("DSP is unavailable for DSD/DoP playback.".into());
        }
        let settings = DspSettings::custom(
            gains_db,
            crossfeed_mix,
            stereo_width,
            bass_db,
            treble_db,
            compressor_enabled,
            compressor_threshold_db,
            compressor_ratio,
            compressor_knee_db,
            compressor_attack_ms,
            compressor_release_ms,
            limiter_enabled,
        )
        .map_err(|error| error.to_string())?;
        self.apply_dsp_settings(settings)
    }

    fn set_replay_gain_enabled(&mut self, enabled: bool) -> Result<(), String> {
        if (self.is_dop || self.is_dsd) && enabled {
            return Err("ReplayGain is unavailable for DSD/DoP playback.".into());
        }
        let previous = self.replay_gain_enabled;
        self.replay_gain_enabled = enabled;
        if let Err(error) = self.rebuild_processing_pipeline() {
            self.replay_gain_enabled = previous;
            return Err(error);
        }
        Ok(())
    }

    fn apply_dsp_settings(&mut self, settings: Option<DspSettings>) -> Result<(), String> {
        if (self.is_dop || self.is_dsd) && settings.is_some() {
            return Err("DSP is unavailable for DSD/DoP playback.".into());
        }
        self.dsp_settings = settings;
        self.rebuild_processing_pipeline()
    }

    fn rebuild_processing_pipeline(&mut self) -> Result<(), String> {
        let source_format = self.source.format();
        let capabilities =
            OutputCapabilities::new(vec![source_format]).map_err(|error| error.to_string())?;
        let replay_gain_db = if self.replay_gain_enabled {
            self.replay_gain_db
        } else {
            None
        };
        let effective_settings = effective_dsp_settings(self.dsp_settings, replay_gain_db);
        let request = if effective_settings.is_some() {
            FormatRequest::adaptive()
        } else {
            FormatRequest::raw()
        };
        let plan = plan_output(source_format, &capabilities, request)
            .map_err(|error| error.to_string())?;
        let dsp = effective_settings.map(|mut settings| {
            let maximum_frequency = (source_format.sample_rate_hz as f64 * 0.45).max(20.0);
            for band in &mut settings.bands {
                band.frequency_hz = band.frequency_hz.min(maximum_frequency);
            }
            settings
        });
        let pipeline = PcmProcessingPipeline::new_with_dsp(
            plan.clone(),
            4_096,
            PcmDither::None,
            0x5041_4301,
            dsp,
        )
        .map_err(|error| error.to_string())?;
        self.plan = plan;
        self.pipeline = pipeline;
        self.finished = false;
        Ok(())
    }

    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, String> {
        if self.finished {
            return Ok(0);
        }
        let input_frame_bytes = self
            .plan
            .source_format
            .bytes_per_frame()
            .map_err(|error| error.to_string())?;
        let output_frame_bytes = self
            .plan
            .output_format
            .bytes_per_frame()
            .map_err(|error| error.to_string())?;
        if destination.len() % output_frame_bytes != 0 {
            return Err("PAC output buffer must contain complete negotiated PCM frames.".into());
        }
        if destination.is_empty() {
            return Ok(0);
        }

        let mut written_frames = 0usize;
        let maximum_output_frames = destination.len() / output_frame_bytes;
        while written_frames < maximum_output_frames && !self.finished {
            let written_bytes = written_frames
                .checked_mul(output_frame_bytes)
                .ok_or_else(|| "PAC output offset overflow.".to_string())?;
            let remaining_output = &mut destination[written_bytes..];

            // A short decoder read can produce no output while the limiter
            // fills its lookahead. Keep reading until this caller's buffer is
            // full or the upstream source and limiter have both drained.
            let maximum_input_frames = (self.input_scratch.len() / input_frame_bytes).min(4_096);
            let mut low = 0usize;
            let mut high = maximum_input_frames;
            while low < high {
                let candidate = low + (high - low).div_ceil(2);
                let candidate_bytes = candidate
                    .checked_mul(input_frame_bytes)
                    .ok_or_else(|| "PAC processing input size overflow.".to_string())?;
                let required = self
                    .pipeline
                    .required_output_capacity(candidate_bytes)
                    .map_err(|error| error.to_string())?;
                if required <= remaining_output.len() {
                    low = candidate;
                } else {
                    high = candidate - 1;
                }
            }

            if low == 0 {
                if written_frames > 0 {
                    break;
                }
                return Err(
                    "PAC output buffer is too small for one negotiated PCM input chunk.".into(),
                );
            }
            let requested_bytes = low
                .checked_mul(input_frame_bytes)
                .ok_or_else(|| "PAC processing input size overflow.".to_string())?;
            let frames = self
                .source
                .read_frames(&mut self.input_scratch[..requested_bytes])
                .map_err(|error| error.to_string())?;

            let result = if frames == 0 {
                self.pipeline
                    .process(&[], remaining_output, true)
                    .map_err(|error| error.to_string())?
            } else {
                let input_bytes = frames
                    .checked_mul(input_frame_bytes)
                    .ok_or_else(|| "PAC processing byte count overflow.".to_string())?;
                let end_of_input = self.source.has_known_duration()
                    && self.source.position_frames() >= self.source.total_frames();
                self.pipeline
                    .process(
                        &self.input_scratch[..input_bytes],
                        remaining_output,
                        end_of_input,
                    )
                    .map_err(|error| error.to_string())?
            };

            self.finished = result.finished;
            written_frames = written_frames
                .checked_add(result.produced_output_frames)
                .ok_or_else(|| "PAC output frame count overflow.".to_string())?;
            if result.produced_output_frames == 0 && self.finished {
                break;
            }
        }
        Ok(written_frames)
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), String> {
        self.source
            .seek_frame(frame)
            .map_err(|error| error.to_string())?;
        self.rebuild_processing_pipeline()?;
        self.finished = false;
        Ok(())
    }
}

fn throw(env: &mut Env<'_>, message: impl AsRef<str>) {
    let message = JNIString::new(message.as_ref());
    let _ = env.throw_new(jni_str!("java/lang/IllegalStateException"), &message);
}

fn with_native_env<'local, T>(
    mut unowned_env: EnvUnowned<'local>,
    operation: impl FnOnce(&mut Env<'local>) -> jni::errors::Result<T>,
) -> T
where
    T: Default,
{
    unowned_env
        .with_env(operation)
        .resolve::<ThrowRuntimeExAndDefault>()
}

fn with_decoder<T>(
    env: &mut Env<'_>,
    handle: jlong,
    operation: impl FnOnce(&mut DecoderHandle) -> Result<T, String>,
) -> Option<T> {
    if handle == 0 {
        throw(env, "PAC decoder is closed.");
        return None;
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        // Handles are created by nativeOpen and released exactly once by nativeClose.
        let decoder = unsafe { &mut *(handle as *mut DecoderHandle) };
        operation(decoder)
    }));
    match result {
        Ok(Ok(value)) => Some(value),
        Ok(Err(error)) => {
            throw(env, error);
            None
        }
        Err(_) => {
            throw(env, "PAC native decoder failed unexpectedly.");
            None
        }
    }
}

fn open_path_handle(path: &str, dop: bool) -> Result<jlong, String> {
    let file = File::open(path).map_err(|error| {
        if dop {
            format!("Could not open the selected DoP source: {error}")
        } else {
            format!("Could not open the selected audio file: {error}")
        }
    })?;
    let source = if dop {
        open_dop_decoder(file)?
    } else {
        open_decoder(file)?
    };
    Ok(Box::into_raw(Box::new(DecoderHandle::new(source)?)) as jlong)
}

fn open_fd_handle(fd: jint, offset: jlong, length: jlong, dop: bool) -> Result<jlong, String> {
    if fd < 0 {
        return Err(if dop {
            "PAC received an invalid DoP file descriptor.".into()
        } else {
            "PAC received an invalid file descriptor.".into()
        });
    }
    // Ownership transfers from ParcelFileDescriptor.detachFd() to this call.
    let file = unsafe { File::from_raw_fd(fd) };
    let offset = u64::try_from(offset)
        .map_err(|_| "PAC file descriptor offset must be non-negative.".to_string())?;
    let source = BoundedFdSource::new(file, offset, length)?;
    let source = if dop {
        open_dop_decoder(source)?
    } else {
        open_decoder(source)?
    };
    Ok(Box::into_raw(Box::new(DecoderHandle::new(source)?)) as jlong)
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOpen<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    path: JString<'local>,
) -> jlong {
    with_native_env(env, |env| {
        let path: String = match path.try_to_string(env) {
            Ok(path) => path,
            Err(error) => {
                throw(
                    env,
                    format!("Could not read the selected audio path: {error}"),
                );
                return Ok(0);
            }
        };
        if path.trim().is_empty() {
            throw(env, "PAC requires a non-empty local file path.");
            return Ok(0);
        }
        let result = catch_unwind(AssertUnwindSafe(|| open_path_handle(&path, false)));
        Ok(match result {
            Ok(Ok(handle)) => handle,
            Ok(Err(error)) => {
                throw(env, error);
                0
            }
            Err(_) => {
                throw(env, "PAC native decoder failed while opening the file.");
                0
            }
        })
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOpenDop<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    path: JString<'local>,
) -> jlong {
    with_native_env(env, |env| {
        let path: String = match path.try_to_string(env) {
            Ok(path) => path,
            Err(error) => {
                throw(
                    env,
                    format!("Could not read the selected DoP source path: {error}"),
                );
                return Ok(0);
            }
        };
        if path.trim().is_empty() {
            throw(env, "PAC requires a non-empty local DoP source path.");
            return Ok(0);
        }
        let result = catch_unwind(AssertUnwindSafe(|| open_path_handle(&path, true)));
        Ok(match result {
            Ok(Ok(handle)) => handle,
            Ok(Err(error)) => {
                throw(env, error);
                0
            }
            Err(_) => {
                throw(env, "PAC native DoP decoder failed while opening the file.");
                0
            }
        })
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOpenDopFd<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    fd: jint,
    offset: jlong,
    length: jlong,
) -> jlong {
    with_native_env(env, |env| {
        let result = catch_unwind(AssertUnwindSafe(|| {
            open_fd_handle(fd, offset, length, true)
        }));
        Ok(match result {
            Ok(Ok(handle)) => handle,
            Ok(Err(error)) => {
                throw(env, error);
                0
            }
            Err(_) => {
                throw(
                    env,
                    "PAC native DoP decoder failed while opening the file descriptor.",
                );
                0
            }
        })
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOpenFd<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    fd: jint,
    offset: jlong,
    length: jlong,
) -> jlong {
    with_native_env(env, |env| {
        let result = catch_unwind(AssertUnwindSafe(|| {
            open_fd_handle(fd, offset, length, false)
        }));
        Ok(match result {
            Ok(Ok(handle)) => handle,
            Ok(Err(error)) => {
                throw(env, error);
                0
            }
            Err(_) => {
                throw(
                    env,
                    "PAC native decoder failed while opening the file descriptor.",
                );
                0
            }
        })
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSampleRate<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jint {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            Ok(decoder.source.format().sample_rate_hz as jint)
        })
        .unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeChannelCount<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jint {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            Ok(decoder.source.format().channels() as jint)
        })
        .unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeEncoding<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jint {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            use crate::SampleEncoding::*;
            Ok(match decoder.source.format().encoding {
                PcmS16Le => 2,
                Pcm24LePacked => 3,
                PcmS32Le => 4,
            })
        })
        .unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOutputSampleRate<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jint {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            Ok(decoder.plan.output_format.sample_rate_hz as jint)
        })
        .unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOutputChannelCount<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jint {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            Ok(decoder.plan.output_format.channels() as jint)
        })
        .unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeOutputEncoding<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jint {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            use crate::SampleEncoding::*;
            Ok(match decoder.plan.output_format.encoding {
                PcmS16Le => 2,
                Pcm24LePacked => 3,
                PcmS32Le => 4,
            })
        })
        .unwrap_or(0))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeDurationFrames<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jlong {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            i64::try_from(decoder.source.total_frames())
                .map_err(|_| "Audio duration exceeds the Android frame counter.".to_string())
        })
        .unwrap_or(0) as jlong)
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeHasKnownDuration<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) -> jboolean {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            Ok(decoder.source.has_known_duration())
        })
        .unwrap_or(false) as jboolean)
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeRead<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
    buffer: JByteBuffer<'local>,
    max_bytes: jint,
) -> jint {
    with_native_env(env, |env| {
        let address = match env.get_direct_buffer_address(&buffer) {
            Ok(address) if !address.is_null() => address,
            Ok(_) => {
                throw(env, "PAC PCM output requires a direct ByteBuffer.");
                return Ok(-1);
            }
            Err(error) => {
                throw(env, format!("Could not access the PAC PCM buffer: {error}"));
                return Ok(-1);
            }
        };
        let capacity = match env.get_direct_buffer_capacity(&buffer) {
            Ok(capacity) => capacity,
            Err(error) => {
                throw(
                    env,
                    format!("Could not inspect the PAC PCM buffer: {error}"),
                );
                return Ok(-1);
            }
        };
        if max_bytes <= 0 || max_bytes as usize > capacity {
            throw(env, "PAC PCM buffer length is invalid.");
            return Ok(-1);
        }
        Ok(with_decoder(env, handle, |decoder| {
            let output_format = decoder.plan.output_format;
            let frame_bytes = output_format
                .bytes_per_frame()
                .map_err(|error| error.to_string())?;
            let length = max_bytes as usize;
            if length % frame_bytes != 0 {
                return Err(
                    "PAC PCM buffer must contain complete negotiated sample frames.".into(),
                );
            }
            let output = unsafe { std::slice::from_raw_parts_mut(address, length) };
            let frames = decoder.read_frames(output)?;
            let bytes = frames
                .checked_mul(frame_bytes)
                .ok_or_else(|| "PAC PCM byte count overflow.".to_string())?;
            jint::try_from(bytes)
                .map_err(|_| "PAC PCM block exceeds Android buffer limits.".to_string())
        })
        .unwrap_or(-1))
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSeek<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
    frame: jlong,
) -> jboolean {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            let frame = u64::try_from(frame)
                .map_err(|_| "PAC seek position must be non-negative.".to_string())?;
            decoder.seek_frame(frame)?;
            Ok(true)
        })
        .unwrap_or(false) as jboolean)
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSetReplayGain(
    env: EnvUnowned<'_>,
    _this: JObject<'_>,
    handle: jlong,
    enabled: jboolean,
) -> jboolean {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            decoder.set_replay_gain_enabled(enabled)?;
            Ok(true)
        })
        .unwrap_or(false) as jboolean)
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSetDspPreset<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
    preset: jint,
) -> jboolean {
    with_native_env(env, |env| {
        Ok(with_decoder(env, handle, |decoder| {
            let preset = u8::try_from(preset)
                .map_err(|_| "PAC DSP preset must be between 0 and 3.".to_string())?;
            decoder.set_dsp_preset(preset)?;
            Ok(true)
        })
        .unwrap_or(false) as jboolean)
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeSetDspSettings<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
    settings: JString<'local>,
) -> jboolean {
    with_native_env(env, |env| {
        let raw = match settings.try_to_string(env) {
            Ok(value) => value,
            Err(error) => {
                throw(env, format!("PAC DSP settings could not be read: {error}"));
                return Ok(false);
            }
        };
        let values = raw
            .split(',')
            .map(str::parse::<f64>)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| "PAC DSP settings contain an invalid number.".to_string());
        let values = match values {
            Ok(values) if values.len() == 21 => values,
            Ok(_) => {
                throw(env, "PAC DSP requires 21 numeric settings.");
                return Ok(false);
            }
            Err(error) => {
                throw(env, error);
                return Ok(false);
            }
        };
        let gains: [f64; 10] = match values[..10].try_into() {
            Ok(gains) => gains,
            Err(_) => {
                throw(env, "PAC EQ requires exactly 10 band gains.");
                return Ok(false);
            }
        };
        let crossfeed_mix = values[10];
        let stereo_width = values[11];
        let bass_db = values[12];
        let treble_db = values[13];
        let compressor_enabled = values[14] == 1.0;
        let compressor_threshold_db = values[15];
        let compressor_ratio = values[16];
        let compressor_knee_db = values[17];
        let compressor_attack_ms = values[18];
        let compressor_release_ms = values[19];
        let limiter_enabled = values[20] == 1.0;
        if (values[14] != 0.0 && values[14] != 1.0) || (values[20] != 0.0 && values[20] != 1.0) {
            throw(env, "PAC compressor and limiter flags must be 0 or 1.");
            return Ok(false);
        }
        Ok(with_decoder(env, handle, |decoder| {
            decoder.set_dsp_settings(
                gains,
                crossfeed_mix,
                stereo_width,
                bass_db,
                treble_db,
                compressor_enabled,
                compressor_threshold_db,
                compressor_ratio,
                compressor_knee_db,
                compressor_attack_ms,
                compressor_release_ms,
                limiter_enabled,
            )?;
            Ok(true)
        })
        .unwrap_or(false) as jboolean)
    })
}

#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_PacNativeBridge_nativeClose<
    'local,
>(
    env: EnvUnowned<'local>,
    _this: JObject<'local>,
    handle: jlong,
) {
    with_native_env(env, |_env| {
        if handle != 0 {
            // Ownership is transferred by nativeOpen and consumed exactly once here.
            unsafe {
                drop(Box::from_raw(handle as *mut DecoderHandle));
            }
        }
        Ok(())
    });
}

#[cfg(test)]
mod dsdiff_jni_tests {
    use super::*;
    use std::cell::RefCell;
    use std::io::{Cursor, Read, Seek, SeekFrom, Write};
    use std::rc::Rc;
    use wavpack::{WavpackWrite, WavpackWriter};

    #[derive(Clone, Default)]
    struct SharedWavpackBuffer(Rc<RefCell<Cursor<Vec<u8>>>>);

    impl SharedWavpackBuffer {
        fn snapshot(&self) -> Vec<u8> {
            self.0.borrow().get_ref().clone()
        }
    }

    impl Read for SharedWavpackBuffer {
        fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
            self.0.borrow_mut().read(buffer)
        }
    }

    impl Write for SharedWavpackBuffer {
        fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
            self.0.borrow_mut().write(buffer)
        }

        fn flush(&mut self) -> std::io::Result<()> {
            self.0.borrow_mut().flush()
        }
    }

    impl Seek for SharedWavpackBuffer {
        fn seek(&mut self, position: SeekFrom) -> std::io::Result<u64> {
            self.0.borrow_mut().seek(position)
        }
    }

    impl WavpackWrite for SharedWavpackBuffer {}

    fn encoded_wavpack(samples: &[i32], dsd: bool) -> Vec<u8> {
        let buffer = SharedWavpackBuffer::default();
        {
            let mut builder = WavpackWriter::with_writer(buffer.clone());
            builder = if dsd {
                builder
                    .add_bytes_per_sample(1)
                    .add_bits_per_sample(8)
                    .add_num_channels(2)
                    .add_channel_mask(3)
                    .add_sample_rate(352_800)
                    .add_qmode(0x20)
            } else {
                builder
                    .add_bytes_per_sample(2)
                    .add_bits_per_sample(16)
                    .add_num_channels(2)
                    .add_channel_mask(3)
                    .add_sample_rate(44_100)
            };
            let mut input = samples.to_vec();
            builder.build().unwrap().pack_samples(&mut input).unwrap();
        }
        buffer.snapshot()
    }

    fn chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&(payload.len() as u64).to_be_bytes());
        output.extend_from_slice(payload);
        if payload.len() & 1 != 0 {
            output.push(0);
        }
    }

    fn stereo_dsdiff() -> Vec<u8> {
        let mut properties = b"SND ".to_vec();
        chunk(b"FS  ", &2_822_400u32.to_be_bytes(), &mut properties);
        let mut channels = 2u16.to_be_bytes().to_vec();
        channels.extend_from_slice(b"L   R   ");
        chunk(b"CHNL", &channels, &mut properties);
        let mut compression = b"DSD ".to_vec();
        compression.push(0);
        chunk(b"CMPR", &compression, &mut properties);

        let mut body = Vec::new();
        chunk(b"PROP", &properties, &mut body);
        chunk(b"DSD ", &[0xff; 64], &mut body);
        let mut file = b"FRM8".to_vec();
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);
        file
    }

    fn dsf_chunk(id: &[u8; 4], payload: &[u8], output: &mut Vec<u8>) {
        output.extend_from_slice(id);
        output.extend_from_slice(&((payload.len() as u64) + 12).to_le_bytes());
        output.extend_from_slice(payload);
    }

    fn stereo_dsf() -> Vec<u8> {
        let mut format = Vec::new();
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
        format.extend_from_slice(&2u32.to_le_bytes());
        format.extend_from_slice(&2_822_400u32.to_le_bytes());
        format.extend_from_slice(&1u32.to_le_bytes());
        format.extend_from_slice(&255u64.to_le_bytes());
        format.extend_from_slice(&4u32.to_le_bytes());
        format.extend_from_slice(&0u32.to_le_bytes());

        let mut body = Vec::new();
        dsf_chunk(b"fmt ", &format, &mut body);
        let mut data = Vec::new();
        for _ in 0..8 {
            let start = data.len();
            data.resize(start + 4, 0x96);
            let start = data.len();
            data.resize(start + 4, 0x69);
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

    fn stereo_dst_dsdiff() -> Vec<u8> {
        let mut properties = b"SND ".to_vec();
        chunk(b"FS  ", &2_822_400u32.to_be_bytes(), &mut properties);
        let mut channels = 2u16.to_be_bytes().to_vec();
        channels.extend_from_slice(b"L   R   ");
        chunk(b"CHNL", &channels, &mut properties);
        let mut compression = b"DST ".to_vec();
        compression.push(0);
        chunk(b"CMPR", &compression, &mut properties);

        let mut dst = Vec::new();
        let mut frame_table = Vec::new();
        frame_table.extend_from_slice(&1u32.to_be_bytes());
        frame_table.extend_from_slice(&75u16.to_be_bytes());
        chunk(b"FRTE", &frame_table, &mut dst);
        let mut frame = vec![0; 1 + 9_408];
        frame[1..].fill(0x69);
        chunk(b"DSTF", &frame, &mut dst);

        let mut body = Vec::new();
        chunk(b"PROP", &properties, &mut body);
        chunk(b"DST ", &dst, &mut body);
        let mut file = b"FRM8".to_vec();
        file.extend_from_slice(&((4 + body.len()) as u64).to_be_bytes());
        file.extend_from_slice(b"DSD ");
        file.extend_from_slice(&body);
        file
    }

    #[test]
    fn wavpack_signature_dispatch_uses_integer_pcm_for_regular_files() {
        let samples = [0, 16_384, -16_384, 32_767, -32_768, 8_192];
        let bytes = encoded_wavpack(&samples, false);
        let mut source = open_decoder(Cursor::new(bytes)).unwrap();
        assert!(matches!(&source, DecoderSource::Wavpack(_)));
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
        assert_eq!(source.total_frames(), 3);

        let mut pcm = [0u8; 12];
        assert_eq!(source.read_frames(&mut pcm).unwrap(), 3);
        for (index, sample) in samples.iter().enumerate() {
            assert_eq!(
                &pcm[index * 2..index * 2 + 2],
                &(*sample as i16).to_le_bytes()
            );
        }
    }

    #[test]
    fn wavpack_dsd_defaults_to_pcm_and_only_uses_dop_when_requested() {
        let samples: Vec<i32> = (0..512)
            .map(|index| if index % 2 == 0 { 0xAA } else { 0x55 })
            .collect();
        let bytes = encoded_wavpack(&samples, true);

        let mut pcm_source = open_decoder(Cursor::new(bytes.clone())).unwrap();
        assert!(matches!(pcm_source, DecoderSource::Wavpack(_)));
        assert_eq!(pcm_source.format().sample_rate_hz, 44_100);
        assert_eq!(pcm_source.format().encoding, SampleEncoding::PcmS32Le);
        assert_eq!(pcm_source.total_frames(), 32);
        let mut pcm = vec![0u8; 32 * 2 * 4];
        assert_eq!(pcm_source.read_frames(&mut pcm).unwrap(), 32);

        let dop_source = open_dop_decoder(Cursor::new(bytes)).unwrap();
        assert!(matches!(&dop_source, DecoderSource::Dop(_)));
        assert_eq!(dop_source.format().sample_rate_hz, 176_400);
        assert_eq!(dop_source.format().encoding, SampleEncoding::Pcm24LePacked);
        assert_eq!(dop_source.total_frames(), 128);
    }

    #[test]
    fn dsdiff_native_source_emits_bounded_s32_pcm_and_supports_fir_safe_seeking() {
        let reader: Box<dyn ReadSeek> = Box::new(Cursor::new(stereo_dsdiff()));
        let stream = DsdiffStream::open(reader).unwrap();
        let mut source =
            DecoderSource::Dsd(Box::new(DsdPcmDecoder::from_dsdiff_stream(stream).unwrap()));

        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channels(), 2);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS32Le);
        assert!(source.has_known_duration());
        assert_eq!(source.total_frames(), 4);

        let mut first = [0u8; 16];
        let mut second = [0u8; 16];
        assert_eq!(source.read_frames(&mut first).unwrap(), 2);
        assert_eq!(source.read_frames(&mut second).unwrap(), 2);
        assert_eq!(source.position_frames(), 4);
        assert_eq!(source.read_frames(&mut second).unwrap(), 0);
        source.seek_frame(1).unwrap();
        assert_eq!(source.position_frames(), 1);
        let mut sought = [0u8; 8];
        assert_eq!(source.read_frames(&mut sought).unwrap(), 1);
    }

    #[test]
    fn dsf_signature_dispatch_streams_bit_reversed_pcm_to_android_format() {
        let mut source = open_decoder(Cursor::new(stereo_dsf())).unwrap();
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channels(), 2);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS32Le);
        assert_eq!(source.total_frames(), 3);
        assert!(source.has_known_duration());

        let mut pcm = [0u8; 3 * 2 * 4];
        assert_eq!(source.read_frames(&mut pcm).unwrap(), 3);
        assert_eq!(source.position_frames(), 3);
        assert_eq!(source.read_frames(&mut pcm).unwrap(), 0);
        source.seek_frame(1).unwrap();
        assert_eq!(source.position_frames(), 1);
        let mut sought = [0u8; 8];
        assert_eq!(source.read_frames(&mut sought).unwrap(), 1);
    }

    #[test]
    fn dst_dsdiff_native_source_decodes_one_bounded_frame_to_pcm() {
        let reader: Box<dyn ReadSeek> = Box::new(Cursor::new(stereo_dst_dsdiff()));
        let stream = DsdiffStream::open(reader).unwrap();
        let mut source =
            DecoderSource::Dsd(Box::new(DsdPcmDecoder::from_dsdiff_stream(stream).unwrap()));
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.total_frames(), 588);

        let mut pcm = vec![0u8; 588 * 2 * 4];
        assert_eq!(source.read_frames(&mut pcm).unwrap(), 588);
        assert_eq!(source.position_frames(), 588);
        assert_eq!(source.read_frames(&mut pcm).unwrap(), 0);
        source.seek_frame(294).unwrap();
        assert_eq!(source.position_frames(), 294);
        let mut sought = vec![0u8; 294 * 2 * 4];
        assert_eq!(source.read_frames(&mut sought).unwrap(), 294);
    }

    #[test]
    fn ape_signature_dispatch_accepts_id3v2_prefixed_ape_files() {
        const APE: &[u8] = include_bytes!("../tests/fixtures/ape/short_16s_c2000.ape");
        let mut tagged = b"ID3\x04\x00\x00\x00\x00\x00\x00".to_vec();
        tagged.extend_from_slice(APE);
        let source = open_decoder(Cursor::new(tagged)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
    }

    #[test]
    fn ape_signature_dispatch_streams_bit_exact_pcm_and_supports_sample_seek() {
        const APE: &[u8] = include_bytes!("../tests/fixtures/ape/short_16s_c2000.ape");
        const WAV: &[u8] = include_bytes!("../tests/fixtures/ref/short_16s_c2000.wav");
        let expected = &WAV[44..];
        let mut source = open_decoder(Cursor::new(APE)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channels(), 2);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
        assert_eq!(source.total_frames(), (expected.len() / 4) as u64);
        let mut decoded = vec![0u8; expected.len()];
        assert_eq!(
            source.read_frames(&mut decoded).unwrap(),
            expected.len() / 4
        );
        assert_eq!(decoded, expected);
        source.seek_frame(37).unwrap();
        let mut seeked = [0u8; 40];
        assert_eq!(source.read_frames(&mut seeked).unwrap(), 10);
        assert_eq!(&seeked, &expected[37 * 4..47 * 4]);
    }
}

#[cfg(test)]
mod fd_source_tests {
    use super::BoundedFdSource;
    use std::fs::{File, OpenOptions};
    use std::io::{Read, Seek, SeekFrom, Write};
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temporary_file() -> (std::path::PathBuf, File) {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("system clock must be after the Unix epoch")
            .as_nanos();
        let path =
            std::env::temp_dir().join(format!("pac-fd-source-{}-{nonce}.bin", std::process::id()));
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .open(&path)
            .expect("temporary source file must be created");
        (path, file)
    }

    #[test]
    fn descriptor_source_reads_and_seeks_only_inside_asset_range() {
        let (path, mut file) = temporary_file();
        file.write_all(b"prefixPAYLOADsuffix").unwrap();
        file.seek(SeekFrom::Start(0)).unwrap();

        let mut source = BoundedFdSource::new(file, 6, 7).unwrap();
        let mut contents = Vec::new();
        source.read_to_end(&mut contents).unwrap();
        assert_eq!(contents, b"PAYLOAD");

        source.seek(SeekFrom::Start(2)).unwrap();
        let mut tail = [0; 5];
        assert_eq!(source.read(&mut tail).unwrap(), 5);
        assert_eq!(&tail, b"YLOAD");
        assert_eq!(source.read(&mut tail).unwrap(), 0);
        assert!(source.seek(SeekFrom::Start(8)).is_err());

        drop(source);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn descriptor_source_rejects_ranges_outside_file() {
        let (path, file) = temporary_file();
        file.set_len(8).unwrap();
        assert!(BoundedFdSource::new(file, 7, 2).is_err());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn descriptor_source_derives_length_when_provider_reports_unknown_length() {
        let (path, mut file) = temporary_file();
        file.write_all(b"0123456789").unwrap();
        let mut source = BoundedFdSource::new(file, 3, -1).unwrap();
        let mut contents = Vec::new();
        source.read_to_end(&mut contents).unwrap();
        assert_eq!(contents, b"3456789");
        drop(source);
        std::fs::remove_file(path).unwrap();
    }
}

#[cfg(test)]
mod replay_gain_pipeline_tests {
    use super::*;

    #[test]
    fn replay_gain_without_custom_dsp_uses_pcm_processing() {
        let settings = effective_dsp_settings(None, Some(-6.0)).unwrap();
        assert!(settings.enabled);
        assert_eq!(settings.preamp_db, -6.0);
        assert!(!settings.limiter_enabled);
    }

    #[test]
    fn positive_replay_gain_enables_sample_peak_soft_control() {
        let settings = effective_dsp_settings(None, Some(4.0)).unwrap();
        assert!(settings.enabled);
        assert_eq!(settings.preamp_db, 4.0);
        assert!(settings.limiter_enabled);
    }

    #[test]
    fn replay_gain_composes_with_user_dsp_and_respects_preamp_bounds() {
        let base = DspSettings {
            enabled: true,
            preamp_db: -4.0,
            ..DspSettings::default()
        };
        let settings = effective_dsp_settings(Some(base), Some(3.0)).unwrap();
        assert_eq!(settings.preamp_db, -1.0);
        assert!(settings.limiter_enabled);

        let settings = effective_dsp_settings(Some(base), Some(12.0)).unwrap();
        assert_eq!(settings.preamp_db, 8.0);
    }

    #[test]
    fn replay_gain_disabled_preserves_user_dsp_and_no_tag_keeps_raw_path() {
        let base = DspSettings {
            enabled: true,
            preamp_db: -2.0,
            ..DspSettings::default()
        };
        assert_eq!(effective_dsp_settings(Some(base), None), Some(base));
        assert!(effective_dsp_settings(None, None).is_none());
    }
}
