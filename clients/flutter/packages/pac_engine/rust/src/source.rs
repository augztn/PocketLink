//! Pull-based PCM source contract for decoded or container-backed audio.
//!
//! Readers fill caller-owned, frame-aligned buffers. Implementations must not
//! allocate in read_frames; source I/O and decoding must stay off the render
//! callback and feed a bounded native queue.

use crate::{PcmFormat, PcmFormatError};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmSourceError {
    InvalidDestination(PcmFormatError),
    SeekOutOfRange { requested_frame: u64, total_frames: u64 },
    OffsetOverflow,
}

impl std::fmt::Display for PcmSourceError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidDestination(error) => write!(f, "invalid PCM destination: {error}"),
            Self::SeekOutOfRange { requested_frame, total_frames } => write!(
                f,
                "PCM seek frame {requested_frame} exceeds source length {total_frames}"
            ),
            Self::OffsetOverflow => write!(f, "PCM source byte offset overflow"),
        }
    }
}

impl std::error::Error for PcmSourceError {}

/// Synchronous, pull-based decoded PCM source. read_frames returns the
/// number of complete frames written into the caller's destination, or zero
/// at end-of-stream. Source implementations must not block a real-time render
/// callback; PAC's scheduler is responsible for reading ahead into a ring.
pub trait PcmSource {
    fn format(&self) -> PcmFormat;
    fn total_frames(&self) -> u64;
    fn position_frames(&self) -> u64;
    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError>;
    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError>;
}
