//! Native processing-session worker and epoch guard for PAC.
use crate::pipeline::{PcmPipelineError, PcmProcessingPipeline};
use crate::source::{PcmCancellation, PcmSource, PcmSourceError};
use crate::{PcmQueueError, PcmRingProducer, SessionId};
use std::sync::{
    atomic::{AtomicU64, Ordering},
    Arc,
};

#[derive(Clone)]
pub struct PcmSessionEpoch {
    active: Arc<AtomicU64>,
}
impl PcmSessionEpoch {
    pub fn new(id: SessionId) -> Self {
        Self {
            active: Arc::new(AtomicU64::new(id.value())),
        }
    }
    pub fn activate(&self, id: SessionId) {
        self.active.store(id.value(), Ordering::Release);
    }
    pub fn invalidate(&self) {
        self.active.store(0, Ordering::Release);
    }
    pub fn is_current(&self, id: SessionId) -> bool {
        self.active.load(Ordering::Acquire) == id.value()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PcmWorkerOutcome {
    Produced {
        input_frames: usize,
        output_frames: usize,
    },
    Backpressure,
    Finished,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PcmWorkerError {
    StaleSession,
    Cancelled,
    FormatMismatch,
    InvalidSourceRead {
        requested_frames: usize,
        actual_frames: usize,
    },
    SizeOverflow,
    QueueCapacityTooSmall {
        required_bytes: usize,
        actual_bytes: usize,
    },
    Source(PcmSourceError),
    Pipeline(PcmPipelineError),
    Queue(PcmQueueError),
}
impl std::fmt::Display for PcmWorkerError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::StaleSession => write!(f, "stale PAC session"),
            Self::Cancelled => write!(f, "PAC processing worker cancelled"),
            Self::FormatMismatch => write!(f, "source, pipeline and queue formats do not match"),
            Self::InvalidSourceRead { requested_frames, actual_frames } => write!(f, "source returned {actual_frames} frames after {requested_frames} requested"),
            Self::SizeOverflow => write!(f, "PAC worker buffer size overflow"),
            Self::QueueCapacityTooSmall { required_bytes, actual_bytes } => write!(f, "PAC output queue needs at least {required_bytes} bytes for bounded progress and FIR drain; has {actual_bytes}"),
            Self::Source(e) => write!(f, "PAC source failed: {e}"),
            Self::Pipeline(e) => write!(f, "PAC processing failed: {e}"),
            Self::Queue(e) => write!(f, "PAC queue failed: {e}"),
        }
    }
}
impl std::error::Error for PcmWorkerError {}
impl From<PcmSourceError> for PcmWorkerError {
    fn from(e: PcmSourceError) -> Self {
        Self::Source(e)
    }
}
impl From<PcmPipelineError> for PcmWorkerError {
    fn from(e: PcmPipelineError) -> Self {
        Self::Pipeline(e)
    }
}
impl From<PcmQueueError> for PcmWorkerError {
    fn from(e: PcmQueueError) -> Self {
        Self::Queue(e)
    }
}

/// One source/pipeline/queue owner. Call process_once on a dedicated producer
/// worker, never from the real-time render callback.
pub struct PcmProcessingWorker<S: PcmSource> {
    source: S,
    pipeline: PcmProcessingPipeline,
    producer: PcmRingProducer,
    session_id: SessionId,
    epoch: PcmSessionEpoch,
    cancellation: PcmCancellation,
    input: Vec<u8>,
    output: Vec<u8>,
    max_frames: usize,
    source_eof: bool,
    finished: bool,
}
impl<S: PcmSource> PcmProcessingWorker<S> {
    pub fn new(
        source: S,
        pipeline: PcmProcessingPipeline,
        producer: PcmRingProducer,
        session_id: SessionId,
        epoch: PcmSessionEpoch,
        cancellation: PcmCancellation,
    ) -> Result<Self, PcmWorkerError> {
        if !epoch.is_current(session_id) {
            return Err(PcmWorkerError::StaleSession);
        }
        if cancellation.is_cancelled() {
            return Err(PcmWorkerError::Cancelled);
        }
        if producer.session_id() != session_id
            || source.format() != pipeline.plan().source_format
            || producer.format() != pipeline.plan().output_format
        {
            return Err(PcmWorkerError::FormatMismatch);
        }
        let in_frame = source
            .format()
            .bytes_per_frame()
            .map_err(|_| PcmWorkerError::SizeOverflow)?;
        let capacity = producer.available_bytes();
        let final_drain_capacity = pipeline.max_output_capacity_bytes(0)?;
        if final_drain_capacity > capacity {
            return Err(PcmWorkerError::QueueCapacityTooSmall {
                required_bytes: final_drain_capacity,
                actual_bytes: capacity,
            });
        }
        let mut low = 0usize;
        let mut high = pipeline.max_input_frames();
        while low < high {
            let mid = low + (high - low).div_ceil(2);
            let bytes = mid
                .checked_mul(in_frame)
                .ok_or(PcmWorkerError::SizeOverflow)?;
            if pipeline.max_output_capacity_bytes(bytes)? <= capacity {
                low = mid;
            } else {
                high = mid - 1;
            }
        }
        if low == 0 {
            let required = pipeline.max_output_capacity_bytes(in_frame)?;
            return Err(PcmWorkerError::QueueCapacityTooSmall {
                required_bytes: required,
                actual_bytes: capacity,
            });
        }
        let max_frames = low;
        let input_bytes = max_frames
            .checked_mul(in_frame)
            .ok_or(PcmWorkerError::SizeOverflow)?;
        let output_bytes = pipeline
            .max_output_capacity_bytes(input_bytes)?
            .max(pipeline.max_output_capacity_bytes(0)?);
        Ok(Self {
            source,
            pipeline,
            producer,
            session_id,
            epoch,
            cancellation,
            input: vec![0; input_bytes],
            output: vec![0; output_bytes],
            max_frames,
            source_eof: false,
            finished: false,
        })
    }
    pub const fn max_chunk_frames(&self) -> usize {
        self.max_frames
    }
    pub const fn is_finished(&self) -> bool {
        self.finished
    }
    fn check_live(&self) -> Result<(), PcmWorkerError> {
        if self.cancellation.is_cancelled() {
            return Err(PcmWorkerError::Cancelled);
        }
        if !self.epoch.is_current(self.session_id) {
            return Err(PcmWorkerError::StaleSession);
        }
        Ok(())
    }
    pub fn process_once(&mut self) -> Result<PcmWorkerOutcome, PcmWorkerError> {
        self.check_live()?;
        if self.finished {
            return Ok(PcmWorkerOutcome::Finished);
        }
        if self.source_eof
            || (self.source.has_known_duration()
                && self.source.position_frames() >= self.source.total_frames())
        {
            self.source_eof = true;
            if self.producer.available_bytes() < self.pipeline.required_output_capacity(0)? {
                return Ok(PcmWorkerOutcome::Backpressure);
            }
            let result = self.pipeline.process(&[], &mut self.output, true)?;
            self.check_live()?;
            if result.produced_output_bytes > 0 {
                self.producer.push(
                    self.session_id,
                    &self.output[..result.produced_output_bytes],
                )?;
            }
            self.finished = result.finished;
            return Ok(if self.finished {
                PcmWorkerOutcome::Finished
            } else {
                PcmWorkerOutcome::Produced {
                    input_frames: 0,
                    output_frames: result.produced_output_frames,
                }
            });
        }
        let frame_bytes = self
            .source
            .format()
            .bytes_per_frame()
            .map_err(|_| PcmWorkerError::SizeOverflow)?;
        let available = self.producer.available_bytes();
        let mut low = 0usize;
        let mut high = self.max_frames;
        while low < high {
            let mid = low + (high - low).div_ceil(2);
            let bytes = mid
                .checked_mul(frame_bytes)
                .ok_or(PcmWorkerError::SizeOverflow)?;
            if self.pipeline.max_output_capacity_bytes(bytes)? <= available {
                low = mid;
            } else {
                high = mid - 1;
            }
        }
        if low == 0 {
            return Ok(PcmWorkerOutcome::Backpressure);
        }
        let requested_bytes = low
            .checked_mul(frame_bytes)
            .ok_or(PcmWorkerError::SizeOverflow)?;
        let read_frames = self
            .source
            .read_frames(&mut self.input[..requested_bytes])?;
        if read_frames > low {
            return Err(PcmWorkerError::InvalidSourceRead {
                requested_frames: low,
                actual_frames: read_frames,
            });
        }
        self.check_live()?;
        if read_frames == 0 {
            self.source_eof = true;
            return self.process_once();
        }
        let input_bytes = read_frames
            .checked_mul(frame_bytes)
            .ok_or(PcmWorkerError::SizeOverflow)?;
        let final_chunk = self.source.has_known_duration()
            && self.source.position_frames() >= self.source.total_frames();
        let result =
            self.pipeline
                .process(&self.input[..input_bytes], &mut self.output, final_chunk)?;
        self.check_live()?;
        if result.produced_output_bytes > 0 {
            self.producer.push(
                self.session_id,
                &self.output[..result.produced_output_bytes],
            )?;
        }
        self.finished = result.finished;
        Ok(PcmWorkerOutcome::Produced {
            input_frames: result.consumed_input_frames,
            output_frames: result.produced_output_frames,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::{plan_output, FormatRequest, OutputCapabilities};
    use crate::{
        AudioCore, ChannelLayout, PcmFormat, PcmOutputBackend, PcmRingBuffer, SampleEncoding,
    };

    struct FakeOutput;
    impl PcmOutputBackend for FakeOutput {
        fn backend_name(&self) -> &'static str {
            "session-test"
        }
        fn start(&mut self, _: PcmFormat) -> Result<(), String> {
            Ok(())
        }
        fn write(&mut self, _: &[u8]) -> Result<(), String> {
            Ok(())
        }
        fn play(&mut self) -> Result<(), String> {
            Ok(())
        }
        fn pause(&mut self) -> Result<(), String> {
            Ok(())
        }
        fn flush(&mut self) -> Result<(), String> {
            Ok(())
        }
        fn stop(&mut self) -> Result<(), String> {
            Ok(())
        }
    }
    struct MemorySource {
        format: PcmFormat,
        bytes: Vec<u8>,
        pos: usize,
        reads: usize,
        known_duration: bool,
    }
    impl PcmSource for MemorySource {
        fn format(&self) -> PcmFormat {
            self.format
        }
        fn total_frames(&self) -> u64 {
            (self.bytes.len() / self.format.bytes_per_frame().unwrap()) as u64
        }
        fn has_known_duration(&self) -> bool {
            self.known_duration
        }
        fn position_frames(&self) -> u64 {
            self.pos as u64
        }
        fn seek_frame(&mut self, frame: u64) -> Result<(), PcmSourceError> {
            if frame > self.total_frames() {
                return Err(PcmSourceError::SeekOutOfRange {
                    requested_frame: frame,
                    total_frames: self.total_frames(),
                });
            }
            self.pos = frame as usize;
            Ok(())
        }
        fn read_frames(&mut self, dst: &mut [u8]) -> Result<usize, PcmSourceError> {
            self.reads += 1;
            let fb = self.format.bytes_per_frame().unwrap();
            let count =
                (dst.len() / fb).min((self.total_frames() as usize).saturating_sub(self.pos));
            let start = self.pos * fb;
            let end = start + count * fb;
            dst[..count * fb].copy_from_slice(&self.bytes[start..end]);
            self.pos += count;
            Ok(count)
        }
    }
    fn format(rate: u32) -> PcmFormat {
        PcmFormat::new(rate, ChannelLayout::Stereo, SampleEncoding::PcmS16Le).unwrap()
    }
    fn make_worker(
        input_format: PcmFormat,
        output_format: PcmFormat,
        bytes: Vec<u8>,
        queue_frames: usize,
        max_frames: usize,
    ) -> (
        PcmProcessingWorker<MemorySource>,
        crate::PcmRingConsumer,
        PcmSessionEpoch,
        SessionId,
    ) {
        let mut core = AudioCore::new(FakeOutput);
        let id = core.prepare(output_format).unwrap();
        let epoch = PcmSessionEpoch::new(id);
        let caps = OutputCapabilities::new(vec![output_format]).unwrap();
        let request = if input_format == output_format {
            FormatRequest::raw()
        } else {
            FormatRequest::adaptive()
        };
        let plan = plan_output(input_format, &caps, request).unwrap();
        let pipeline =
            PcmProcessingPipeline::new(plan, max_frames, crate::pcm_convert::PcmDither::None, 3)
                .unwrap();
        let (producer, consumer) = PcmRingBuffer::create(id, output_format, queue_frames).unwrap();
        let source = MemorySource {
            format: input_format,
            bytes,
            pos: 0,
            reads: 0,
            known_duration: true,
        };
        let worker = PcmProcessingWorker::new(
            source,
            pipeline,
            producer,
            id,
            epoch.clone(),
            PcmCancellation::new(),
        )
        .unwrap();
        (worker, consumer, epoch, id)
    }


    #[test]
    fn wav_decoder_feeds_the_raw_processing_worker_and_queue_byte_exactly() {
        let pcm = [
            0x34u8, 0x12, 0xcc, 0xed, // frame 0
            0x78, 0x56, 0x98, 0xba, // frame 1
            0x11, 0x22, 0x33, 0x44, // frame 2
        ];
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36u32 + pcm.len() as u32).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&48_000u32.to_le_bytes());
        wav.extend_from_slice(&192_000u32.to_le_bytes());
        wav.extend_from_slice(&4u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&(pcm.len() as u32).to_le_bytes());
        wav.extend_from_slice(&pcm);

        let source = crate::decoder::open_audio(&wav).unwrap();
        let fmt = source.format();
        assert_eq!(fmt, format(48_000));

        let mut core = AudioCore::new(FakeOutput);
        let id = core.prepare(fmt).unwrap();
        let epoch = PcmSessionEpoch::new(id);
        let plan = plan_output(
            fmt,
            &OutputCapabilities::new(vec![fmt]).unwrap(),
            FormatRequest::raw(),
        )
        .unwrap();
        let pipeline =
            PcmProcessingPipeline::new(plan, 2, crate::pcm_convert::PcmDither::None, 7).unwrap();
        let (producer, mut consumer) = PcmRingBuffer::create(id, fmt, 4).unwrap();
        let mut worker = PcmProcessingWorker::new(
            source,
            pipeline,
            producer,
            id,
            epoch,
            PcmCancellation::new(),
        )
        .unwrap();

        let mut received = Vec::new();
        loop {
            let outcome = worker.process_once().unwrap();
            let mut output = [0u8; 16];
            let read = consumer.pop_into(id, &mut output).unwrap();
            received.extend_from_slice(&output[..read]);
            if outcome == PcmWorkerOutcome::Finished {
                break;
            }
        }

        assert_eq!(received, pcm);
    }


    #[test]
    fn raw_worker_preserves_every_frame_and_backpressure_never_consumes_input() {
        let fmt = format(48_000);
        let bytes: Vec<u8> = (0..64).collect();
        let (mut worker, mut consumer, _, id) = make_worker(fmt, fmt, bytes.clone(), 2, 8);
        let mut received = Vec::new();
        loop {
            match worker.process_once().unwrap() {
                PcmWorkerOutcome::Finished => break,
                PcmWorkerOutcome::Backpressure => {
                    let mut out = [0u8; 16];
                    let n = consumer.pop_into(id, &mut out).unwrap();
                    received.extend_from_slice(&out[..n]);
                }
                PcmWorkerOutcome::Produced { .. } => {
                    let mut out = [0u8; 16];
                    let n = consumer.pop_into(id, &mut out).unwrap();
                    received.extend_from_slice(&out[..n]);
                }
            }
        }
        let mut out = [0u8; 16];
        let n = consumer.pop_into(id, &mut out).unwrap();
        received.extend_from_slice(&out[..n]);
        assert_eq!(received, bytes);
    }

    #[test]
    fn unknown_duration_source_is_read_until_eof_instead_of_treated_as_empty() {
        let fmt = format(48_000);
        let bytes: Vec<u8> = (0..32).collect();
        let mut core = AudioCore::new(FakeOutput);
        let id = core.prepare(fmt).unwrap();
        let epoch = PcmSessionEpoch::new(id);
        let caps = OutputCapabilities::new(vec![fmt]).unwrap();
        let plan = plan_output(fmt, &caps, FormatRequest::raw()).unwrap();
        let pipeline =
            PcmProcessingPipeline::new(plan, 8, crate::pcm_convert::PcmDither::None, 1).unwrap();
        let (producer, mut consumer) = PcmRingBuffer::create(id, fmt, 16).unwrap();
        let source = MemorySource {
            format: fmt,
            bytes: bytes.clone(),
            pos: 0,
            reads: 0,
            known_duration: false,
        };
        let mut worker = PcmProcessingWorker::new(
            source,
            pipeline,
            producer,
            id,
            epoch,
            PcmCancellation::new(),
        )
        .unwrap();

        assert!(matches!(
            worker.process_once().unwrap(),
            PcmWorkerOutcome::Produced {
                input_frames: 8,
                ..
            }
        ));
        assert_eq!(worker.process_once().unwrap(), PcmWorkerOutcome::Finished);

        let mut output = [0u8; 32];
        let read = consumer.pop_into(id, &mut output).unwrap();
        assert_eq!(read, bytes.len());
        assert_eq!(&output[..read], bytes.as_slice());
        assert_eq!(worker.source.reads, 2);
    }

    #[test]
    fn stale_epoch_and_cancellation_stop_before_source_read() {
        let fmt = format(48_000);
        let (mut stale, _, epoch, _) = make_worker(fmt, fmt, vec![0; 64], 8, 8);
        epoch.invalidate();
        assert_eq!(stale.process_once(), Err(PcmWorkerError::StaleSession));
        assert_eq!(stale.source.reads, 0);

        let mut core = AudioCore::new(FakeOutput);
        let id = core.prepare(fmt).unwrap();
        let epoch = PcmSessionEpoch::new(id);
        let plan = plan_output(
            fmt,
            &OutputCapabilities::new(vec![fmt]).unwrap(),
            FormatRequest::raw(),
        )
        .unwrap();
        let pipeline =
            PcmProcessingPipeline::new(plan, 8, crate::pcm_convert::PcmDither::None, 1).unwrap();
        let (producer, _) = PcmRingBuffer::create(id, fmt, 8).unwrap();
        let source = MemorySource {
            format: fmt,
            bytes: vec![0; 64],
            pos: 0,
            reads: 0,
            known_duration: true,
        };
        let cancel = PcmCancellation::new();
        let mut worker =
            PcmProcessingWorker::new(source, pipeline, producer, id, epoch, cancel.clone())
                .unwrap();
        cancel.cancel();
        assert_eq!(worker.process_once(), Err(PcmWorkerError::Cancelled));
        assert_eq!(worker.source.reads, 0);
    }

    #[test]
    fn rejects_queue_too_small_to_hold_the_final_fir_drain() {
        let input = format(44_100);
        let output = format(48_000);
        let mut core = AudioCore::new(FakeOutput);
        let id = core.prepare(output).unwrap();
        let epoch = PcmSessionEpoch::new(id);
        let plan = plan_output(
            input,
            &OutputCapabilities::new(vec![output]).unwrap(),
            FormatRequest::adaptive(),
        )
        .unwrap();
        let pipeline =
            PcmProcessingPipeline::new(plan, 128, crate::pcm_convert::PcmDither::None, 1).unwrap();
        let (producer, _) = PcmRingBuffer::create(id, output, 1).unwrap();
        let source = MemorySource {
            format: input,
            bytes: vec![0; 128 * input.bytes_per_frame().unwrap()],
            pos: 0,
            reads: 0,
            known_duration: true,
        };
        assert!(matches!(
            PcmProcessingWorker::new(
                source,
                pipeline,
                producer,
                id,
                epoch,
                PcmCancellation::new()
            ),
            Err(PcmWorkerError::QueueCapacityTooSmall { .. })
        ));
    }

    #[test]
    fn resampling_worker_drains_fir_tail_to_exact_duration() {
        let input = format(44_100);
        let output = format(48_000);
        let bytes = vec![0u8; 128 * input.bytes_per_frame().unwrap()];
        let (mut worker, mut consumer, _, id) = make_worker(input, output, bytes, 256, 128);
        let mut total = 0usize;
        loop {
            let result = worker.process_once().unwrap();
            let mut out = vec![0u8; 256 * output.bytes_per_frame().unwrap()];
            let n = consumer.pop_into(id, &mut out).unwrap();
            total += n / output.bytes_per_frame().unwrap();
            if result == PcmWorkerOutcome::Finished {
                break;
            }
        }
        assert_eq!(total, 139);
    }
}
