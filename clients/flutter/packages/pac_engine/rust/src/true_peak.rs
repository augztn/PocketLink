//! Bounded ITU-R BS.1770-5 Annex 2 true-peak detector primitives.
//!
//! This module measures inter-sample peaks using the recommendation's
//! 4-phase, 48th-order interpolation filter. It deliberately does not apply
//! gain: a lookahead limiter must own buffering, EOF draining and channel
//! linking at the PCM pipeline boundary.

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
    InvalidFrameAlignment,
    NonFiniteSample,
}

impl std::fmt::Display for TruePeakError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidChannelCount => {
                write!(f, "true-peak detector channel count must be in 1..=8")
            }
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

#[cfg(test)]
mod tests {
    use super::*;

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
        let minimum_ratio = 10.0_f64.powf(-0.10 / 20.0);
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
                    let sample =
                        (std::f64::consts::TAU * frequency * index as f64 + phase).sin();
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
