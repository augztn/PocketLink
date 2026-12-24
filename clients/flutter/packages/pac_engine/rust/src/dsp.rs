//! Bounded, stateful DSP primitives for PAC's explicitly processed PCM path.
//! RAW playback must bypass this module entirely.

use std::f64::consts::PI;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum FilterKind {
    Peaking,
    LowShelf,
    HighShelf,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EqBand {
    pub frequency_hz: f64,
    pub gain_db: f64,
    pub q: f64,
    pub kind: FilterKind,
}

impl EqBand {
    pub const FLAT: Self = Self {
        frequency_hz: 1_000.0,
        gain_db: 0.0,
        q: 1.0,
        kind: FilterKind::Peaking,
    };
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DspSettings {
    pub enabled: bool,
    pub bands: [EqBand; 10],
    pub preamp_db: f64,
    pub bass_db: f64,
    pub treble_db: f64,
    pub crossfeed_mix: f64,
    pub crossfeed_cutoff_hz: f64,
    pub stereo_width: f64,
    pub compressor_enabled: bool,
    pub compressor_threshold_db: f64,
    pub compressor_ratio: f64,
    pub compressor_knee_db: f64,
    pub compressor_attack_ms: f64,
    pub compressor_release_ms: f64,
    pub limiter_enabled: bool,
}

impl Default for DspSettings {
    fn default() -> Self {
        Self {
            enabled: false,
            bands: [EqBand::FLAT; 10],
            preamp_db: 0.0,
            bass_db: 0.0,
            treble_db: 0.0,
            crossfeed_mix: 0.0,
            crossfeed_cutoff_hz: 700.0,
            stereo_width: 1.0,
            compressor_enabled: false,
            compressor_threshold_db: -12.0,
            compressor_ratio: 3.0,
            compressor_knee_db: 6.0,
            compressor_attack_ms: 8.0,
            compressor_release_ms: 120.0,
            limiter_enabled: false,
        }
    }
}

impl DspSettings {
    /// Builds custom DSP settings with bounded EQ, spatial and dynamics controls.
    #[allow(clippy::too_many_arguments)]
    pub fn custom(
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
    ) -> Result<Option<Self>, DspError> {
        let values = [
            crossfeed_mix,
            stereo_width,
            bass_db,
            treble_db,
            compressor_threshold_db,
            compressor_ratio,
            compressor_knee_db,
            compressor_attack_ms,
            compressor_release_ms,
        ];
        if gains_db
            .iter()
            .any(|gain| !gain.is_finite() || !(-12.0..=12.0).contains(gain))
            || values.iter().any(|value| !value.is_finite())
            || !(0.0..=1.0).contains(&crossfeed_mix)
            || !(0.0..=1.6).contains(&stereo_width)
            || !(-12.0..=12.0).contains(&bass_db)
            || !(-12.0..=12.0).contains(&treble_db)
            || !(-60.0..=0.0).contains(&compressor_threshold_db)
            || !(1.0..=20.0).contains(&compressor_ratio)
            || !(0.0..=24.0).contains(&compressor_knee_db)
            || !(1.0..=100.0).contains(&compressor_attack_ms)
            || !(10.0..=1_000.0).contains(&compressor_release_ms)
        {
            return Err(DspError::InvalidSettings);
        }
        let spatial_gain = (1.0 + crossfeed_mix * 0.5) * stereo_width.max(1.0);
        let required_headroom = gains_db.iter().map(|gain| (*gain).max(0.0)).sum::<f64>()
            + bass_db.max(0.0)
            + treble_db.max(0.0)
            + 20.0 * spatial_gain.log10();
        if required_headroom > 18.0 {
            return Err(DspError::InvalidSettings);
        }
        if gains_db.iter().all(|gain| gain.abs() < f64::EPSILON)
            && crossfeed_mix.abs() < f64::EPSILON
            && (stereo_width - 1.0).abs() < f64::EPSILON
            && bass_db.abs() < f64::EPSILON
            && treble_db.abs() < f64::EPSILON
            && !compressor_enabled
            && !limiter_enabled
        {
            return Ok(None);
        }
        let frequencies = [
            31.0, 62.0, 125.0, 250.0, 500.0, 1_000.0, 2_000.0, 4_000.0, 8_000.0, 16_000.0,
        ];
        let mut settings = Self {
            enabled: true,
            preamp_db: -required_headroom,
            bass_db,
            treble_db,
            crossfeed_mix,
            stereo_width,
            compressor_enabled,
            compressor_threshold_db,
            compressor_ratio,
            compressor_knee_db,
            compressor_attack_ms,
            compressor_release_ms,
            limiter_enabled,
            ..Self::default()
        };
        for (band, (frequency_hz, gain_db)) in settings
            .bands
            .iter_mut()
            .zip(frequencies.into_iter().zip(gains_db))
        {
            *band = EqBand {
                frequency_hz,
                gain_db,
                q: 1.0,
                kind: FilterKind::Peaking,
            };
        }
        Ok(Some(settings))
    }

    /// Builds custom 10-band EQ and spatial settings with automatic headroom.
    pub fn custom_eq(
        gains_db: [f64; 10],
        crossfeed_mix: f64,
        stereo_width: f64,
    ) -> Result<Option<Self>, DspError> {
        Self::custom(
            gains_db,
            crossfeed_mix,
            stereo_width,
            0.0,
            0.0,
            false,
            -12.0,
            3.0,
            6.0,
            8.0,
            120.0,
            false,
        )
    }

    /// Small, conservative built-in profiles. Zero means bypass.
    /// These are starting points, not room-correction profiles.
    pub fn preset(id: u8) -> Option<Self> {
        if id == 0 {
            return Some(Self::default());
        }
        let mut settings = Self {
            enabled: true,
            ..Self::default()
        };
        let gains: [f64; 10] = match id {
            1 => {
                settings.preamp_db = -2.0;
                [2.0, 1.5, 1.0, 0.5, 0.0, 0.0, 0.0, 0.5, 1.0, 1.5]
            }
            2 => {
                settings.preamp_db = -1.5;
                [0.0, -0.5, -0.5, 0.0, 0.5, 1.0, 1.0, 0.5, 0.0, -0.5]
            }
            3 => {
                settings.preamp_db = -1.5;
                [-1.0, -0.5, 0.0, 0.5, 1.0, 1.0, 0.5, 0.0, -0.5, -1.0]
            }
            _ => return None,
        };
        let frequencies = [
            31.0, 62.0, 125.0, 250.0, 500.0, 1_000.0, 2_000.0, 4_000.0, 8_000.0, 16_000.0,
        ];
        for (band, (frequency_hz, gain_db)) in settings
            .bands
            .iter_mut()
            .zip(frequencies.into_iter().zip(gains))
        {
            *band = EqBand {
                frequency_hz,
                gain_db,
                q: 1.0,
                kind: FilterKind::Peaking,
            };
        }
        Some(settings)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DspError {
    InvalidFormat,
    InvalidSettings,
}

impl std::fmt::Display for DspError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let message = match self {
            Self::InvalidFormat => "invalid DSP PCM format",
            Self::InvalidSettings => "DSP settings are outside safe limits",
        };
        write!(f, "{message}")
    }
}

impl std::error::Error for DspError {}

#[derive(Clone, Copy, Default)]
struct Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Biquad {
    fn new(kind: FilterKind, rate: f64, frequency: f64, gain: f64, q: f64) -> Self {
        let omega = 2.0 * PI * frequency / rate;
        let cosine = omega.cos();
        let sine = omega.sin();
        let amplitude = 10.0_f64.powf(gain / 40.0);
        let alpha = sine / (2.0 * q);

        let (b0, b1, b2, a0, a1, a2) = match kind {
            FilterKind::Peaking => (
                1.0 + alpha * amplitude,
                -2.0 * cosine,
                1.0 - alpha * amplitude,
                1.0 + alpha / amplitude,
                -2.0 * cosine,
                1.0 - alpha / amplitude,
            ),
            FilterKind::LowShelf | FilterKind::HighShelf => {
                let beta = 2.0 * amplitude.sqrt() * alpha;
                if kind == FilterKind::LowShelf {
                    (
                        amplitude * ((amplitude + 1.0) - (amplitude - 1.0) * cosine + beta),
                        2.0 * amplitude * ((amplitude - 1.0) - (amplitude + 1.0) * cosine),
                        amplitude * ((amplitude + 1.0) - (amplitude - 1.0) * cosine - beta),
                        (amplitude + 1.0) + (amplitude - 1.0) * cosine + beta,
                        -2.0 * ((amplitude - 1.0) + (amplitude + 1.0) * cosine),
                        (amplitude + 1.0) + (amplitude - 1.0) * cosine - beta,
                    )
                } else {
                    (
                        amplitude * ((amplitude + 1.0) + (amplitude - 1.0) * cosine + beta),
                        -2.0 * amplitude * ((amplitude - 1.0) + (amplitude + 1.0) * cosine),
                        amplitude * ((amplitude + 1.0) + (amplitude - 1.0) * cosine - beta),
                        (amplitude + 1.0) - (amplitude - 1.0) * cosine + beta,
                        2.0 * ((amplitude - 1.0) - (amplitude + 1.0) * cosine),
                        (amplitude + 1.0) - (amplitude - 1.0) * cosine - beta,
                    )
                }
            }
        };

        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    #[inline]
    fn run(&mut self, sample: f64) -> f64 {
        let output = self.b0 * sample + self.z1;
        self.z1 = self.b1 * sample - self.a1 * output + self.z2;
        self.z2 = self.b2 * sample - self.a2 * output;
        output
    }
}

pub struct DspProcessor {
    channels: usize,
    sample_rate: f64,
    settings: DspSettings,
    filters: Vec<Biquad>,
    crossfeed_left: f64,
    crossfeed_right: f64,
    compressor_envelope: f64,
}

impl DspProcessor {
    pub fn new(
        settings: DspSettings,
        sample_rate_hz: u32,
        channels: usize,
    ) -> Result<Self, DspError> {
        if !(8_000..=384_000).contains(&sample_rate_hz) || !(1..=8).contains(&channels) {
            return Err(DspError::InvalidFormat);
        }
        if !settings.enabled {
            return Ok(Self {
                channels,
                sample_rate: sample_rate_hz as f64,
                settings,
                filters: Vec::new(),
                crossfeed_left: 0.0,
                crossfeed_right: 0.0,
                compressor_envelope: 0.0,
            });
        }

        let values = [
            settings.preamp_db,
            settings.bass_db,
            settings.treble_db,
            settings.crossfeed_mix,
            settings.crossfeed_cutoff_hz,
            settings.stereo_width,
            settings.compressor_threshold_db,
            settings.compressor_ratio,
            settings.compressor_knee_db,
            settings.compressor_attack_ms,
            settings.compressor_release_ms,
        ];
        if values.iter().any(|value| !value.is_finite())
            || settings.preamp_db.abs() > 18.0
            || settings.bass_db.abs() > 12.0
            || settings.treble_db.abs() > 12.0
            || !(0.0..=1.0).contains(&settings.crossfeed_mix)
            || !(20.0..=2_000.0).contains(&settings.crossfeed_cutoff_hz)
            || !(0.0..=1.6).contains(&settings.stereo_width)
            || !(-60.0..=0.0).contains(&settings.compressor_threshold_db)
            || !(0.0..=24.0).contains(&settings.compressor_knee_db)
            || !(1.0..=20.0).contains(&settings.compressor_ratio)
            || !(1.0..=100.0).contains(&settings.compressor_attack_ms)
            || !(10.0..=1_000.0).contains(&settings.compressor_release_ms)
        {
            return Err(DspError::InvalidSettings);
        }

        let sample_rate = sample_rate_hz as f64;
        let mut filters = Vec::with_capacity(channels * 12);
        for _ in 0..channels {
            filters.push(Biquad::new(
                FilterKind::LowShelf,
                sample_rate,
                110.0,
                settings.bass_db,
                0.707,
            ));
            filters.push(Biquad::new(
                FilterKind::HighShelf,
                sample_rate,
                8_000.0_f64.min(sample_rate * 0.45),
                settings.treble_db,
                0.707,
            ));
            for band in settings.bands {
                if !band.frequency_hz.is_finite()
                    || !band.gain_db.is_finite()
                    || !band.q.is_finite()
                    || !(20.0..=(sample_rate * 0.49).min(20_000.0)).contains(&band.frequency_hz)
                    || band.gain_db.abs() > 12.0
                    || !(0.3..=10.0).contains(&band.q)
                {
                    return Err(DspError::InvalidSettings);
                }
                filters.push(Biquad::new(
                    band.kind,
                    sample_rate,
                    band.frequency_hz,
                    band.gain_db,
                    band.q,
                ));
            }
        }

        Ok(Self {
            channels,
            sample_rate,
            settings,
            filters,
            crossfeed_left: 0.0,
            crossfeed_right: 0.0,
            compressor_envelope: 0.0,
        })
    }

    /// Processes interleaved normalized f64 PCM in place without allocating.
    pub fn process(&mut self, samples: &mut [f64]) -> Result<(), DspError> {
        if samples.len() % self.channels != 0 || samples.iter().any(|sample| !sample.is_finite()) {
            return Err(DspError::InvalidFormat);
        }
        if !self.settings.enabled
            || (self.settings.preamp_db == 0.0
                && self.settings.bass_db == 0.0
                && self.settings.treble_db == 0.0
                && self.settings.crossfeed_mix == 0.0
                && self.settings.stereo_width == 1.0
                && !self.settings.compressor_enabled
                && self.settings.bands.iter().all(|band| band.gain_db == 0.0))
        {
            return Ok(());
        }

        let preamp = 10.0_f64.powf(self.settings.preamp_db / 20.0);
        let crossfeed_alpha =
            1.0 - (-2.0 * PI * self.settings.crossfeed_cutoff_hz / self.sample_rate).exp();
        let attack =
            1.0 - (-1.0 / (self.settings.compressor_attack_ms * self.sample_rate / 1_000.0)).exp();
        let release =
            1.0 - (-1.0 / (self.settings.compressor_release_ms * self.sample_rate / 1_000.0)).exp();

        for frame in samples.chunks_exact_mut(self.channels) {
            for (channel, sample) in frame.iter_mut().enumerate() {
                let filter_base = channel * 12;
                let mut value = *sample * preamp;
                for filter in &mut self.filters[filter_base..filter_base + 12] {
                    value = filter.run(value);
                }
                *sample = value;
            }

            if self.channels >= 2 {
                let left = frame[0];
                let right = frame[1];
                self.crossfeed_left += crossfeed_alpha * (left - self.crossfeed_left);
                self.crossfeed_right += crossfeed_alpha * (right - self.crossfeed_right);
                let mix = self.settings.crossfeed_mix;
                let left = left * (1.0 - mix * 0.5) + self.crossfeed_right * mix;
                let right = right * (1.0 - mix * 0.5) + self.crossfeed_left * mix;
                let mid = (left + right) * 0.5;
                let side = (left - right) * 0.5 * self.settings.stereo_width;
                frame[0] = mid + side;
                frame[1] = mid - side;
            }

            if self.settings.compressor_enabled {
                let peak = frame
                    .iter()
                    .fold(0.0_f64, |current, sample| current.max(sample.abs()));
                let coefficient = if peak > self.compressor_envelope {
                    attack
                } else {
                    release
                };
                self.compressor_envelope += coefficient * (peak - self.compressor_envelope);
                let level_db = 20.0 * self.compressor_envelope.max(1e-9).log10();
                let over_threshold = level_db - self.settings.compressor_threshold_db;
                let slope = 1.0 - 1.0 / self.settings.compressor_ratio;
                let knee = self.settings.compressor_knee_db;
                let reduction_db = if knee <= 0.1 {
                    over_threshold.max(0.0) * slope
                } else if over_threshold <= -knee / 2.0 {
                    0.0
                } else if over_threshold >= knee / 2.0 {
                    over_threshold * slope
                } else {
                    slope * (over_threshold + knee / 2.0).powi(2) / (2.0 * knee)
                };
                let gain = 10.0_f64.powf(-reduction_db / 20.0);
                for sample in frame.iter_mut() {
                    *sample *= gain;
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn custom_dynamics_settings_are_validated_and_applied() {
        let settings = DspSettings::custom(
            [0.0; 10], 0.0, 1.0, 2.0, -1.0, true, -18.0, 4.0, 6.0, 5.0, 150.0, true,
        )
        .unwrap()
        .unwrap();
        assert_eq!(settings.bass_db, 2.0);
        assert_eq!(settings.treble_db, -1.0);
        assert!(settings.compressor_enabled);
        assert!(settings.limiter_enabled);
        assert!(settings.preamp_db < 0.0);

        let mut processor = DspProcessor::new(settings, 48_000, 2).unwrap();
        let mut samples = [2.0, -2.0];
        processor.process(&mut samples).unwrap();
        assert!(samples.iter().all(|sample| sample.is_finite()));
        // Limiting is owned by the lookahead pipeline stage, not this
        // frame-preserving DSP processor.
        assert!(samples.iter().any(|sample| sample.abs() > 1.0));
    }

    #[test]
    fn custom_dynamics_reject_headroom_over_budget_and_bad_ranges() {
        assert!(matches!(
            DspSettings::custom(
                [2.0; 10], 0.0, 1.0, 12.0, 12.0, false, -12.0, 3.0, 6.0, 8.0, 120.0, false,
            ),
            Err(DspError::InvalidSettings)
        ));
        assert!(matches!(
            DspSettings::custom(
                [0.0; 10], 0.0, 1.0, 0.0, 0.0, true, -12.0, 21.0, 6.0, 8.0, 120.0, false,
            ),
            Err(DspError::InvalidSettings)
        ));
    }

    #[test]
    fn disabled_is_exact_identity() {
        let mut processor = DspProcessor::new(DspSettings::default(), 48_000, 2).unwrap();
        let mut samples = [-1.0, 0.25, 0.5, -0.5];
        processor.process(&mut samples).unwrap();
        assert_eq!(samples, [-1.0, 0.25, 0.5, -0.5]);
    }

    #[test]
    fn enabled_flat_is_finite_and_near_identity() {
        let settings = DspSettings {
            enabled: true,
            ..DspSettings::default()
        };
        let mut processor = DspProcessor::new(settings, 48_000, 2).unwrap();
        let mut samples = [0.25, -0.25, 0.5, -0.5];
        processor.process(&mut samples).unwrap();
        assert!(samples.iter().all(|sample| sample.is_finite()));
        for (actual, expected) in samples.iter().zip([0.25, -0.25, 0.5, -0.5]) {
            assert!((actual - expected).abs() < 1e-8);
        }
    }

    #[test]
    fn rejects_non_frame_aligned_and_invalid_settings() {
        let mut processor = DspProcessor::new(DspSettings::default(), 48_000, 2).unwrap();
        assert_eq!(processor.process(&mut [0.0]), Err(DspError::InvalidFormat));

        let settings = DspSettings {
            enabled: true,
            stereo_width: 9.0,
            ..DspSettings::default()
        };
        assert!(matches!(
            DspProcessor::new(settings, 48_000, 2),
            Err(DspError::InvalidSettings)
        ));
    }

    #[test]
    fn built_in_profiles_are_bounded_and_include_headroom() {
        assert!(DspSettings::preset(4).is_none());
        assert!(!DspSettings::preset(0).unwrap().enabled);
        for id in 1..=3 {
            let settings = DspSettings::preset(id).unwrap();
            assert!(settings.enabled);
            assert!(settings.preamp_db < 0.0);
            assert!(settings.bands.iter().all(|band| band.gain_db.abs() <= 2.0));
        }
    }

    #[test]
    fn custom_eq_validates_gains_and_reserves_positive_headroom() {
        let gains = [2.0, 1.5, 1.0, 0.5, 0.0, -0.5, -1.0, -1.5, -2.0, -2.5];
        let settings = DspSettings::custom_eq(gains, 0.0, 1.0).unwrap().unwrap();
        assert_eq!(settings.preamp_db, -5.0);
        assert_eq!(settings.bands[0].gain_db, 2.0);
        assert_eq!(settings.bands[9].gain_db, -2.5);
        assert!(DspSettings::custom_eq([0.0; 10], 0.0, 1.0)
            .unwrap()
            .is_none());
        assert!(matches!(
            DspSettings::custom_eq(
                [13.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
                0.0,
                1.0,
            ),
            Err(DspError::InvalidSettings)
        ));
        assert!(matches!(
            DspSettings::custom_eq(
                [f64::NAN, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
                0.0,
                1.0,
            ),
            Err(DspError::InvalidSettings)
        ));
        assert!(matches!(
            DspSettings::custom_eq([2.0; 10], 0.0, 1.0),
            Err(DspError::InvalidSettings)
        ));
    }

    #[test]
    fn custom_eq_rejects_combined_eq_and_spatial_gain_over_budget() {
        let gains = [2.0, 2.0, 2.0, 2.0, 2.0, 2.0, 0.0, 0.0, 0.0, 0.0];
        assert!(matches!(
            DspSettings::custom_eq(gains, 1.0, 1.6),
            Err(DspError::InvalidSettings)
        ));
    }

    #[test]
    fn custom_eq_validates_crossfeed_and_stereo_width() {
        assert!(DspSettings::custom_eq([0.0; 10], 0.5, 1.2)
            .unwrap()
            .is_some());
        assert!(matches!(
            DspSettings::custom_eq([0.0; 10], 1.1, 1.0),
            Err(DspError::InvalidSettings)
        ));
        assert!(matches!(
            DspSettings::custom_eq([0.0; 10], 0.0, 2.0),
            Err(DspError::InvalidSettings)
        ));
    }

    #[test]
    fn crossfeed_bleeds_a_filtered_copy_into_the_opposite_channel() {
        let settings = DspSettings::custom_eq([0.0; 10], 0.5, 1.0)
            .unwrap()
            .unwrap();
        let mut processor = DspProcessor::new(settings, 48_000, 2).unwrap();
        let mut samples = [0.5, 0.0];
        processor.process(&mut samples).unwrap();
        assert!(samples[1] > 0.0);
    }

    #[test]
    fn zero_stereo_width_collapses_the_side_signal() {
        let settings = DspSettings::custom_eq([0.0; 10], 0.0, 0.0)
            .unwrap()
            .unwrap();
        let mut processor = DspProcessor::new(settings, 48_000, 2).unwrap();
        let mut samples = [0.5, -0.5];
        processor.process(&mut samples).unwrap();
        assert!(samples.iter().all(|sample| sample.abs() < 1e-8));
    }

    #[test]
    fn rejects_unsafe_compressor_threshold_and_knee_values() {
        let settings = DspSettings {
            enabled: true,
            compressor_threshold_db: 12.0,
            ..DspSettings::default()
        };
        assert!(matches!(
            DspProcessor::new(settings, 48_000, 2),
            Err(DspError::InvalidSettings)
        ));

        let settings = DspSettings {
            enabled: true,
            compressor_knee_db: 100.0,
            ..DspSettings::default()
        };
        assert!(matches!(
            DspProcessor::new(settings, 48_000, 2),
            Err(DspError::InvalidSettings)
        ));
    }

    #[test]
    fn limiter_setting_leaves_peak_control_to_the_pipeline_stage() {
        let settings = DspSettings {
            enabled: true,
            limiter_enabled: true,
            ..DspSettings::default()
        };
        let mut processor = DspProcessor::new(settings, 48_000, 2).unwrap();
        let mut samples = [2.0, -2.0];
        processor.process(&mut samples).unwrap();
        assert!(samples.iter().all(|sample| sample.is_finite()));
        assert!(samples.iter().any(|sample| sample.abs() > 1.0));
    }

    #[test]
    fn bass_profile_processes_a_bounded_stereo_block() {
        let settings = DspSettings::preset(1).unwrap();
        let mut processor = DspProcessor::new(settings, 48_000, 2).unwrap();
        let mut samples = Vec::with_capacity(2_048);
        for frame in 0..1_024 {
            let value = (2.0 * PI * 125.0 * frame as f64 / 48_000.0).sin() * 0.25;
            samples.extend_from_slice(&[value, value]);
        }
        let original = samples.clone();
        processor.process(&mut samples).unwrap();
        assert!(samples
            .iter()
            .all(|sample| sample.is_finite() && sample.abs() <= 1.0));
        assert!(samples
            .iter()
            .zip(original)
            .any(|(processed, source)| (processed - source).abs() > 1e-6));
    }
}
