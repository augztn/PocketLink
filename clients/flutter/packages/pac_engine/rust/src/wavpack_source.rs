//! Bounded streaming WavPack PCM decoding through the BSD-licensed libwavpack.

use crate::source::{PcmSource, PcmSourceError};
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use std::io::{self, Read, Seek, SeekFrom};
use wavpack::{WavpackRead, WavpackReader};

const DECODE_CHUNK_FRAMES: usize = 4096;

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

/// Sequential WavPack integer PCM decoder. DSD streams are opened in
/// libwavpack's DSD-to-PCM mode. Integer output is normalized to S32LE
/// without reducing the source's integer precision.
pub struct WavpackPcmSource {
    reader: WavpackReader,
    format: PcmFormat,
    total_frames: Option<u64>,
    position_frames: u64,
    channels: usize,
    bits_per_sample: u8,
    scratch: Vec<i32>,
}

// SAFETY: WavpackReader owns a C context and a boxed input callback object.
// Its input is Send + Sync, and PAC serializes decoder operations through the
// JNI decoder-map mutex. The context is movable but never accessed concurrently.
unsafe impl Send for WavpackPcmSource {}

impl WavpackPcmSource {
    pub fn open<R: Read + Seek + Send + Sync + 'static>(reader: R) -> Result<Self, String> {
        let input = PacWavpackReader::new(reader)
            .map_err(|error| format!("could not inspect WavPack source: {error}"))?;
        let mut reader = WavpackReader::with_reader(input)
            .dsd_as_pcm()
            .build()
            .map_err(|error| format!("could not open WavPack source: {error}"))?;

        // MODE_FLOAT is part of WavPack's public C API (wavpack.h).
        const MODE_FLOAT: i32 = 0x8;
        let mode = reader.get_mode().map_err(|error| error.to_string())?;
        if mode & MODE_FLOAT != 0 {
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
        if !(8..=32).contains(&bits_per_sample) {
            return Err(format!(
                "unsupported WavPack integer depth: {bits_per_sample} bits"
            ));
        }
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

        let channels = reader
            .get_num_channels()
            .map_err(|error| error.to_string())?;
        let channel_mask = reader
            .get_channel_mask()
            .map_err(|error| error.to_string())?;
        let channel_mask = u32::try_from(channel_mask).unwrap_or_default();
        let layout = channel_layout(channels, channel_mask)?;
        let sample_rate_hz = reader
            .get_sample_rate()
            .map_err(|error| error.to_string())?;
        let format = PcmFormat::new(sample_rate_hz, layout, SampleEncoding::PcmS32Le)
            .map_err(|error| error.to_string())?;
        let total_samples = reader
            .get_num_samples()
            .map_err(|error| error.to_string())?;
        let total_frames = u64::try_from(total_samples).ok();
        let channels =
            usize::try_from(channels).map_err(|_| "WavPack channel count is out of range.")?;
        let scratch_len = DECODE_CHUNK_FRAMES
            .checked_mul(channels)
            .ok_or("WavPack scratch buffer size overflow.")?;
        let mut scratch = Vec::new();
        scratch
            .try_reserve_exact(scratch_len)
            .map_err(|_| "could not allocate the bounded WavPack decode buffer.")?;
        scratch.resize(scratch_len, 0);

        Ok(Self {
            reader,
            format,
            total_frames,
            position_frames: 0,
            channels,
            bits_per_sample: u8::try_from(bits_per_sample)
                .map_err(|_| "WavPack bit depth is out of range.")?,
            scratch,
        })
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
        if maximum_frames == 0
            || self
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
        let shift = u32::from(32 - self.bits_per_sample);
        for (index, sample) in self.scratch[..sample_count].iter().enumerate() {
            let scaled = sample.wrapping_shl(shift);
            let offset = index * 4;
            destination[offset..offset + 4].copy_from_slice(&scaled.to_le_bytes());
        }

        let frames_read = u64::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)?;
        self.position_frames = self
            .position_frames
            .checked_add(frames_read)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        usize::try_from(frames_read).map_err(|_| PcmSourceError::OffsetOverflow)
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
    fn decodes_lossless_stereo_wavpack_to_full_scale_s32le_and_seeks() {
        let input = vec![0, 16_384, -16_384, 32_767, -32_768, 8_192];
        let bytes = encoded_stereo_wavpack(&input);
        let mut source = WavpackPcmSource::open(Cursor::new(bytes)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channels(), 2);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS32Le);
        assert_eq!(source.total_frames(), 3);
        assert!(source.has_known_duration());

        let mut output = [0u8; 3 * 2 * 4];
        assert_eq!(source.read_frames(&mut output).unwrap(), 3);
        for (index, sample) in input.iter().enumerate() {
            let expected = sample.wrapping_shl(16).to_le_bytes();
            assert_eq!(&output[index * 4..index * 4 + 4], &expected);
        }
        assert_eq!(source.position_frames(), 3);
        assert_eq!(source.read_frames(&mut output).unwrap(), 0);

        source.seek_frame(1).unwrap();
        let mut frame = [0u8; 8];
        assert_eq!(source.read_frames(&mut frame).unwrap(), 1);
        assert_eq!(&frame[..4], &input[2].wrapping_shl(16).to_le_bytes());
        assert_eq!(&frame[4..], &input[3].wrapping_shl(16).to_le_bytes());
    }

    #[test]
    fn opens_dsd_wavpack_through_libwavpack_pcm_conversion() {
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
        let mut source = WavpackPcmSource::open(Cursor::new(bytes)).unwrap();

        assert_eq!(source.format().encoding, SampleEncoding::PcmS32Le);
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.total_frames(), 32);

        let frame_bytes = source.format().bytes_per_frame().unwrap();
        let mut output = vec![0u8; 128 * frame_bytes];
        assert_eq!(source.read_frames(&mut output).unwrap(), 32);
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
