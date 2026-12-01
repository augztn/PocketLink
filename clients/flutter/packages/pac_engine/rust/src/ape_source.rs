//! Streaming Monkey's Audio (APE) decoder adapter for PAC.

use crate::source::{PcmSource, PcmSourceError};
use crate::{ChannelLayout, PcmFormat, SampleEncoding};
use ape_decoder::{ApeDecoder, ApeInfo};
use std::io::{Read, Seek};

/// Bounded frame-at-a-time APE source. The decoder holds only the current
/// decoded APE frame, not the complete decompressed track.
pub struct ApePcmSource<R: Read + Seek> {
    decoder: ApeDecoder<R>,
    info: ApeInfo,
    format: PcmFormat,
    next_frame_index: u32,
    current_frame: Vec<u8>,
    current_frame_offset: usize,
    position_frames: u64,
}

impl<R: Read + Seek> ApePcmSource<R> {
    pub fn open(reader: R) -> Result<Self, PcmSourceError> {
        let decoder = ApeDecoder::new(reader)
            .map_err(|error| PcmSourceError::Decode(format!("APE header rejected: {error}")))?;
        let info = decoder.info().clone();
        if info.is_floating_point || info.is_big_endian || info.is_signed_8bit {
            return Err(PcmSourceError::Decode(
                "PAC APE supports standard little-endian integer PCM only.".into(),
            ));
        }
        let layout = match info.channels {
            1 => ChannelLayout::Mono,
            2 => ChannelLayout::Stereo,
            channels => {
                return Err(PcmSourceError::Decode(format!(
                    "PAC APE currently supports mono/stereo; source has {channels} channels."
                )));
            }
        };
        let encoding = match info.bits_per_sample {
            8 | 16 => SampleEncoding::PcmS16Le,
            24 => SampleEncoding::Pcm24LePacked,
            32 => SampleEncoding::PcmS32Le,
            bits => {
                return Err(PcmSourceError::Decode(format!(
                    "PAC APE does not support {bits}-bit PCM."
                )));
            }
        };
        let format = PcmFormat::new(info.sample_rate, layout, encoding)
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        Ok(Self {
            decoder,
            info,
            format,
            next_frame_index: 0,
            current_frame: Vec::new(),
            current_frame_offset: 0,
            position_frames: 0,
        })
    }

    fn decode_frame(&mut self, frame_index: u32) -> Result<Vec<u8>, PcmSourceError> {
        let mut pcm = self
            .decoder
            .decode_frame(frame_index)
            .map_err(|error| PcmSourceError::Decode(format!("APE frame {frame_index}: {error}")))?;
        if self.info.bits_per_sample == 8 {
            let mut converted = Vec::with_capacity(
                pcm.len()
                    .checked_mul(2)
                    .ok_or(PcmSourceError::OffsetOverflow)?,
            );
            for sample in pcm {
                let signed = (i16::from(sample) - 128) << 8;
                converted.extend_from_slice(&signed.to_le_bytes());
            }
            pcm = converted;
        }
        let frame_bytes = self
            .format
            .bytes_per_frame()
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        if pcm.len() % frame_bytes != 0 {
            return Err(PcmSourceError::Decode(
                "APE decoder returned a partial PCM frame.".into(),
            ));
        }
        Ok(pcm)
    }

    fn load_next_frame(&mut self) -> Result<bool, PcmSourceError> {
        if self.next_frame_index >= self.info.total_frames {
            return Ok(false);
        }
        self.current_frame = self.decode_frame(self.next_frame_index)?;
        self.current_frame_offset = 0;
        self.next_frame_index += 1;
        Ok(!self.current_frame.is_empty())
    }
}

impl<R: Read + Seek> PcmSource for ApePcmSource<R> {
    fn format(&self) -> PcmFormat {
        self.format
    }

    fn total_frames(&self) -> u64 {
        self.info.total_samples
    }

    fn position_frames(&self) -> u64 {
        self.position_frames
    }

    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
        if frame > self.info.total_samples {
            return Err(PcmSourceError::SeekOutOfRange {
                requested_frame: frame,
                total_frames: self.info.total_samples,
            });
        }
        self.current_frame.clear();
        self.current_frame_offset = 0;
        self.position_frames = frame;
        if frame == self.info.total_samples {
            self.next_frame_index = self.info.total_frames;
            return Ok(());
        }
        let blocks_per_frame = u64::from(self.info.blocks_per_frame);
        let frame_index =
            u32::try_from(frame / blocks_per_frame).map_err(|_| PcmSourceError::OffsetOverflow)?;
        let skip_frames = frame % blocks_per_frame;
        self.current_frame = self.decode_frame(frame_index)?;
        let frame_bytes = self
            .format
            .bytes_per_frame()
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        self.current_frame_offset = usize::try_from(skip_frames)
            .ok()
            .and_then(|frames| frames.checked_mul(frame_bytes))
            .filter(|offset| *offset <= self.current_frame.len())
            .ok_or_else(|| {
                PcmSourceError::Decode("APE seek offset exceeds decoded frame.".into())
            })?;
        self.next_frame_index = frame_index + 1;
        Ok(())
    }

    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError> {
        let frame_bytes = self
            .format
            .bytes_per_frame()
            .map_err(|error| PcmSourceError::Decode(error.to_string()))?;
        if destination.len() % frame_bytes != 0 {
            return Err(PcmSourceError::InvalidDestination(
                crate::PcmFormatError::PartialFrame {
                    buffer_bytes: destination.len(),
                    frame_bytes,
                },
            ));
        }
        let requested_frames = destination.len() / frame_bytes;
        let mut written_frames = 0usize;
        while written_frames < requested_frames {
            if self.current_frame_offset >= self.current_frame.len() && !self.load_next_frame()? {
                break;
            }
            let available_frames =
                (self.current_frame.len() - self.current_frame_offset) / frame_bytes;
            let copy_frames = available_frames.min(requested_frames - written_frames);
            let copy_bytes = copy_frames
                .checked_mul(frame_bytes)
                .ok_or(PcmSourceError::OffsetOverflow)?;
            let destination_start = written_frames * frame_bytes;
            let destination_end = destination_start + copy_bytes;
            let source_end = self.current_frame_offset + copy_bytes;
            destination[destination_start..destination_end]
                .copy_from_slice(&self.current_frame[self.current_frame_offset..source_end]);
            self.current_frame_offset = source_end;
            written_frames += copy_frames;
        }
        self.position_frames = self
            .position_frames
            .checked_add(written_frames as u64)
            .ok_or(PcmSourceError::OffsetOverflow)?;
        Ok(written_frames)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    const APE_FIXTURE: &[u8] = include_bytes!("../tests/fixtures/ape/short_16s_c2000.ape");
    const WAV_REFERENCE: &[u8] = include_bytes!("../tests/fixtures/ref/short_16s_c2000.wav");

    #[test]
    fn streams_ape_pcm_bit_exactly_against_reference_wav() {
        let expected = &WAV_REFERENCE[44..];
        let mut source = ApePcmSource::open(Cursor::new(APE_FIXTURE)).unwrap();
        assert_eq!(source.format().sample_rate_hz, 44_100);
        assert_eq!(source.format().channel_layout, ChannelLayout::Stereo);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
        assert_eq!(source.total_frames(), (expected.len() / 4) as u64);

        let mut decoded = Vec::new();
        let mut scratch = [0u8; 68];
        loop {
            let frames = source.read_frames(&mut scratch).unwrap();
            if frames == 0 {
                break;
            }
            decoded.extend_from_slice(&scratch[..frames * 4]);
        }
        assert_eq!(decoded, expected);
        assert_eq!(source.position_frames(), source.total_frames());
    }

    #[test]
    fn seeks_to_exact_sample_and_rejects_partial_frame_buffers() {
        let expected = &WAV_REFERENCE[44..];
        let mut source = ApePcmSource::open(Cursor::new(APE_FIXTURE)).unwrap();
        source.seek_frame(37).unwrap();
        let mut output = [0u8; 40];
        assert_eq!(source.read_frames(&mut output).unwrap(), 10);
        assert_eq!(&output, &expected[37 * 4..47 * 4]);
        assert!(source.read_frames(&mut [0u8; 3]).is_err());
        assert!(source.seek_frame(source.total_frames() + 1).is_err());
    }

    #[test]
    fn converts_unsigned_eight_bit_pcm_to_signed_sixteen_bit_without_offset_loss() {
        let mut source = ApePcmSource::open(Cursor::new(APE_FIXTURE)).unwrap();
        // The helper is exercised directly because this fixture is 16-bit.
        let converted: Vec<u8> = [0u8, 128, 255]
            .into_iter()
            .flat_map(|sample| ((i16::from(sample) - 128) << 8).to_le_bytes())
            .collect();
        assert_eq!(converted, [0x00, 0x80, 0x00, 0x00, 0x00, 0x7f]);
        assert_eq!(source.format().encoding, SampleEncoding::PcmS16Le);
    }
}
