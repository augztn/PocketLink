//! ITU-R BS.1770-5 Annex 2 true-peak detection and bounded lookahead limiting.
//!
//! The detector measures inter-sample peaks with the recommendation's 4-phase,
//! 48th-order interpolation filter. The limiter applies stereo-linked gain with
//! preallocated lookahead and explicit final-empty-input draining.

use std::collections::VecDeque;

const PHASES: usize = 4;
const TAPS: usize = 12;

// Annex 2, Table 2 coefficients: rows are FIR taps, columns are phases.
const COEFFICIENTS: [[f64; PHASES]; TAPS] = [
    [
        0.0017089843750,
        -0.0291748046875,
        -0.0189208984375,
        -0.0083007812500,
    ],
    [
        0.0109863281250,
        0.0292968750000,
        0.0330810546875,
        0.0148925781250,
    ],
    [
        -0.0196533203125,
        -0.0517578125,
        -0.0582275390625,
        -0.0266113281250,
    ],
    [0.033203125, 0.089111328125, 0.1015625, 0.047607421875],
    [
        -0.0594482421875,
        -0.16650390625,
        -0.2003173828125,
        -0.102294921875,
    ],
    [
        0.1373291015625,
        0.465087890625,
        0.77978515625,
        0.97216796875,
    ],
    [
        0.97216796875,
        0.77978515625,
        0.465087890625,
        0.1373291015625,
    ],
    [
        -0.102294921875,
        -0.2003173828125,
        -0.16650390625,
        -0.0594482421875,
    ],
    [0.047607421875, 0.1015625, 0.089111328125, 0.033203125],
    [
        -0.026611328125,
        -0.0582275390625,
        -0.0517578125,
        -0.0196533203125,
    ],
    [0.014892578125, 0.0330810546875, 0.029296875, 0.010986328125],
    [
        -0.00830078125,
        -0.0189208984375,
        -0.0291748046875,
        0.001708984375,
    ],
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TruePeakError {
    InvalidChannelCount,
    InvalidSampleRate,
    InvalidCapacity,
    InvalidFrameAlignment,
    NonFiniteSample,
}

impl std::fmt::Display for TruePeakError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidChannelCount => {
                write!(f, "true-peak detector channel count must be in 1..=8")
            }
            Self::InvalidSampleRate => write!(f, "true-peak sample rate must be in 8,000..=384,000 Hz"),
            Self::InvalidCapacity => write!(f, "true-peak limiter input capacity must be nonzero"),
            Self::InvalidFrameAlignment => write!(f, "true-peak input is not frame-aligned"),
            Self::NonFiniteSample => write!(f, "true-peak input contains a non-finite sample"),
        }
    }
}

impl std::error::Error for TruePeakError {}

/// Stateful, allocation-free after construction, interleaved PCM peak detector.
pub struct TruePeakDetector {
    channels: usize,
    history: Vec<[f64; TAPS]>,
}

impl TruePeakDetector {
    pub fn new(channels: usize) -> Result<Self, TruePeakError> {
        if !(1..=8).contains(&channels) {
            return Err(TruePeakError::InvalidChannelCount);
        }
        Ok(Self {
            channels,
            history: vec![[0.0; TAPS]; channels],
        })
    }

    /// Processes one interleaved frame and returns its sample/inter-sample peak.
    pub fn process_frame(&mut self, frame: &[f64]) -> Result<f64, TruePeakError> {
        if frame.len() != self.channels {
            return Err(TruePeakError::InvalidFrameAlignment);
        }
        if frame.iter().any(|sample| !sample.is_finite()) {
            return Err(TruePeakError::NonFiniteSample);
        }

        let mut peak = 0.0_f64;
        for (channel, &sample) in frame.iter().enumerate() {
            let history = &mut self.history[channel];
            history.copy_within(1..TAPS, 0);
            history[TAPS - 1] = sample;
            peak = peak.max(sample.abs());
            for phase in 0..PHASES {
                let interpolated = history
                    .iter()
                    .zip(COEFFICIENTS.iter())
                    .map(|(value, coefficients)| value * coefficients[phase])
                    .sum::<f64>();
                peak = peak.max(interpolated.abs());
            }
        }
        Ok(peak)
    }

    /// Returns the maximum peak across a block; state spans arbitrary chunks.
    pub fn process(&mut self, interleaved: &[f64]) -> Result<f64, TruePeakError> {
        if interleaved.len() % self.channels != 0 {
            return Err(TruePeakError::InvalidFrameAlignment);
        }
        let mut peak = 0.0_f64;
        for frame in interleaved.chunks_exact(self.channels) {
            peak = peak.max(self.process_frame(frame)?);
        }
        Ok(peak)
    }

    /// Clears filter history at a seek, track boundary or stream reset.
    pub fn reset(&mut self) {
        for channel in &mut self.history {
            channel.fill(0.0);
        }
    }
}


/// Stereo-linked, bounded lookahead limiter. The detector and delay queues
/// are allocated at construction; processing does not allocate.
pub struct TruePeakLimiter {
    channels: usize,
    lookahead_frames: usize,
    ceiling: f64,
    release_coefficient: f64,
    detector: TruePeakDetector,
    delayed_samples: VecDeque<f64>,
    maximum_peaks: VecDeque<(u64, f64)>,
    next_frame: u64,
    output_frame: u64,
    gain: f64,
}

impl TruePeakLimiter {
    pub fn new(
        channels: usize,
        sample_rate_hz: u32,
        max_input_frames: usize,
    ) -> Result<Self, TruePeakError> {
        if !(8_000..=384_000).contains(&sample_rate_hz) {
            return Err(TruePeakError::InvalidSampleRate);
        }
        if max_input_frames == 0 {
            return Err(TruePeakError::InvalidCapacity);
        }
        let lookahead_frames = (sample_rate_hz as usize * 5).div_ceil(1_000).max(1);
        let capacity_frames = lookahead_frames
            .checked_add(max_input_frames)
            .ok_or(TruePeakError::InvalidFrameAlignment)?;
        let capacity_samples = capacity_frames
            .checked_mul(channels)
            .ok_or(TruePeakError::InvalidFrameAlignment)?;
        let release_seconds = 0.050_f64;
        Ok(Self {
            channels,
            lookahead_frames,
            ceiling: 10.0_f64.powf(-1.0 / 20.0),
            release_coefficient: 1.0
                - (-1.0 / (release_seconds * f64::from(sample_rate_hz))).exp(),
            detector: TruePeakDetector::new(channels)?,
            delayed_samples: VecDeque::with_capacity(capacity_samples),
            maximum_peaks: VecDeque::with_capacity(capacity_frames),
            next_frame: 0,
            output_frame: 0,
            gain: 1.0,
        })
    }

    pub const fn lookahead_frames(&self) -> usize {
        self.lookahead_frames
    }

    pub fn pending_frames(&self) -> usize {
        self.delayed_samples.len() / self.channels
    }

    fn emit_oldest(&mut self, output: &mut [f64], output_frames: usize) {
        let peak = self.maximum_peaks.front().map_or(0.0, |entry| entry.1);
        let target_gain = if peak > self.ceiling {
            self.ceiling / peak
        } else {
            1.0
        };
        if target_gain < self.gain {
            self.gain = target_gain;
        } else {
            self.gain += self.release_coefficient * (target_gain - self.gain);
        }

        let offset = output_frames * self.channels;
        for channel in 0..self.channels {
            output[offset + channel] = self.delayed_samples.pop_front().unwrap_or(0.0) * self.gain;
        }

        while self
            .maximum_peaks
            .front()
            .is_some_and(|entry| entry.0 <= self.output_frame)
        {
            self.maximum_peaks.pop_front();
        }
        self.output_frame = self.output_frame.wrapping_add(1);
    }

    /// Processes frames and returns the number emitted. A final non-empty call
    /// marks upstream EOF but retains the lookahead; a subsequent final empty
    /// call drains pending frames, possibly across multiple bounded calls.
    pub fn process(
        &mut self,
        input: &[f64],
        output: &mut [f64],
        end_of_input: bool,
    ) -> Result<usize, TruePeakError> {
        if input.len() % self.channels != 0 || output.len() % self.channels != 0 {
            return Err(TruePeakError::InvalidFrameAlignment);
        }
        if input.iter().any(|sample| !sample.is_finite()) {
            return Err(TruePeakError::NonFiniteSample);
        }
        let input_frames = input.len() / self.channels;
        let maximum_output_frames = self
            .pending_frames()
            .checked_add(input_frames)
            .ok_or(TruePeakError::InvalidFrameAlignment)?;
        let required_output_frames = maximum_output_frames.saturating_sub(self.lookahead_frames);
        if output.len() / self.channels < required_output_frames {
            return Err(TruePeakError::InvalidFrameAlignment);
        }

        let mut produced_frames = 0;
        for frame in input.chunks_exact(self.channels) {
            let peak = self.detector.process_frame(frame)?;
            while self
                .maximum_peaks
                .back()
                .is_some_and(|entry| entry.1 <= peak)
            {
                self.maximum_peaks.pop_back();
            }
            self.maximum_peaks.push_back((self.next_frame, peak));
            self.delayed_samples.extend(frame.iter().copied());
            self.next_frame = self.next_frame.wrapping_add(1);

            if self.pending_frames() > self.lookahead_frames {
                self.emit_oldest(output, produced_frames);
                produced_frames += 1;
            }
        }

        if end_of_input && input.is_empty() {
            while self.pending_frames() > 0
                && produced_frames < output.len() / self.channels
            {
                self.emit_oldest(output, produced_frames);
                produced_frames += 1;
            }
        }
        Ok(produced_frames)
    }

    pub fn reset(&mut self) {
        self.detector.reset();
        self.delayed_samples.clear();
        self.maximum_peaks.clear();
        self.next_frame = 0;
        self.output_frame = 0;
        self.gain = 1.0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn limiter_looks_ahead_links_channels_and_drains_exactly_once() {
        let mut limiter = TruePeakLimiter::new(2, 8_000, 64).unwrap();
        assert_eq!(limiter.lookahead_frames(), 40);
        let mut input = vec![0.0; 41 * 2];
        input[0] = 0.25;
        input[1] = -0.25;
        input[80] = 2.0;
        input[81] = -1.0;
        let mut output = vec![0.0; input.len()];
        let produced = limiter.process(&input, &mut output, false).unwrap();
        assert_eq!(produced, 1);
        assert_eq!(limiter.pending_frames(), 40);

        let drained = limiter
            .process(&[], &mut output[produced * 2..], true)
            .unwrap();
        assert_eq!(produced + drained, 41);
        assert!(output.iter().all(|sample| sample.is_finite()));
        assert!((output[80] / output[81] + 2.0).abs() < 1e-9);
        assert_eq!(limiter.pending_frames(), 0);
        assert_eq!(limiter.process(&[], &mut output, true).unwrap(), 0);
    }

    #[test]
    fn limiter_controls_phase_swept_inter_sample_peaks() {
        let sample_rate = 48_000;
        let frequency = 0.25_f64;
        let phase = std::f64::consts::FRAC_PI_4;
        let input: Vec<f64> = (0..1_024)
            .map(|index| {
                (std::f64::consts::TAU * frequency * index as f64 + phase).sin()
            })
            .collect();
        let mut reference = TruePeakDetector::new(1).unwrap();
        let input_peak = reference.process(&input).unwrap();
        let ceiling = 10.0_f64.powf(-1.0 / 20.0);
        assert!(input_peak > ceiling);

        let mut limiter = TruePeakLimiter::new(1, sample_rate, input.len()).unwrap();
        let mut output = vec![0.0; input.len()];
        let first = limiter.process(&input, &mut output, false).unwrap();
        let final_count = limiter
            .process(&[], &mut output[first..], true)
            .unwrap();
        assert_eq!(first + final_count, input.len());

        let mut measured = TruePeakDetector::new(1).unwrap();
        let output_peak = measured.process(&output).unwrap();
        assert!(
            output_peak <= ceiling * 1.01,
            "limited peak {output_peak} exceeds ceiling {ceiling}"
        );
    }

    #[test]
    fn limiter_is_chunk_boundary_invariant_and_resettable() {
        let input = [
            0.1, -0.1, 0.2, -0.2, 1.8, -1.8, 0.3, -0.3, 0.4, -0.4, 0.5, -0.5,
        ];
        let mut whole = TruePeakLimiter::new(2, 8_000, 16).unwrap();
        let mut whole_output = [0.0; 12];
        let buffered = whole.process(&input, &mut whole_output, true).unwrap();
        let whole_count = buffered
            + whole
                .process(&[], &mut whole_output[buffered * 2..], true)
                .unwrap();

        let mut chunked = TruePeakLimiter::new(2, 8_000, 16).unwrap();
        let mut chunked_output = [0.0; 12];
        let first = chunked.process(&input[..4], &mut chunked_output, false).unwrap();
        let second = chunked
            .process(&input[4..], &mut chunked_output[first * 2..], true)
            .unwrap();
        let third = chunked
            .process(&[], &mut chunked_output[(first + second) * 2..], true)
            .unwrap();
        assert_eq!(whole_count, first + second + third);
        for index in 0..whole_count * 2 {
            assert!((whole_output[index] - chunked_output[index]).abs() < 1e-12);
        }

        chunked.reset();
        assert_eq!(chunked.pending_frames(), 0);
        let mut reset_output = [0.0; 4];
        assert_eq!(
            chunked.process(&[0.1, -0.1], &mut reset_output, true).unwrap(),
            0
        );
        assert_eq!(
            chunked.process(&[], &mut reset_output, true).unwrap(),
            1
        );
    }

    #[test]
    fn rejects_invalid_channels_alignment_and_non_finite_input() {
        assert!(matches!(
            TruePeakDetector::new(0),
            Err(TruePeakError::InvalidChannelCount)
        ));
        let mut detector = TruePeakDetector::new(2).unwrap();
        assert_eq!(
            detector.process(&[0.0]),
            Err(TruePeakError::InvalidFrameAlignment)
        );
        assert_eq!(
            detector.process(&[f64::NAN, 0.0]),
            Err(TruePeakError::NonFiniteSample)
        );
    }

    #[test]
    fn detector_includes_native_sample_peaks_and_is_chunk_boundary_invariant() {
        let samples = [0.1, -0.2, 0.4, -0.3, 0.7, -0.6, 0.2, -0.1];
        let mut whole = TruePeakDetector::new(2).unwrap();
        let expected = whole.process(&samples).unwrap();

        let mut chunked = TruePeakDetector::new(2).unwrap();
        let first = chunked.process(&samples[..4]).unwrap();
        let second = chunked.process(&samples[4..]).unwrap();
        assert!(expected >= 0.7);
        assert!(first.max(second) <= expected + 1e-12);
        assert!((expected - first.max(second)).abs() < 1e-12);
    }

    #[test]
    fn per_frame_detection_matches_block_detection() {
        let samples = [0.2, -0.3, 0.4, -0.5, 0.6, -0.7];
        let mut block_detector = TruePeakDetector::new(2).unwrap();
        let block_peak = block_detector.process(&samples).unwrap();

        let mut frame_detector = TruePeakDetector::new(2).unwrap();
        let mut frame_peak = 0.0_f64;
        for frame in samples.chunks_exact(2) {
            frame_peak = frame_peak.max(frame_detector.process_frame(frame).unwrap());
        }
        assert!((block_peak - frame_peak).abs() < 1e-12);
    }

    #[test]
    fn reset_removes_pre_seek_filter_history() {
        let mut detector = TruePeakDetector::new(1).unwrap();
        let _ = detector.process(&[1.0; TAPS]).unwrap();
        detector.reset();
        assert_eq!(detector.process(&[0.0; TAPS]).unwrap(), 0.0);
    }

    #[test]
    fn phase_swept_sines_track_high_resolution_peak_within_tolerance() {
        // Exercise steady-state FIR behavior. Pre-roll supplies the periodic
        // signal history so this test measures interpolation, not stream edges.
        let frequencies = [0.05_f64, 0.10, 0.20, 0.25, 0.30, 0.40, 0.45, 0.49];
        let minimum_ratio = 10.0_f64.powf(-0.12 / 20.0);
        let maximum_ratio = 10.0_f64.powf(0.25 / 20.0);

        for frequency in frequencies {
            for phase_index in 0..32 {
                let phase = std::f64::consts::TAU * phase_index as f64 / 32.0;
                let mut detector = TruePeakDetector::new(1).unwrap();
                for (index, slot) in detector.history[0].iter_mut().enumerate() {
                    let sample_index = index as f64 - TAPS as f64;
                    *slot = (std::f64::consts::TAU * frequency * sample_index + phase).sin();
                }

                let mut measured = 0.0_f64;
                for index in 0..128 {
                    let sample = (std::f64::consts::TAU * frequency * index as f64 + phase).sin();
                    measured = measured.max(detector.process_frame(&[sample]).unwrap());
                }

                assert!(
                    measured >= minimum_ratio && measured <= maximum_ratio,
                    "frequency={frequency}, phase={phase}, measured={measured}"
                );
            }
        }
    }

    #[test]
    fn startup_and_reset_use_zero_history_boundary() {
        let mut detector = TruePeakDetector::new(1).unwrap();
        let startup_peak = detector.process(&[0.5; 64]).unwrap();
        assert!(startup_peak > 0.5, "startup transient should be measured");

        detector.reset();
        let reset_peak = detector.process(&[0.5; 64]).unwrap();
        assert!((startup_peak - reset_peak).abs() < 1e-12);
    }

    #[test]
    fn constant_signal_has_bounded_filter_response() {
        let mut detector = TruePeakDetector::new(1).unwrap();
        // A steady-state DC test must not include the finite-stream startup
        // transient from the zero-initialized FIR history.
        detector.history[0].fill(0.5);
        let peak = detector.process(&[0.5; 64]).unwrap();
        // Annex 2 phase sums are not exactly unity; preserve their actual
        // response rather than silently normalizing the published coefficients.
        assert!((0.5..=0.501).contains(&peak));
    }
}
