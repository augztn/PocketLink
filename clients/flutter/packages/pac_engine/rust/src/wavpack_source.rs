//! Bounded streaming WavPack PCM and DSD decoding through BSD-licensed libwavpack.

use crate::dsd_pcm::{DsdPcmConfig, DsdPcmStream};
use crate::source::{PcmSource, PcmSourceError};
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use std::io::{self, Read, Seek, SeekFrom};
use wavpack::{WavpackRead, WavpackReader};

const DECODE_CHUNK_FRAMES: usize = 4096;
const DSD_INPUT_CHUNK_BYTES: usize = DECODE_CHUNK_FRAMES * 8;
const WAVPACK_DSD_FLAG: u32 = 0x8000_0000;
const WAVPACK_MODE_FLOAT: i32 = 0x8;
const MAX_DSD_INPUT_RATE_HZ: u32 = 45_158_400;
const MAX_PCM_OUTPUT_RATE_HZ: u32 = 176_400;
const DSD_FALLBACK_OUTPUT_RATE_HZ: u32 = 176_400;

struct PacWavpackReader<R> {
    inner: R,
    length: u64,
}

impl<R: Read + Seek> PacWavpackReader<R> {
    fn new(mut inner: R) -> io::Result<Self> {
        let position = inner.stream_position()?;
        let length = inner.seek(SeekFrom::End(0))?;
        inner.seek(SeekFrom::Start(position))?;
        Ok(Self { inner, length })
    }
}

impl<R: Read + Seek> Read for PacWavpackReader<R> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        self.inner.read(buffer)
    }
}

impl<R: Read + Seek> Seek for PacWavpackReader<R> {
    fn seek(&mut self, position: SeekFrom) -> io::Result<u64> {
        self.inner.seek(position)
    }
}

impl<R: Read + Seek> WavpackRead for PacWavpackReader<R> {
    fn stream_length(&mut self) -> Option<u64> {
        Some(self.length)
    }
}

/// Sequential WavPack source. Integer PCM is preserved exactly in S32LE;
/// WavPack DSD bytes are decoded natively and converted by PAC's streaming FIR.
fn replay_gain_from_tags(tags: &[(String, String)]) -> Option<f64> {
    let mut track_gain = None;
    let mut album_gain = None;
    let mut track_peak = None;
    let mut album_peak = None;
    for (key, value) in tags {
        let normalized = key.trim().to_ascii_lowercase();
        let target = match normalized.as_str() {
            "replaygain_track_gain" | "replay_gain_track_gain" => &mut track_gain,
            "replaygain_album_gain" | "replay_gain_album_gain" => &mut album_gain,
            "replaygain_track_peak" | "replay_gain_track_peak" => &mut track_peak,
            "replaygain_album_peak" | "replay_gain_album_peak" => &mut album_peak,
            _ => continue,
        };
        if target.is_none() {
            *target = if normalized.ends_with("_peak") {
                crate::replay_gain::parse_replay_gain_peak(value)
            } else {
                crate::replay_gain::parse_replay_gain_db(value)
            };
        }
    }
    if let Some(gain) = track_gain {
        Some(crate::replay_gain::cap_replay_gain_db(gain, track_peak))
    } else {
        album_gain.map(|gain| crate::replay_gain::cap_replay_gain_db(gain, album_peak))
    }
}
pub struct WavpackPcmSource {
    reader: WavpackReader,
    format: PcmFormat,
    total_frames: Option<u64>,
    position_frames: u64,
    replay_gain_db: Option<f64>,
    channels: usize,
    bits_per_sample: u8,
    scratch: Vec<i32>,
    dsd_stream: Option<DsdPcmStream>,
    dsd_config: Option<DsdPcmConfig>,
    dsd_scratch_bytes: Vec<u8>,
    dsd_pending_pcm: Vec<f32>,
    dsd_pending_offset_frames: usize,
    dsd_input_position: u64,
    dsd_total_input_frames: Option<u64>,
    dsd_input_sample_rate_hz: Option<u32>,
    dsd_eof: bool,
    dsd_flushed: bool,
}

// SAFETY: WavpackReader owns a C context and a boxed input callback object.
// Its input is Send + Sync, and PAC serializes decoder operations through the
// JNI decoder-map mutex. The context is movable but never accessed concurrently.
unsafe impl Send for WavpackPcmSource {}

impl WavpackPcmSource {
    pub fn open<R: Read + Seek + Send + Sync + 'static>(mut source: R) -> Result<Self, String> {
        let is_dsd = read_wavpack_dsd_flag(&mut source)?;
        let input = PacWavpackReader::new(source)
            .map_err(|error| format!("could not inspect WavPack source: {error}"))?;
        let mut reader = if is_dsd {
            WavpackReader::with_reader(input).dsd_native().build()
        } else {
            WavpackReader::with_reader(input).tags().build()
        }
        .map_err(|error| format!("could not open WavPack source: {error}"))?;

        let replay_gain_db = if is_dsd {
            None
        } else {
            let tags = reader.get_text_tag_items().unwrap_or_default();
            replay_gain_from_tags(&tags)
        };
        let mode = reader.get_mode().map_err(|error| error.to_string())?;
        if mode & WAVPACK_MODE_FLOAT != 0 {
            return Err(
                "floating-point WavPack is not yet supported by PAC's integer PCM contract.".into(),
            );
        }
        let lossy_blocks = reader
            .get_lossy_blocks()
            .map_err(|error| error.to_string())?;
        if lossy_blocks != 0 {
            return Err(
                "hybrid WavPack requires its .wvc correction stream; PAC will not silently play the lossy base stream."
                    .into(),
            );
        }

        let bits_per_sample = reader
            .get_bits_per_sample()
            .map_err(|error| error.to_string())?;
        let bytes_per_sample = reader
            .get_bytes_per_sample()
            .map_err(|error| error.to_string())?;
        let expected_bytes = u32::try_from(bits_per_sample)
            .map_err(|_| "WavPack bit depth is out of range.")?
            .div_ceil(8);
        let bytes_per_sample =
            u32::try_from(bytes_per_sample).map_err(|_| "WavPack byte depth is out of range.")?;
        if bytes_per_sample != expected_bytes {
            return Err("WavPack sample container metadata is inconsistent.".into());
        }

        let channel_count = reader
            .get_num_channels()
            .map_err(|error| error.to_string())?;
        let channel_mask = reader
            .get_channel_mask()
            .map_err(|error| error.to_string())?;
        let channel_mask = u32::try_from(channel_mask).unwrap_or_default();
        let layout = channel_layout(channel_count, channel_mask)?;
        let channels =
            usize::try_from(channel_count).map_err(|_| "WavPack channel count is out of range.")?;
        let sample_rate_hz = reader
            .get_sample_rate()
            .map_err(|error| error.to_string())?;
        let total_samples = reader
            .get_num_samples()
            .map_err(|error| error.to_string())?;
        let total_input_frames = u64::try_from(total_samples).ok();

        let scratch_len = DECODE_CHUNK_FRAMES
            .checked_mul(channels)
            .ok_or("WavPack scratch buffer size overflow.")?;
        let mut scratch = Vec::new();
        scratch
            .try_reserve_exact(scratch_len)
            .map_err(|_| "could not allocate the bounded WavPack decode buffer.")?;
        scratch.resize(scratch_len, 0);

        let mut dsd_stream = None;
        let mut dsd_config_option = None;
        let mut dsd_scratch_bytes = Vec::new();
        let mut dsd_input_sample_rate_hz = None;
        let total_frames;
        let output_sample_rate_hz;

        if is_dsd {
            if bits_per_sample != 8 || bytes_per_sample != 1 {
                return Err(
                    "WavPack DSD native output must be 8-bit interleaved DSD bytes.".into(),
                );
            }
            if sample_rate_hz % 8 != 0 {
                return Err("WavPack DSD byte rate is not divisible by eight.".into());
            }
            let input_sample_rate_hz = sample_rate_hz
                .checked_mul(8)
                .ok_or("WavPack DSD input sample rate overflow.")?;
            dsd_input_sample_rate_hz = Some(input_sample_rate_hz);
            if input_sample_rate_hz > MAX_DSD_INPUT_RATE_HZ {
                return Err(format!(
                    "WavPack DSD rate {input_sample_rate_hz} Hz exceeds PAC's supported DSD1024 input rate."
                ));
            }
            let native_pcm_rate = sample_rate_hz / 8;
            output_sample_rate_hz = if native_pcm_rate <= MAX_PCM_OUTPUT_RATE_HZ {
                native_pcm_rate
            } else {
                DSD_FALLBACK_OUTPUT_RATE_HZ
            };
            if !(8_000..=MAX_PCM_OUTPUT_RATE_HZ).contains(&output_sample_rate_hz)
                || input_sample_rate_hz % output_sample_rate_hz != 0
            {
                return Err("WavPack DSD rate cannot be converted to a supported PCM rate.".into());
            }
            let decimation = input_sample_rate_hz / output_sample_rate_hz;
            total_frames = match total_input_frames {
                Some(input_frames) => {
                    let total_bits = input_frames
                        .checked_mul(8)
                        .ok_or("WavPack DSD duration overflow.")?;
                    Some(total_bits / u64::from(decimation))
                }
                None => None,
            };
            let max_output_frames = match total_frames {
                Some(frames) => usize::try_from(frames)
                    .map_err(|_| "WavPack DSD output duration exceeds addressable memory.")?,
                None => usize::MAX,
            };
            let channel_count = u16::try_from(channels)
                .map_err(|_| "WavPack DSD channel count is out of range.")?;
            let mut dsd_config = DsdPcmConfig::new(output_sample_rate_hz, max_output_frames);
            dsd_config.filter_taps = if decimation <= 64 {
                127
            } else if decimation <= 128 {
                255
            } else {
                511
            };
            dsd_stream = Some(
                DsdPcmStream::new(
                    input_sample_rate_hz,
                    channel_count,
                    dsd_config,
                    DSD_INPUT_CHUNK_BYTES,
                )
                .map_err(|error| {
                    format!("could not initialize PAC WavPack DSD conversion: {error}")
                })?,
            );
            dsd_config_option = Some(dsd_config);
            dsd_scratch_bytes
                .try_reserve_exact(scratch_len)
                .map_err(|_| "could not allocate the bounded WavPack DSD byte buffer.")?;
            dsd_scratch_bytes.resize(scratch_len, 0);
        } else {
            if !(8..=32).contains(&bits_per_sample) {
                return Err(format!(
                    "unsupported WavPack integer depth: {bits_per_sample} bits"
                ));
            }
            output_sample_rate_hz = sample_rate_hz;
            total_frames = total_input_frames;
        }

        let output_encoding = if is_dsd {
            SampleEncoding::PcmS32Le
        } else {
            match bits_per_sample {
                8..=16 => SampleEncoding::PcmS16Le,
                17..=24 => SampleEncoding::Pcm24LePacked,
                25..=32 => SampleEncoding::PcmS32Le,
                bits => return Err(format!("unsupported WavPack integer depth: {bits} bits")),
            }
        };
        let format = PcmFormat::new(output_sample_rate_hz, layout, output_encoding)
            .map_err(|error| error.to_string())?;

        Ok(Self {
            reader,
            format,
            total_frames,
            position_frames: 0,
            replay_gain_db,
            channels,
            bits_per_sample: u8::try_from(bits_per_sample)
                .map_err(|_| "WavPack bit depth is out of range.")?,
            scratch,
            dsd_stream,
            dsd_config: dsd_config_option,
            dsd_scratch_bytes,
            dsd_pending_pcm: Vec::new(),
            dsd_pending_offset_frames: 0,
            dsd_input_position: 0,
            dsd_total_input_frames: if is_dsd { total_input_frames } else { None },
            dsd_input_sample_rate_hz,
            dsd_eof: false,
            dsd_flushed: false,
        })
    }

    pub fn replay_gain_db(&self) -> Option<f64> {
        self.replay_gain_db
    }

    /// Consume this already-open DSD-flagged WavPack stream as native DSD bytes.
    /// The ordinary PCM converter and its buffers are dropped; the underlying
    /// libwavpack context and bounded decode scratch move into the DoP reader.
    pub fn into_dsd_reader(self) -> Result<WavpackDsdReader, String> {
        if self.dsd_stream.is_none() {
            return Err("WavPack source is not DSD-flagged.".into());
        }
        let total_input_frames = self
            .dsd_total_input_frames
            .ok_or("WavPack DSD duration is unavailable for DoP output.")?;
        if total_input_frames % 2 != 0 {
            return Err("WavPack DSD length is not aligned to complete DoP frames.".into());
        }
        let dsd_sample_rate_hz = self
            .dsd_input_sample_rate_hz
            .ok_or("WavPack DSD sample rate is unavailable.")?;
        Ok(WavpackDsdReader {
            reader: self.reader,
            channels: self.channels,
            dsd_sample_rate_hz,
            total_input_frames,
            position_input_frames: 0,
            scratch: self.scratch,
        })
    }

    fn read_pcm_frames(
        &mut self,
        destination: &mut [u8],
        maximum_frames: usize,
    ) -> Result<usize, PcmSourceError> {
        if self
            .total_frames
            .is_some_and(|total| self.position_frames >= total)
        {
            return Ok(0);
        }

        let mut request_frames = maximum_frames.min(DECODE_CHUNK_FRAMES);
        if let Some(total) = self.total_frames {
            let remaining = usize::try_from(total - self.position_frames).unwrap_or(usize::MAX);
            request_frames = request_frames.min(remaining);
        }
        let request_samples = request_frames
            .checked_mul(self.channels)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let frames_read = self
            .reader
            .unpack_samples(&mut self.scratch[..request_samples])
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        let frames_read =
            usize::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)?;
        if frames_read == 0 {
            return Ok(0);
        }
        if frames_read > request_frames {
            return Err(PcmSourceError::Decode(
                "libwavpack returned more frames than the supplied buffer.".into(),
            ));
        }

        let sample_count = frames_read
            .checked_mul(self.channels)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        let target_bits = match self.format.encoding {
            SampleEncoding::PcmS16Le => 16,
            SampleEncoding::Pcm24LePacked => 24,
            SampleEncoding::PcmS32Le => 32,
        };
        let shift = u32::from(target_bits - self.bits_per_sample);
        let bytes_per_sample = self.format.encoding.bytes_per_sample();
        for (index, sample) in self.scratch[..sample_count].iter().enumerate() {
            let scaled = sample.wrapping_shl(shift).to_le_bytes();
            let offset = index * bytes_per_sample;
            destination[offset..offset + bytes_per_sample]
                .copy_from_slice(&scaled[..bytes_per_sample]);
        }

        let frames_read = u64::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)?;
        self.position_frames = self
            .position_frames
            .checked_add(frames_read)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        usize::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)
    }

    fn read_dsd_frames(
        &mut self,
        destination: &mut [u8],
        maximum_frames: usize,
    ) -> Result<usize, PcmSourceError> {
        let mut written_frames = 0usize;

        while written_frames < maximum_frames {
            let pending_frames = self.dsd_pending_pcm.len() / self.channels;
            if self.dsd_pending_offset_frames < pending_frames {
                let available = pending_frames - self.dsd_pending_offset_frames;
                let copy_frames = available.min(maximum_frames - written_frames);
                for frame in 0..copy_frames {
                    for channel in 0..self.channels {
                        let pending_index =
                            (self.dsd_pending_offset_frames + frame) * self.channels + channel;
                        let sample = normalized_f32_to_s32(self.dsd_pending_pcm[pending_index]);
                        let output_index = (written_frames + frame) * self.channels + channel;
                        let byte_offset = output_index * 4;
                        destination[byte_offset..byte_offset + 4]
                            .copy_from_slice(&sample.to_le_bytes());
                    }
                }
                self.dsd_pending_offset_frames += copy_frames;
                written_frames += copy_frames;
                let copied_frames =
                    u64::try_from(copy_frames).map_err(|_| PcmSourceError::OffsetOverflow)?;
                self.position_frames = self
                    .position_frames
                    .checked_add(copied_frames)
                    .ok_or(PcmSourceError::OffsetOverflow)?;
                if self.dsd_pending_offset_frames == pending_frames {
                    self.dsd_pending_pcm.clear();
                    self.dsd_pending_offset_frames = 0;
                }
                continue;
            }

            if self.dsd_eof {
                if !self.dsd_flushed {
                    self.dsd_pending_pcm = self
                        .dsd_stream
                        .as_mut()
                        .ok_or_else(|| PcmSourceError::Decode("missing WavPack DSD stream".into()))?
                        .flush()
                        .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
                    self.dsd_pending_offset_frames = 0;
                    self.dsd_flushed = true;
                    continue;
                }
                break;
            }

            if self
                .dsd_total_input_frames
                .is_some_and(|total| self.dsd_input_position >= total)
            {
                self.dsd_eof = true;
                continue;
            }

            let mut request_frames = DECODE_CHUNK_FRAMES;
            if let Some(total) = self.dsd_total_input_frames {
                let remaining =
                    usize::try_from(total - self.dsd_input_position).unwrap_or(usize::MAX);
                request_frames = request_frames.min(remaining);
            }
            if request_frames == 0 {
                self.dsd_eof = true;
                continue;
            }
            let request_samples = request_frames
                .checked_mul(self.channels)
                .ok_or(PcmSourceError::OffsetOverflow)?;
            let frames_read = self
                .reader
                .unpack_samples(&mut self.scratch[..request_samples])
                .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
            let frames_read =
                usize::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)?;
            if frames_read == 0 {
                self.dsd_eof = true;
                continue;
            }
            if frames_read > request_frames {
                return Err(PcmSourceError::Decode(
                    "libwavpack returned more DSD frames than the supplied buffer.".into(),
                ));
            }

            let sample_count = frames_read
                .checked_mul(self.channels)
                .ok_or(PcmSourceError::OffsetOverflow)?;
            for index in 0..sample_count {
                self.dsd_scratch_bytes[index] = self.scratch[index] as u8;
            }
            let frames_read =
                u64::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)?;
            self.dsd_input_position = self
                .dsd_input_position
                .checked_add(frames_read)
                .ok_or(PcmSourceError::OffsetOverflow)?;
            self.dsd_pending_pcm = self
                .dsd_stream
                .as_mut()
                .ok_or_else(|| PcmSourceError::Decode("missing WavPack DSD stream".into()))?
                .process_chunk(&self.dsd_scratch_bytes[..sample_count])
                .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
            if self.dsd_pending_pcm.len() % self.channels != 0 {
                return Err(PcmSourceError::Decode(
                    "PAC DSD converter returned a partial interleaved PCM frame.".into(),
                ));
            }
            self.dsd_pending_offset_frames = 0;
        }

        Ok(written_frames)
    }
}

impl PcmSource for WavpackPcmSource {
    fn format(&self) -> PcmFormat {
        self.format
    }

    fn total_frames(&self) -> u64 {
        self.total_frames.unwrap_or(0)
    }

    fn has_known_duration(&self) -> bool {
        self.total_frames.is_some()
    }

    fn position_frames(&self) -> u64 {
        self.position_frames
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        if self.total_frames.is_some_and(|total| frame > total) {
            return Err(PcmSourceError::SeekOutOfRange {
                requested_frame: frame,
                total_frames: self.total_frames.unwrap_or(0),
            });
        }
        if self.dsd_stream.is_some() {
            // DSD-to-PCM seeking must rebuild the FIR history. Replay from the
            // start so the samples after the seek match uninterrupted decoding.
            let result = self
                .reader
                .seek_sample(0)
                .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
            if result == 0 {
                return Err(PcmSourceError::Decode(
                    "libwavpack could not rewind the DSD stream for seeking.".into(),
                ));
            }
            let config = self.dsd_config.ok_or_else(|| {
                PcmSourceError::Decode("missing WavPack DSD conversion configuration".into())
            })?;
            let input_rate = self
                .dsd_input_sample_rate_hz
                .ok_or_else(|| PcmSourceError::Decode("missing WavPack DSD input rate".into()))?;
            let channels =
                u16::try_from(self.channels).map_err(|_| PcmSourceError::OffsetOverflow)?;
            self.dsd_stream = Some(
                DsdPcmStream::new(input_rate, channels, config, DSD_INPUT_CHUNK_BYTES)
                    .map_err(|error| PcmSourceError::Decode(error.to_string()))?,
            );
            self.position_frames = 0;
            self.dsd_input_position = 0;
            self.dsd_pending_pcm.clear();
            self.dsd_pending_offset_frames = 0;
            self.dsd_eof = false;
            self.dsd_flushed = false;

            let frame_bytes = self
                .format
                .bytes_per_frame()
                .map_err(PcmSourceError::InvalidDestination)?;
            let chunk_frames = DECODE_CHUNK_FRAMES;
            let chunk_bytes = chunk_frames
                .checked_mul(frame_bytes)
                .ok_or(PcmSourceError::OffsetOverflow)?;
            let mut discard = vec![0u8; chunk_bytes];
            while self.position_frames < frame {
                let remaining = usize::try_from(frame - self.position_frames).unwrap_or(usize::MAX);
                let requested = remaining.min(chunk_frames);
                let requested_bytes = requested
                    .checked_mul(frame_bytes)
                    .ok_or(PcmSourceError::OffsetOverflow)?;
                let decoded = self.read_dsd_frames(&mut discard[..requested_bytes], requested)?;
                if decoded == 0 {
                    return Err(PcmSourceError::Decode(
                        "WavPack DSD stream ended before the requested seek position.".into(),
                    ));
                }
            }
            return Ok(());
        }

        let requested_frame = frame;
        let sample = i64::try_from(frame).map_err(|_| PcmSourceError::OffsetOverflow)?;
        let result = self
            .reader
            .seek_sample(sample)
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        if result == 0 {
            return Err(PcmSourceError::Decode(
                "libwavpack could not seek to the requested sample.".into(),
            ));
        }
        self.position_frames = requested_frame;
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

        let maximum_frames = destination.len() / frame_bytes;
        if maximum_frames == 0 {
            return Ok(0);
        }
        if self.dsd_stream.is_none()
            && self
                .total_frames
                .is_some_and(|total| self.position_frames >= total)
        {
            return Ok(0);
        }

        if self.dsd_stream.is_some() {
            self.read_dsd_frames(destination, maximum_frames)
        } else {
            self.read_pcm_frames(destination, maximum_frames)
        }
    }
}

/// Sequential native-DSD byte reader used by PAC's DoP carrier source.
pub struct WavpackDsdReader {
    reader: WavpackReader,
    channels: usize,
    dsd_sample_rate_hz: u32,
    total_input_frames: u64,
    position_input_frames: u64,
    scratch: Vec<i32>,
}

// SAFETY: As with WavpackPcmSource, the libwavpack context owns a boxed
// Send + Sync input callback and is only accessed under PAC's JNI map mutex.
unsafe impl Send for WavpackDsdReader {}

impl WavpackDsdReader {
    pub fn open<R: Read + Seek + Send + Sync + 'static>(source: R) -> Result<Self, String> {
        WavpackPcmSource::open(source)?.into_dsd_reader()
    }

    pub fn channels(&self) -> usize {
        self.channels
    }

    pub fn dsd_sample_rate_hz(&self) -> u32 {
        self.dsd_sample_rate_hz
    }

    pub fn total_dsd_bits_per_channel(&self) -> Result<u64, String> {
        self.total_input_frames
            .checked_mul(8)
            .ok_or_else(|| "WavPack DSD duration overflow.".into())
    }

    pub fn read_dsd_bytes(&mut self, destination: &mut [u8]) -> Result<usize, String> {
        if destination.len() % self.channels != 0 {
            return Err("WavPack DSD output buffer is not channel-frame aligned.".into());
        }
        let requested_frames = (destination.len() / self.channels).min(DECODE_CHUNK_FRAMES);
        let remaining = usize::try_from(self.total_input_frames - self.position_input_frames)
            .unwrap_or(usize::MAX);
        let request_frames = requested_frames.min(remaining);
        if request_frames == 0 {
            return Ok(0);
        }
        let request_samples = request_frames
            .checked_mul(self.channels)
            .ok_or_else(|| "WavPack DSD sample count overflow.".to_string())?;
        let frames_read = self
            .reader
            .unpack_samples(&mut self.scratch[..request_samples])
            .map_err(|error| error.to_string())?;
        let frames_read =
            usize::try_from(frames_read).map_err(|_| "WavPack DSD frame count is out of range.")?;
        if frames_read > request_frames {
            return Err("libwavpack returned more DSD frames than the supplied buffer.".into());
        }
        let bytes_read = frames_read
            .checked_mul(self.channels)
            .ok_or_else(|| "WavPack DSD byte count overflow.".to_string())?;
        for (output, sample) in destination[..bytes_read]
            .iter_mut()
            .zip(self.scratch[..bytes_read].iter())
        {
            *output = *sample as u8;
        }
        self.position_input_frames = self
            .position_input_frames
            .checked_add(frames_read as u64)
            .ok_or_else(|| "WavPack DSD position overflow.".to_string())?;
        Ok(bytes_read)
    }
}

fn read_wavpack_dsd_flag<R: Read + Seek>(reader: &mut R) -> Result<bool, String> {
    let position = reader
        .stream_position()
        .map_err(|error| format!("could not inspect WavPack stream position: {error}"))?;
    let read_result = (|| -> io::Result<bool> {
        reader.seek(SeekFrom::Start(0))?;
        let mut header = [0u8; 32];
        reader.read_exact(&mut header)?;
        if &header[..4] != b"wvpk" {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "invalid WavPack block signature",
            ));
        }
        let flags = u32::from_le_bytes([header[24], header[25], header[26], header[27]]);
        Ok(flags & WAVPACK_DSD_FLAG != 0)
    })();
    reader
        .seek(SeekFrom::Start(position))
        .map_err(|error| format!("could not restore WavPack stream position: {error}"))?;
    read_result.map_err(|error| format!("could not inspect WavPack header: {error}"))
}

fn normalized_f32_to_s32(sample: f32) -> i32 {
    if !sample.is_finite() {
        0
    } else if sample >= 1.0 {
        i32::MAX
    } else if sample <= -1.0 {
        i32::MIN
    } else {
        (sample * 2_147_483_648.0) as i32
    }
}

fn channel_layout(channels: i32, channel_mask: u32) -> Result<ChannelLayout, String> {
    match (channels, channel_mask) {
        (1, 0 | 0x4) => Ok(ChannelLayout::Mono),
        (2, 0 | 0x3) => Ok(ChannelLayout::Stereo),
        (6, 0 | 0x3f) => Ok(ChannelLayout::Surround5_1),
        (6, 0x60f) => Ok(ChannelLayout::Surround5_1Side),
        (8, 0 | 0x63f) => Ok(ChannelLayout::Surround7_1),
        _ => Err(format!(
            "PAC does not support WavPack channel count/mask {channels}/{channel_mask:#x}."
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dop_source::DopPcmSource;
    use std::cell::RefCell;
    use std::io::{Cursor, Write};
    use std::rc::Rc;
    use wavpack::{WavpackWrite, WavpackWriter};

    #[derive(Clone, Default)]
    struct SharedBuffer(Rc<RefCell<Cursor<Vec<u8>>>>);

    impl SharedBuffer {
        fn snapshot_bytes(&self) -> Vec<u8> {
            self.0.borrow().get_ref().clone()
        }
    }

    impl Read for SharedBuffer {
        fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
            self.0.borrow_mut().read(buffer)
        }
    }

    impl Write for SharedBuffer {
        fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
            self.0.borrow_mut().write(buffer)
        }

        fn flush(&mut self) -> io::Result<()> {
            self.0.borrow_mut().flush()
        }
    }

    impl Seek for SharedBuffer {
        fn seek(&mut self, position: SeekFrom) -> io::Result<u64> {
            self.0.borrow_mut().seek(position)
        }
    }

    impl WavpackWrite for SharedBuffer {}

    fn encoded_dsd_wavpack(samples: &[i32]) -> Vec<u8> {
        let buffer = SharedBuffer::default();
        {
            let mut writer = WavpackWriter::with_writer(buffer.clone())
                .add_bytes_per_sample(1)
                .add_bits_per_sample(8)
                .add_num_channels(2)
                .add_channel_mask(3)
                .add_sample_rate(352_800)
                .add_qmode(0x20)
                .build()
                .unwrap();
            let mut input = samples.to_vec();
            writer.pack_samples(&mut input).unwrap();
        }
        buffer.snapshot_bytes()
    }

    fn encoded_multichannel_wavpack(channels: u16, channel_mask: u32, samples: &[i32]) -> Vec<u8> {
        let buffer = SharedBuffer::default();
        {
            let mut writer = WavpackWriter::with_writer(buffer.clone())
                .add_bytes_per_sample(2)
                .add_bits_per_sample(16)
                .add_num_channels(i32::from(channels))
                .add_channel_mask(i32::try_from(channel_mask).unwrap())
                .add_sample_rate(48_000)
                .build()
                .unwrap();
            let mut input = samples.to_vec();
            writer.pack_samples(&mut input).unwrap();
        }
        buffer.snapshot_bytes()
    }

    fn encoded_stereo_wavpack(samples: &[i32]) -> Vec<u8> {
        let buffer = SharedBuffer::default();
        {
            let mut writer = WavpackWriter::with_writer(buffer.clone())
                .add_bytes_per_sample(2)
                .add_bits_per_sample(16)
                .add_num_channels(2)
                .add_channel_mask(3)
                .add_sample_rate(44_100)
                .build()
                .unwrap();
            let mut input = samples.to_vec();
            writer.pack_samples(&mut input).unwrap();
        }
        buffer.snapshot_bytes()
    }

    #[test]
    fn decodes_lossless_stereo_wavpack_at_source_precision_and_seeks() {
        let input = vec![0, 16_384, -16_384, 32_767, -32_768, 8_192];
        let bytes = encoded_stereo_wavpack(&input);
        let mut source = WavpackPcmSource::open(Cursor::new(bytes)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channels(), 2);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
        assert_eq!(source.total_frames(), 3);
        assert!(source.has_known_duration());

        let mut output = [0u8; 3 * 2 * 2];
        assert_eq!(source.read_frames(&mut output).unwrap(), 3);
        for (index, sample) in input.iter().enumerate() {
            let expected = (*sample as i16).to_le_bytes();
            assert_eq!(&output[index * 2..index * 2 + 2], &expected);
        }
        assert_eq!(source.position_frames(), 3);
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);

        source.seek_frame(1).unwrap();
        let mut frame = [0u8; 4];
        assert_eq!(source.read_frames(&mut frame).unwrap(), 1);
        assert_eq!(&frame[..2], &(input[2] as i16).to_le_bytes());
        assert_eq!(&frame[2..], &(input[3] as i16).to_le_bytes());
    }

    #[test]
    fn decodes_multichannel_wavpack_pcm_with_explicit_speaker_layouts() {
        let cases = [
            (6, 0x3f, ChannelLayout::Surround5_1),
            (8, 0x63f, ChannelLayout::Surround7_1),
        ];

        for (channels, mask, expected_layout) in cases {
            let samples: Vec<i32> = (0..usize::from(channels) * 2)
                .map(|index| (index as i32 * 1_000) - 8_000)
                .collect();
            let bytes = encoded_multichannel_wavpack(channels, mask, &samples);
            let mut source = WavpackPcmSource::open(Cursor::new(bytes)).unwrap();

            assert_eq!(source.format().channel_layout, expected_layout);
            assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
            assert_eq!(source.format().sample_rate_hz, 48_000);
            assert_eq!(source.total_frames(), 2);

            let frame_bytes = usize::from(channels) * 2;
            let mut output = vec![0u8; frame_bytes * 2];
            assert_eq!(source.read_frames(&mut output).unwrap(), 2);
            for (index, sample) in samples.iter().enumerate() {
                let offset = index * 2;
                assert_eq!(&output[offset..offset + 2], &(*sample as i16).to_le_bytes(),);
            }
        }
    }

    #[test]
    fn decodes_dsd_wavpack_with_pac_fir_to_44100_pcm() {
        let samples: Vec<i32> = (0..512)
            .map(|index| {
                if index % 2 == 0 {
                    i32::from(i8::from_ne_bytes([0xaa]))
                } else {
                    0x55
                }
            })
            .collect();
        let bytes = encoded_dsd_wavpack(&samples);
        let flags = u32::from_le_bytes([bytes[24], bytes[25], bytes[26], bytes[27]]);
        assert_ne!(flags & WAVPACK_DSD_FLAG, 0);

        let mut uninterrupted = WavpackPcmSource::open(Cursor::new(bytes.clone())).unwrap();
        assert_eq!(uninterrupted.format().encoding, SampleEncoding::PcmS32Le);
        assert_eq!(uninterrupted.format().sample_rate_hz, 44_100);
        assert_eq!(uninterrupted.total_frames(), 32);

        let frame_bytes = uninterrupted.format().bytes_per_frame().unwrap();
        let mut reference = vec![0u8; 32 * frame_bytes];
        assert_eq!(uninterrupted.read_frames(&mut reference).unwrap(), 32);
        assert_eq!(uninterrupted.read_frames(&mut reference).unwrap(), 0);

        let mut seeked = WavpackPcmSource::open(Cursor::new(bytes)).unwrap();
        seeked.seek_frame(1).unwrap();
        assert_eq!(seeked.position_frames(), 1);
        let mut after_seek = vec![0u8; 31 * frame_bytes];
        assert_eq!(seeked.read_frames(&mut after_seek).unwrap(), 31);
        assert_eq!(&after_seek, &reference[frame_bytes..]);
        assert_eq!(seeked.read_frames(&mut after_seek).unwrap(), 0);
        assert!(seeked.seek_frame(33).is_err());
    }

    #[test]
    fn dsd_wavpack_can_be_streamed_as_dop_without_pcm_conversion() {
        let samples: Vec<i32> = (0..512)
            .map(|index| {
                if index % 2 == 0 {
                    i32::from(i8::from_ne_bytes([0xAA]))
                } else {
                    0x55
                }
            })
            .collect();
        let bytes = encoded_dsd_wavpack(&samples);
        let mut reader = WavpackDsdReader::open(Cursor::new(bytes.clone())).unwrap();
        assert_eq!(reader.dsd_sample_rate_hz(), 2_822_400);
        assert_eq!(reader.total_dsd_bits_per_channel().unwrap(), 2_048);
        let mut raw = vec![0u8; samples.len()];
        assert_eq!(reader.read_dsd_bytes(&mut raw).unwrap(), samples.len());
        for (actual, expected) in raw.iter().zip(samples.iter()) {
            assert_eq!(*actual, *expected as u8);
        }

        let mut source = DopPcmSource::open_wavpack(Cursor::new(bytes)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 176_400);
        assert_eq!(source.format().encoding, SampleEncoding::Pcm24LePacked);
        assert_eq!(source.total_frames(), 128);
        let mut output = vec![0u8; 128 * 2 * 3];
        assert_eq!(source.read_frames(&mut output).unwrap(), 128);
        assert_eq!(&output[..6], &[0xAA, 0xAA, 0x05, 0x55, 0x55, 0x05]);
        assert_eq!(output[8], 0xFA);
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);
    }

    #[test]
    fn rejects_unknown_channel_masks_instead_of_guessing_channel_order() {
        assert!(channel_layout(6, 0x3ff).is_err());
        assert!(channel_layout(4, 0).is_err());
    }

    #[test]
    fn rejects_partial_pcm_frames_and_out_of_range_seeks() {
        let bytes = encoded_stereo_wavpack(&[1, 2, 3, 4]);
        let mut source = WavpackPcmSource::open(Cursor::new(bytes)).unwrap();
        assert!(source.read_frames(&mut [0; 7]).is_err());
        assert!(source.seek_frame(3).is_err());
    }
}

#[cfg(test)]
mod replay_gain_tests {
    use super::*;

    #[test]
    fn track_gain_precedes_album_gain_and_keys_are_case_insensitive() {
        let tags = vec![
            ("ReplayGain_Album_Gain".into(), "-7.0 dB".into()),
            ("REPLAYGAIN_TRACK_GAIN".into(), "-3.5 dB".into()),
        ];
        assert_eq!(replay_gain_from_tags(&tags), Some(-3.5));
    }

    #[test]
    fn album_gain_is_fallback_and_invalid_track_tag_does_not_mask_it() {
        let tags = vec![
            ("replaygain_track_gain".into(), "not-a-number".into()),
            ("replaygain_album_gain".into(), "-8 dB".into()),
        ];
        assert_eq!(replay_gain_from_tags(&tags), Some(-8.0));
    }

    #[test]
    fn malformed_or_unrelated_tags_are_ignored() {
        let tags = vec![
            ("artist".into(), "PocketLink".into()),
            ("replaygain_track_gain".into(), "NaN".into()),
            ("replaygain_album_gain".into(), "99 dB".into()),
        ];
        assert_eq!(replay_gain_from_tags(&tags), None);
    }
    #[test]
    fn wavpack_peak_metadata_is_paired_with_selected_gain() {
        let tags = vec![
            ("REPLAYGAIN_ALBUM_GAIN".into(), "8 dB".into()),
            ("REPLAYGAIN_ALBUM_PEAK".into(), "2.0".into()),
            ("REPLAYGAIN_TRACK_GAIN".into(), "4 dB".into()),
        ];
        assert_eq!(replay_gain_from_tags(&tags), Some(0.0));

        let album_only = vec![
            ("REPLAYGAIN_ALBUM_GAIN".into(), "4 dB".into()),
            ("REPLAYGAIN_ALBUM_PEAK".into(), "0.5".into()),
        ];
        let expected = -20.0 * 0.5_f64.log10() - 1.0;
        assert!((replay_gain_from_tags(&album_only).unwrap() - expected).abs() < 1e-9);
    }

}
