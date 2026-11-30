//! Pull-based PCM source contract for decoded or container-backed audio.
//!
//! Readers fill caller-owned, frame-aligned buffers on a producer worker.
//! Implementations must never run from the render callback and must bound
//! packet/scratch memory; decoder libraries may perform packet-level work on
//! the worker before publishing PCM into PAC's bounded native queue.

use crate::{PcmFormat, PcmFormatError};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmSourceError {
    InvalidDestination(PcmFormatError),
    SeekOutOfRange {
        requested_frame: u64,
        total_frames: u64,
    },
    OffsetOverflow,
    Io(String),
    Decode(String),
}

impl std::fmt::Display for PcmSourceError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidDestination(error) => write!(f, "invalid PCM destination: {error}"),
            Self::SeekOutOfRange {
                requested_frame,
                total_frames,
            } => write!(
                f,
                "PCM seek frame {requested_frame} exceeds source length {total_frames}"
            ),
            Self::OffsetOverflow => write!(f, "PCM source byte offset overflow"),
            Self::Io(error) => write!(f, "PCM source I/O failed: {error}"),
            Self::Decode(error) => write!(f, "PCM decoding failed: {error}"),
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
    /// False when the container cannot provide an exact frame count.
    fn has_known_duration(&self) -> bool {
        true
    }
    fn position_frames(&self) -> u64;
    fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError>;
    fn read_frames(&mut self, destination: &mut [u8]) -> Result<usize, PcmSourceError>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PcmPumpOutcome {
    Produced { frames: usize },
    EndOfStream,
    Backpressure,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmPumpError {
    FormatMismatch,
    InvalidScratchBuffer,
    Cancelled,
    InvalidSourceRead {
        requested_frames: usize,
        actual_frames: usize,
    },
    OffsetOverflow,
    Source(PcmSourceError),
    Queue(crate::PcmQueueError),
}

impl std::fmt::Display for PcmPumpError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::FormatMismatch => write!(f, "PCM source format does not match PAC queue format"),
            Self::InvalidScratchBuffer => write!(f, "PCM pump scratch buffer is smaller than one frame"),
            Self::Cancelled => write!(f, "PCM source pump was cancelled"),
            Self::InvalidSourceRead { requested_frames, actual_frames } => write!(
                f,
                "PCM source returned {actual_frames} frames after being asked for {requested_frames}"
            ),
            Self::OffsetOverflow => write!(f, "PCM pump byte count overflow"),
            Self::Source(error) => write!(f, "PCM source read failed: {error}"),
            Self::Queue(error) => write!(f, "PCM queue write failed: {error}"),
        }
    }
}

impl std::error::Error for PcmPumpError {}

/// Move one bounded block from a PCM source into the native SPSC queue.
///
/// This function is intended for a dedicated producer worker, never an audio
/// callback. It reads only as many complete frames as both the caller-owned
/// scratch buffer and current queue capacity can hold. Backpressure is
/// detected before reading, so a full queue does not consume source frames.
/// Cloneable cancellation signal shared by the playback owner and its
/// producer worker. Cancellation is checked before source I/O and again
/// before publishing PCM into the queue.
#[derive(Clone, Default)]
pub struct PcmCancellation {
    cancelled: Arc<AtomicBool>,
}

impl PcmCancellation {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }
}

/// Move one bounded block from a PCM source into the native SPSC queue.
/// The cancellation-aware form is preferred for track/session producer workers.
pub fn pump_source_once<S: PcmSource>(
    source: &mut S,
    producer: &mut crate::PcmRingProducer,
    session_id: crate::SessionId,
    scratch: &mut [u8],
) -> Result<PcmPumpOutcome, PcmPumpError> {
    pump_source_once_cancellable(
        source,
        producer,
        session_id,
        scratch,
        &PcmCancellation::new(),
    )
}

pub fn pump_source_once_cancellable<S: PcmSource>(
    source: &mut S,
    producer: &mut crate::PcmRingProducer,
    session_id: crate::SessionId,
    scratch: &mut [u8],
    cancellation: &PcmCancellation,
) -> Result<PcmPumpOutcome, PcmPumpError> {
    if cancellation.is_cancelled() {
        return Err(PcmPumpError::Cancelled);
    }
    if producer.session_id() != session_id {
        return Err(PcmPumpError::Queue(crate::PcmQueueError::StaleSession));
    }
    if source.format() != producer.format() {
        return Err(PcmPumpError::FormatMismatch);
    }

    let frame_bytes = source
        .format()
        .bytes_per_frame()
        .map_err(|_| PcmPumpError::OffsetOverflow)?;
    let available_bytes = scratch.len().min(producer.available_bytes());
    let aligned_bytes = available_bytes - (available_bytes % frame_bytes);
    if aligned_bytes == 0 {
        if scratch.len() < frame_bytes {
            return Err(PcmPumpError::InvalidScratchBuffer);
        }
        return Ok(PcmPumpOutcome::Backpressure);
    }

    let requested_frames = aligned_bytes / frame_bytes;
    let actual_frames = source
        .read_frames(&mut scratch[..aligned_bytes])
        .map_err(PcmPumpError::Source)?;
    if actual_frames > requested_frames {
        return Err(PcmPumpError::InvalidSourceRead {
            requested_frames,
            actual_frames,
        });
    }
    if cancellation.is_cancelled() {
        return Err(PcmPumpError::Cancelled);
    }
    if actual_frames == 0 {
        return Ok(PcmPumpOutcome::EndOfStream);
    }

    let bytes_read = actual_frames
        .checked_mul(frame_bytes)
        .ok_or(PcmPumpError::OffsetOverflow)?;
    producer
        .push(session_id, &scratch[..bytes_read])
        .map_err(PcmPumpError::Queue)?;
    Ok(PcmPumpOutcome::Produced {
        frames: actual_frames,
    })
}
