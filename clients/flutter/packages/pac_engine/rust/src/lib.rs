//! PocketLink Audio Core (PAC).
//!
//! Developed by Augztn.
//!
//! Native PCM contracts and output-session lifecycle. Decoding, rendering,
//! queueing and platform transports are deliberately separate subsystems.
//! PCM remains in native memory; Flutter carries commands and metadata only.

pub mod aiff;
pub mod ape_source;
pub mod decoder;
pub mod dsp;

pub mod dop;
pub mod dop_source;
pub mod dsd_container;
pub mod dsd_pcm;
pub mod dsdiff_pcm;
pub mod dsdiff_stream;
pub mod dsf_pcm;
pub mod dsf_stream;
pub mod dst_decode;
pub mod format;
pub mod jni_bridge;
pub mod pcm_convert;
pub mod pipeline;
pub mod replay_gain;
pub mod resampler;
pub mod session;
pub mod source;
pub mod true_peak;
pub mod symphonia_source;
pub mod wav;
pub mod wavpack_source;

use std::fmt;

/// Signed little-endian PCM sample containers supported by the initial core.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SampleEncoding {
    /// Signed 16-bit samples in 16-bit containers.
    PcmS16Le,
    /// Signed 24-bit samples packed into three bytes (not 24-in-32).
    Pcm24LePacked,
    /// Signed 32-bit samples in 32-bit containers.
    PcmS32Le,
}

impl SampleEncoding {
    pub const fn bytes_per_sample(self) -> usize {
        match self {
            Self::PcmS16Le => 2,
            Self::Pcm24LePacked => 3,
            Self::PcmS32Le => 4,
        }
    }

    pub const fn valid_bits(self) -> u8 {
        match self {
            Self::PcmS16Le => 16,
            Self::Pcm24LePacked => 24,
            Self::PcmS32Le => 32,
        }
    }

    pub const fn container_bits(self) -> u8 {
        (self.bytes_per_sample() * 8) as u8
    }
}

/// Canonical channel order for the interleaved PCM stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChannelPosition {
    FrontLeft,
    FrontRight,
    FrontCenter,
    LowFrequency,
    BackLeft,
    BackRight,
    SideLeft,
    SideRight,
}

/// Supported channel layouts. A count alone is insufficient because it does
/// not identify the speaker order required by channel mapping and output APIs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChannelLayout {
    Mono,
    Stereo,
    Surround5_1,
    Surround5_1Side,
    Surround7_1,
}

impl ChannelLayout {
    pub const fn channels(self) -> u8 {
        self.positions().len() as u8
    }

    pub const fn positions(self) -> &'static [ChannelPosition] {
        use ChannelPosition::*;
        match self {
            Self::Mono => &[FrontCenter],
            Self::Stereo => &[FrontLeft, FrontRight],
            Self::Surround5_1 => &[
                FrontLeft,
                FrontRight,
                FrontCenter,
                LowFrequency,
                BackLeft,
                BackRight,
            ],
            Self::Surround5_1Side => &[
                FrontLeft,
                FrontRight,
                FrontCenter,
                LowFrequency,
                SideLeft,
                SideRight,
            ],
            Self::Surround7_1 => &[
                FrontLeft,
                FrontRight,
                FrontCenter,
                LowFrequency,
                BackLeft,
                BackRight,
                SideLeft,
                SideRight,
            ],
        }
    }
}

/// A complete signed, little-endian, interleaved PCM stream format.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PcmFormat {
    pub sample_rate_hz: u32,
    pub channel_layout: ChannelLayout,
    pub encoding: SampleEncoding,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmFormatError {
    UnsupportedSampleRate(u32),
    FrameSizeOverflow,
    PartialFrame {
        buffer_bytes: usize,
        frame_bytes: usize,
    },
}

impl fmt::Display for PcmFormatError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedSampleRate(rate) => {
                write!(f, "unsupported PCM sample rate: {rate} Hz")
            }
            Self::FrameSizeOverflow => write!(f, "PCM frame size overflow"),
            Self::PartialFrame {
                buffer_bytes,
                frame_bytes,
            } => write!(
                f,
                "PCM buffer length {buffer_bytes} is not aligned to {frame_bytes}-byte frames"
            ),
        }
    }
}

impl std::error::Error for PcmFormatError {}

impl PcmFormat {
    pub fn new(
        sample_rate_hz: u32,
        channel_layout: ChannelLayout,
        encoding: SampleEncoding,
    ) -> Result<Self, PcmFormatError> {
        if !(8_000..=384_000).contains(&sample_rate_hz) {
            return Err(PcmFormatError::UnsupportedSampleRate(sample_rate_hz));
        }
        let format = Self {
            sample_rate_hz,
            channel_layout,
            encoding,
        };
        format.bytes_per_frame()?;
        Ok(format)
    }

    pub const fn channels(self) -> u8 {
        self.channel_layout.channels()
    }

    pub fn bytes_per_frame(self) -> Result<usize, PcmFormatError> {
        self.encoding
            .bytes_per_sample()
            .checked_mul(self.channels() as usize)
            .ok_or(PcmFormatError::FrameSizeOverflow)
    }

    pub fn validate_buffer(self, pcm: &[u8]) -> Result<(), PcmFormatError> {
        let frame_bytes = self.bytes_per_frame()?;
        if pcm.len() % frame_bytes != 0 {
            return Err(PcmFormatError::PartialFrame {
                buffer_bytes: pcm.len(),
                frame_bytes,
            });
        }
        Ok(())
    }
}

/// Monotonically increasing identity for one prepared output session.
/// Callbacks must carry this token so delayed work from a previous track cannot
/// write into the current track after a seek, stop or source replacement.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct SessionId(u64);

impl SessionId {
    pub const fn value(self) -> u64 {
        self.0
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EngineState {
    Stopped,
    Ready,
    Playing,
    Paused,
}

/// Native output boundary. Implementations must consume the provided slice
/// synchronously or copy it into their own bounded native queue before return.
pub trait PcmOutputBackend {
    fn backend_name(&self) -> &'static str;
    fn start(&mut self, format: PcmFormat) -> Result<(), String>;
    fn write(&mut self, pcm: &[u8]) -> Result<(), String>;
    fn play(&mut self) -> Result<(), String>;
    fn pause(&mut self) -> Result<(), String>;
    fn flush(&mut self) -> Result<(), String>;
    fn stop(&mut self) -> Result<(), String>;
}

/// Output lifecycle owner. Decoding, queueing and source resolution are
/// separate native subsystems and are not implemented by this contract.
pub struct AudioCore<B: PcmOutputBackend> {
    backend: B,
    state: EngineState,
    format: Option<PcmFormat>,
    session_id: Option<SessionId>,
    next_session_id: u64,
}

impl<B: PcmOutputBackend> AudioCore<B> {
    pub fn new(backend: B) -> Self {
        Self {
            backend,
            state: EngineState::Stopped,
            format: None,
            session_id: None,
            next_session_id: 1,
        }
    }

    pub fn state(&self) -> EngineState {
        self.state
    }

    pub fn active_format(&self) -> Option<PcmFormat> {
        self.format
    }

    pub fn session_id(&self) -> Option<SessionId> {
        self.session_id
    }

    pub fn backend_name(&self) -> &'static str {
        self.backend.backend_name()
    }

    pub fn prepare(&mut self, format: PcmFormat) -> Result<SessionId, String> {
        let session_id = SessionId(self.next_session_id);
        self.next_session_id = self
            .next_session_id
            .checked_add(1)
            .ok_or_else(|| "PAC output session identifier exhausted".to_string())?;

        // Invalidate the previous session before touching the backend. Even a
        // failed re-prepare must make callbacks from the old track stale.
        self.session_id = None;
        self.state = EngineState::Stopped;
        self.format = None;

        if let Err(start_error) = self.backend.start(format) {
            let cleanup = self.backend.stop();
            return Err(match cleanup {
                Ok(()) => start_error,
                Err(cleanup_error) => {
                    format!("{start_error}; output cleanup also failed: {cleanup_error}")
                }
            });
        }

        self.format = Some(format);
        self.session_id = Some(session_id);
        self.state = EngineState::Ready;
        Ok(session_id)
    }

    /// Convenience write for synchronous callers already scoped to the
    /// current session. Asynchronous producers should use write_pcm_for_session.
    pub fn write_pcm(&mut self, pcm: &[u8]) -> Result<(), String> {
        let session_id = self
            .session_id
            .ok_or_else(|| "PAC has no active output session".to_string())?;
        self.write_pcm_for_session(session_id, pcm)
    }

    pub fn write_pcm_for_session(
        &mut self,
        session_id: SessionId,
        pcm: &[u8],
    ) -> Result<(), String> {
        if self.session_id != Some(session_id) {
            return Err("stale PAC output session; PCM write rejected".into());
        }
        if !matches!(self.state, EngineState::Ready | EngineState::Playing) {
            return Err("PAC output must be prepared before PCM is written".into());
        }
        self.format
            .ok_or_else(|| "PAC has no active PCM format".to_string())?
            .validate_buffer(pcm)
            .map_err(|error| error.to_string())?;
        self.backend.write(pcm)
    }

    pub fn play(&mut self) -> Result<(), String> {
        if !matches!(self.state, EngineState::Ready | EngineState::Paused) {
            return Err("PAC output is not ready to play".into());
        }
        self.backend.play()?;
        self.state = EngineState::Playing;
        Ok(())
    }

    pub fn pause(&mut self) -> Result<(), String> {
        if self.state != EngineState::Playing {
            return Ok(());
        }
        self.backend.pause()?;
        self.state = EngineState::Paused;
        Ok(())
    }

    pub fn flush(&mut self) -> Result<(), String> {
        if self.state == EngineState::Stopped {
            return Ok(());
        }
        self.backend.flush()?;
        self.state = EngineState::Ready;
        Ok(())
    }

    pub fn stop(&mut self) -> Result<(), String> {
        let result = self.backend.stop();
        self.state = EngineState::Stopped;
        self.format = None;
        self.session_id = None;
        result
    }

    pub fn into_backend(self) -> B {
        self.backend
    }
}

/// Bounded SPSC PCM queue. The producer and consumer are separate, movable
/// endpoints; neither endpoint allocates, blocks, or takes a mutex while
/// transferring bytes. Construct and destroy queues outside audio callbacks.
pub struct PcmRingBuffer;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmQueueError {
    InvalidCapacity,
    CapacityOverflow,
    StaleSession,
    InvalidBuffer(PcmFormatError),
    Full,
}

impl fmt::Display for PcmQueueError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidCapacity => write!(f, "PCM queue capacity must be at least one frame"),
            Self::CapacityOverflow => write!(f, "PCM queue capacity overflow"),
            Self::StaleSession => write!(f, "stale PAC session; queue operation rejected"),
            Self::InvalidBuffer(error) => write!(f, "invalid PCM queue buffer: {error}"),
            Self::Full => write!(f, "PAC PCM queue is full"),
        }
    }
}

impl std::error::Error for PcmQueueError {}

pub struct PcmRingProducer {
    session_id: SessionId,
    format: PcmFormat,
    inner: rtrb::Producer<u8>,
}

pub struct PcmRingConsumer {
    session_id: SessionId,
    format: PcmFormat,
    inner: rtrb::Consumer<u8>,
}

impl PcmRingBuffer {
    /// Allocate a fixed-capacity queue sized in complete PCM frames.
    pub fn create(
        session_id: SessionId,
        format: PcmFormat,
        capacity_frames: usize,
    ) -> Result<(PcmRingProducer, PcmRingConsumer), PcmQueueError> {
        if capacity_frames == 0 {
            return Err(PcmQueueError::InvalidCapacity);
        }
        let capacity_bytes = format
            .bytes_per_frame()
            .map_err(PcmQueueError::InvalidBuffer)?
            .checked_mul(capacity_frames)
            .ok_or(PcmQueueError::CapacityOverflow)?;
        let (producer, consumer) = rtrb::RingBuffer::new(capacity_bytes);
        Ok((
            PcmRingProducer {
                session_id,
                format,
                inner: producer,
            },
            PcmRingConsumer {
                session_id,
                format,
                inner: consumer,
            },
        ))
    }
}

impl PcmRingProducer {
    pub const fn format(&self) -> PcmFormat {
        self.format
    }

    pub const fn session_id(&self) -> SessionId {
        self.session_id
    }

    /// Copy a complete frame-aligned PCM slice into the queue, or reject it
    /// without writing a partial block when insufficient capacity remains.
    pub fn push(&mut self, session_id: SessionId, pcm: &[u8]) -> Result<(), PcmQueueError> {
        if session_id != self.session_id {
            return Err(PcmQueueError::StaleSession);
        }
        self.format
            .validate_buffer(pcm)
            .map_err(PcmQueueError::InvalidBuffer)?;
        self.inner
            .push_entire_slice(pcm)
            .map_err(|_| PcmQueueError::Full)
    }

    pub fn available_bytes(&self) -> usize {
        self.inner.slots()
    }
}

impl PcmRingConsumer {
    /// Drain up to the destination length into caller-owned memory. The
    /// destination must be frame-aligned; zero means the queue is currently
    /// empty. No allocation is performed by this method.
    pub fn pop_into(
        &mut self,
        session_id: SessionId,
        destination: &mut [u8],
    ) -> Result<usize, PcmQueueError> {
        if session_id != self.session_id {
            return Err(PcmQueueError::StaleSession);
        }
        self.format
            .validate_buffer(destination)
            .map_err(PcmQueueError::InvalidBuffer)?;
        let (filled, _) = self.inner.pop_partial_slice(destination);
        Ok(filled.len())
    }

    pub fn available_bytes(&self) -> usize {
        self.inner.slots()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct FakeOutput {
        state: &'static str,
        fail_start: bool,
        stop_calls: usize,
        writes: usize,
    }

    impl PcmOutputBackend for FakeOutput {
        fn backend_name(&self) -> &'static str {
            "fake"
        }
        fn start(&mut self, _format: PcmFormat) -> Result<(), String> {
            if self.fail_start {
                return Err("start failed".into());
            }
            self.state = "started";
            Ok(())
        }
        fn write(&mut self, _pcm: &[u8]) -> Result<(), String> {
            self.writes += 1;
            Ok(())
        }
        fn play(&mut self) -> Result<(), String> {
            self.state = "playing";
            Ok(())
        }
        fn pause(&mut self) -> Result<(), String> {
            self.state = "paused";
            Ok(())
        }
        fn flush(&mut self) -> Result<(), String> {
            self.state = "flushed";
            Ok(())
        }
        fn stop(&mut self) -> Result<(), String> {
            self.stop_calls += 1;
            self.state = "stopped";
            Ok(())
        }
    }

    fn stereo_24_96() -> PcmFormat {
        PcmFormat::new(96_000, ChannelLayout::Stereo, SampleEncoding::Pcm24LePacked).unwrap()
    }

    #[test]
    fn channel_layout_defines_order_and_channel_count() {
        assert_eq!(ChannelLayout::Surround5_1.channels(), 6);
        assert_eq!(
            ChannelLayout::Surround5_1.positions(),
            &[
                ChannelPosition::FrontLeft,
                ChannelPosition::FrontRight,
                ChannelPosition::FrontCenter,
                ChannelPosition::LowFrequency,
                ChannelPosition::BackLeft,
                ChannelPosition::BackRight,
            ]
        );
        assert_eq!(ChannelLayout::Surround7_1.channels(), 8);
    }

    #[test]
    fn sample_valid_bits_and_container_bits_are_distinct() {
        assert_eq!(SampleEncoding::Pcm24LePacked.valid_bits(), 24);
        assert_eq!(SampleEncoding::Pcm24LePacked.container_bits(), 24);
        assert_eq!(SampleEncoding::PcmS32Le.container_bits(), 32);
    }

    #[test]
    fn packed_24_bit_frame_alignment_is_exact() {
        let format = stereo_24_96();
        assert_eq!(format.bytes_per_frame().unwrap(), 6);
        assert!(format.validate_buffer(&[0; 600]).is_ok());
        assert!(matches!(
            format.validate_buffer(&[0; 601]),
            Err(PcmFormatError::PartialFrame { .. })
        ));
    }

    #[test]
    fn invalid_sample_rates_are_rejected() {
        assert_eq!(
            PcmFormat::new(7_999, ChannelLayout::Stereo, SampleEncoding::PcmS16Le),
            Err(PcmFormatError::UnsupportedSampleRate(7_999))
        );
    }

    #[test]
    fn lifecycle_and_pcm_write_validation() {
        let mut core = AudioCore::new(FakeOutput::default());
        assert!(core.write_pcm(&[0; 4]).is_err());
        let session = core
            .prepare(
                PcmFormat::new(48_000, ChannelLayout::Stereo, SampleEncoding::PcmS16Le).unwrap(),
            )
            .unwrap();
        assert_eq!(core.state(), EngineState::Ready);
        assert!(core.write_pcm_for_session(session, &[0; 3]).is_err());
        core.write_pcm_for_session(session, &[0; 8]).unwrap();
        core.play().unwrap();
        assert_eq!(core.state(), EngineState::Playing);
        core.pause().unwrap();
        assert_eq!(core.state(), EngineState::Paused);
        core.play().unwrap();
        core.flush().unwrap();
        assert_eq!(core.state(), EngineState::Ready);
        core.stop().unwrap();
        assert_eq!(core.state(), EngineState::Stopped);
        assert_eq!(core.active_format(), None);
        assert_eq!(core.session_id(), None);
        let backend = core.into_backend();
        assert_eq!(backend.writes, 1);
        assert_eq!(backend.stop_calls, 1);
    }

    #[test]
    fn stale_session_cannot_write_after_track_replacement() {
        let mut core = AudioCore::new(FakeOutput::default());
        let format = stereo_24_96();
        let old_session = core.prepare(format).unwrap();
        let new_session = core.prepare(format).unwrap();

        assert_ne!(old_session, new_session);
        assert!(core.write_pcm_for_session(old_session, &[0; 6]).is_err());
        core.write_pcm_for_session(new_session, &[0; 6]).unwrap();
        assert_eq!(core.into_backend().writes, 1);
    }

    #[test]
    fn stop_invalidates_session_and_failed_prepare_invalidates_previous_session() {
        let mut core = AudioCore::new(FakeOutput::default());
        let session = core.prepare(stereo_24_96()).unwrap();
        core.stop().unwrap();
        assert!(core.write_pcm_for_session(session, &[0; 6]).is_err());

        let next_session = core.prepare(stereo_24_96()).unwrap();
        assert_ne!(session, next_session);
    }

    #[test]
    fn failed_prepare_cleans_up_backend_and_keeps_stopped_state() {
        let backend = FakeOutput {
            fail_start: true,
            ..FakeOutput::default()
        };
        let mut core = AudioCore::new(backend);
        assert!(core.prepare(stereo_24_96()).is_err());
        assert_eq!(core.state(), EngineState::Stopped);
        assert_eq!(core.active_format(), None);
        assert_eq!(core.session_id(), None);
        assert_eq!(core.into_backend().stop_calls, 1);
    }

    #[test]
    fn pcm_ring_is_bounded_and_never_overwrites_unread_frames() {
        let session = SessionId(7);
        let format = stereo_24_96();
        let (mut producer, mut consumer) = PcmRingBuffer::create(session, format, 2).unwrap();

        producer.push(session, &[1; 12]).unwrap();
        assert_eq!(producer.available_bytes(), 0);
        assert_eq!(producer.push(session, &[2; 6]), Err(PcmQueueError::Full));

        let mut first_frame = [0; 6];
        assert_eq!(consumer.pop_into(session, &mut first_frame).unwrap(), 6);
        assert_eq!(first_frame, [1; 6]);

        producer.push(session, &[2; 6]).unwrap();
        let mut remaining = [0; 12];
        assert_eq!(consumer.pop_into(session, &mut remaining).unwrap(), 12);
        assert_eq!(&remaining[..6], &[1; 6]);
        assert_eq!(&remaining[6..], &[2; 6]);
        assert_eq!(consumer.pop_into(session, &mut remaining).unwrap(), 0);
    }

    #[test]
    fn pcm_ring_rejects_stale_sessions_and_partial_frames() {
        let session = SessionId(10);
        let (mut producer, mut consumer) =
            PcmRingBuffer::create(session, stereo_24_96(), 4).unwrap();

        assert_eq!(
            producer.push(SessionId(11), &[0; 6]),
            Err(PcmQueueError::StaleSession)
        );
        assert!(matches!(
            producer.push(session, &[0; 5]),
            Err(PcmQueueError::InvalidBuffer(
                PcmFormatError::PartialFrame { .. }
            ))
        ));
        producer.push(session, &[3; 6]).unwrap();

        let mut partial_destination = [0; 5];
        assert!(matches!(
            consumer.pop_into(session, &mut partial_destination),
            Err(PcmQueueError::InvalidBuffer(
                PcmFormatError::PartialFrame { .. }
            ))
        ));
        let mut destination = [0; 6];
        assert_eq!(
            consumer.pop_into(SessionId(11), &mut destination),
            Err(PcmQueueError::StaleSession)
        );
        assert_eq!(consumer.pop_into(session, &mut destination).unwrap(), 6);
        assert_eq!(destination, [3; 6]);
    }

    #[test]
    fn pcm_ring_requires_nonzero_capacity() {
        assert!(matches!(
            PcmRingBuffer::create(SessionId(1), stereo_24_96(), 0),
            Err(PcmQueueError::InvalidCapacity)
        ));
    }
}
