//! Bounded, stateful DSP primitives for PAC's explicitly processed PCM path.
//! RAW playback must bypass this module entirely.
use std::f64::consts::PI;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum FilterKind { Peaking, LowShelf, HighShelf }

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EqBand {
    pub frequency_hz: f64,
    pub gain_db: f64,
    pub q: f64,
    pub kind: FilterKind,
}
impl EqBand {
    pub const FLAT: Self = Self { frequency_hz: 1000.0, gain_db: 0.0, q: 1.0, kind: FilterKind::Peaking };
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
impl DspSettings {
    /// Small, conservative built-in profiles. 0 means bypass; 1–3 are
    /// deliberately subtle starting points, not claims of room correction.
    pub fn preset(id: u8) -> Option<Self> {
        let mut settings = Self::default();
        if id == 0 { return Some(settings); }
        settings.enabled = true;
        let gains: [f64; 10] = match id {
            1 => { settings.preamp_db = -2.0; [2.0, 1.5, 1.0, 0.5, 0.0, 0.0, 0.0, 0.5, 1.0, 1.5] },
            2 => { settings.preamp_db = -1.5; [0.0, -0.5, -0.5, 0.0, 0.5, 1.0, 1.0, 0.5, 0.0, -0.5] },
            3 => { settings.preamp_db = -1.5; [-1.0, -0.5, 0.0, 0.5, 1.0, 1.0, 0.5, 0.0, -0.5, -1.0] },
            _ => return None,
        };
        let frequencies = [31.0, 62.0, 125.0, 250.0, 500.0, 1_000.0, 2_000.0, 4_000.0, 8_000.0, 16_000.0];
        for index in 0..10 {
            settings.bands[index] = EqBand {
                frequency_hz: frequencies[index],
                gain_db: gains[index],
                q: 1.0,
                kind: FilterKind::Peaking,
            };
        }
        Some(settings)
    }
}

impl Default for DspSettings {
    fn default() -> Self {
        Self { enabled: false, bands: [EqBand::FLAT; 10], preamp_db: 0.0, bass_db: 0.0,
            treble_db: 0.0, crossfeed_mix: 0.0, crossfeed_cutoff_hz: 700.0,
            stereo_width: 1.0, compressor_enabled: false, compressor_threshold_db: -12.0,
            compressor_ratio: 3.0, compressor_knee_db: 6.0, compressor_attack_ms: 8.0,
            compressor_release_ms: 120.0, limiter_enabled: false }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DspError { InvalidFormat, InvalidSettings }
impl std::fmt::Display for DspError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", match self { Self::InvalidFormat => "invalid DSP PCM format", Self::InvalidSettings => "DSP settings are outside safe limits" })
    }
}
impl std::error::Error for DspError {}

#[derive(Clone, Copy, Default)]
struct Biquad { b0:f64, b1:f64, b2:f64, a1:f64, a2:f64, z1:f64, z2:f64 }
impl Biquad {
    fn new(kind: FilterKind, rate:f64, freq:f64, gain:f64, q:f64) -> Self {
        let w = 2.0*PI*freq/rate; let c=w.cos(); let s=w.sin();
        let a = 10.0_f64.powf(gain/40.0); let alpha=s/(2.0*q);
        let (b0,b1,b2,a0,a1,a2) = match kind {
            FilterKind::Peaking => (1.0+alpha*a, -2.0*c, 1.0-alpha*a, 1.0+alpha/a, -2.0*c, 1.0-alpha/a),
            FilterKind::LowShelf | FilterKind::HighShelf => {
                let beta=2.0*a.sqrt()*alpha;
                if kind==FilterKind::LowShelf {
                    (a*((a+1.0)-(a-1.0)*c+beta), 2.0*a*((a-1.0)-(a+1.0)*c), a*((a+1.0)-(a-1.0)*c-beta),
                     (a+1.0)+(a-1.0)*c+beta, -2.0*((a-1.0)+(a+1.0)*c), (a+1.0)+(a-1.0)*c-beta)
                } else {
                    (a*((a+1.0)+(a-1.0)*c+beta), -2.0*a*((a-1.0)+(a+1.0)*c), a*((a+1.0)+(a-1.0)*c-beta),
                     (a+1.0)-(a-1.0)*c+beta, 2.0*((a-1.0)-(a+1.0)*c), (a+1.0)-(a-1.0)*c-beta)
                }
            }
        };
        Self { b0:b0/a0, b1:b1/a0, b2:b2/a0, a1:a1/a0, a2:a2/a0, z1:0.0, z2:0.0 }
    }
    #[inline] fn run(&mut self, x:f64)->f64 {
        let y=self.b0*x+self.z1; self.z1=self.b1*x-self.a1*y+self.z2; self.z2=self.b2*x-self.a2*y; y
    }
}

pub struct DspProcessor {
    channels:usize, sample_rate:f64, settings:DspSettings, filters:Vec<Biquad>,
    cross_l:f64, cross_r:f64, comp_env:f64,
}
impl DspProcessor {
    pub fn new(settings:DspSettings, sample_rate_hz:u32, channels:usize)->Result<Self,DspError>{
        if !(8_000..=384_000).contains(&sample_rate_hz) || !(1..=8).contains(&channels) { return Err(DspError::InvalidFormat); }
        if !settings.enabled { return Ok(Self{channels,sample_rate:sample_rate_hz as f64,settings,filters:Vec::new(),cross_l:0.0,cross_r:0.0,comp_env:0.0}); }
        let values=[settings.preamp_db,settings.bass_db,settings.treble_db,settings.crossfeed_mix,settings.crossfeed_cutoff_hz,settings.stereo_width,settings.compressor_threshold_db,settings.compressor_ratio,settings.compressor_knee_db,settings.compressor_attack_ms,settings.compressor_release_ms];
        if values.iter().any(|v|!v.is_finite()) || settings.preamp_db.abs()>18.0 || settings.bass_db.abs()>12.0 || settings.treble_db.abs()>12.0 || !(0.0..=1.0).contains(&settings.crossfeed_mix) || !(20.0..=2000.0).contains(&settings.crossfeed_cutoff_hz) || !(0.0..=1.6).contains(&settings.stereo_width) || !(1.0..=20.0).contains(&settings.compressor_ratio) || !(1.0..=100.0).contains(&settings.compressor_attack_ms) || !(10.0..=1000.0).contains(&settings.compressor_release_ms) { return Err(DspError::InvalidSettings); }
        let rate=sample_rate_hz as f64; let mut filters=Vec::with_capacity(channels*12);
        for _ in 0..channels {
            filters.push(Biquad::new(FilterKind::LowShelf,rate,110.0,settings.bass_db,0.707));
            filters.push(Biquad::new(FilterKind::HighShelf,rate,8000.0,settings.treble_db,0.707));
            for band in settings.bands {
                if !band.frequency_hz.is_finite() || !band.gain_db.is_finite() || !band.q.is_finite() || !(20.0..=(rate*0.49).min(20_000.0)).contains(&band.frequency_hz) || band.gain_db.abs()>12.0 || !(0.3..=10.0).contains(&band.q) { return Err(DspError::InvalidSettings); }
                filters.push(Biquad::new(band.kind,rate,band.frequency_hz,band.gain_db,band.q));
            }
        }
        Ok(Self{channels,sample_rate:rate,settings,filters,cross_l:0.0,cross_r:0.0,comp_env:0.0})
    }
    /// Processes interleaved normalized f64 PCM in place. No allocation occurs.
    pub fn process(&mut self, samples:&mut [f64])->Result<(),DspError>{
        if samples.len()%self.channels!=0 || samples.iter().any(|x|!x.is_finite()) { return Err(DspError::InvalidFormat); }
        if !self.settings.enabled { return Ok(()); }
        let gain=10.0_f64.powf(self.settings.preamp_db/20.0);
        let alpha=1.0-(-2.0*PI*self.settings.crossfeed_cutoff_hz/self.sample_rate).exp();
        let attack=1.0-(-1.0/(self.settings.compressor_attack_ms*self.sample_rate/1000.0)).exp();
        let release=1.0-(-1.0/(self.settings.compressor_release_ms*self.sample_rate/1000.0)).exp();
        for frame in samples.chunks_exact_mut(self.channels) {
            for (ch,x) in frame.iter_mut().enumerate() {
                let base=ch*12; let mut y=*x*gain;
                for f in 0..12 { y=self.filters[base+f].run(y); }
                *x=y;
            }
            if self.channels>=2 {
                let l=frame[0]; let r=frame[1];
                self.cross_l+=alpha*(l-self.cross_l); self.cross_r+=alpha*(r-self.cross_r);
                let mix=self.settings.crossfeed_mix;
                let l=l*(1.0-mix*0.5)+self.cross_r*mix; let r=r*(1.0-mix*0.5)+self.cross_l*mix;
                let mid=(l+r)*0.5; let side=(l-r)*0.5*self.settings.stereo_width;
                frame[0]=mid+side; frame[1]=mid-side;
            }
            if self.settings.compressor_enabled {
                let peak=frame.iter().fold(0.0_f64,|p,x|p.max(x.abs()));
                let coeff=if peak>self.comp_env {attack}else{release}; self.comp_env+=coeff*(peak-self.comp_env);
                let db=20.0*self.comp_env.max(1e-9).log10(); let over=db-self.settings.compressor_threshold_db;
                let slope=1.0-1.0/self.settings.compressor_ratio; let knee=self.settings.compressor_knee_db;
                let reduction=if knee<=0.1 {over.max(0.0)*slope} else if over<=-knee/2.0 {0.0} else if over>=knee/2.0 {over*slope} else {slope*(over+knee/2.0).powi(2)/(2.0*knee)};
                let g=10.0_f64.powf(-reduction/20.0); for x in frame.iter_mut(){*x*=g;}
            }
            if self.settings.limiter_enabled { for x in frame.iter_mut() { let a=x.abs(); if a>0.85 { *x=x.signum()*(0.85+0.15*((a-0.85)/0.15).tanh()); } } }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn disabled_is_exact_identity(){let mut p=DspProcessor::new(DspSettings::default(),48_000,2).unwrap();let mut x=[-1.0,0.25,0.5,-0.5];p.process(&mut x).unwrap();assert_eq!(x,[-1.0,0.25,0.5,-0.5]);}
    #[test] fn enabled_flat_is_finite_and_near_identity(){let mut s=DspSettings::default();s.enabled=true;let mut p=DspProcessor::new(s,48_000,2).unwrap();let mut x=[0.25,-0.25,0.5,-0.5];p.process(&mut x).unwrap();assert!(x.iter().all(|v|v.is_finite()));for (a,b) in x.iter().zip([0.25,-0.25,0.5,-0.5]){assert!((a-b).abs()<1e-8);}}
    #[test] fn rejects_non_frame_aligned_and_invalid_settings(){let mut p=DspProcessor::new(DspSettings::default(),48_000,2).unwrap();assert_eq!(p.process(&mut [0.0]),Err(DspError::InvalidFormat));let mut s=DspSettings::default();s.enabled=true;s.stereo_width=9.0;assert!(matches!(DspProcessor::new(s,48_000,2),Err(DspError::InvalidSettings)));}
    #[test] fn built_in_profiles_are_bounded_and_include_headroom(){
        assert!(DspSettings::preset(4).is_none());
        assert!(!DspSettings::preset(0).unwrap().enabled);
        for id in 1..=3 {
            let settings=DspSettings::preset(id).unwrap();
            assert!(settings.enabled);
            assert!(settings.preamp_db < 0.0);
            assert!(settings.bands.iter().all(|band| band.gain_db.abs() <= 2.0));
        }
    }
    #[test] fn limiter_bounds_large_peaks(){
        let mut settings=DspSettings::default(); settings.enabled=true; settings.limiter_enabled=true;
        let mut processor=DspProcessor::new(settings,48_000,2).unwrap();
        let mut samples=[2.0,-2.0];
        processor.process(&mut samples).unwrap();
        assert!(samples.iter().all(|sample| sample.abs() <= 1.0));
    }
    #[test] fn bass_profile_processes_a_bounded_stereo_block(){
        let settings=DspSettings::preset(1).unwrap();
        let mut processor=DspProcessor::new(settings,48_000,2).unwrap();
        let mut samples=Vec::with_capacity(2048);
        for frame in 0..1024 {
            let value=(2.0*PI*125.0*frame as f64/48_000.0).sin()*0.25;
            samples.extend_from_slice(&[value,value]);
        }
        let original=samples.clone();
        processor.process(&mut samples).unwrap();
        assert!(samples.iter().all(|sample| sample.is_finite() && sample.abs() <= 1.0));
        assert!(samples.iter().zip(original).any(|(processed, source)| (processed-source).abs() > 1e-6));
    }
}