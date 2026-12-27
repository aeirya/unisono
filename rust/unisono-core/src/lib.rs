use std::slice;

const MIN_FREQUENCY: f64 = 55.0;
const MAX_FREQUENCY: f64 = 1_200.0;
const MIN_RMS: f64 = 0.0004;
const MAX_NORMALIZED_DIFFERENCE: f64 = 0.30;
const FLOOR_DBFS: f64 = -90.0;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct UnisonoInputLevel {
    pub rms_dbfs: f64,
    pub peak_dbfs: f64,
    // 0 quiet, 1 good, 2 high, 3 near clipping
    pub range: i32,
}

fn decibels(amplitude: f64) -> f64 {
    if amplitude <= 0.0 { FLOOR_DBFS } else { (20.0 * amplitude.log10()).clamp(FLOOR_DBFS, 0.0) }
}

pub fn input_level(samples: &[f32]) -> Option<UnisonoInputLevel> {
    if samples.is_empty() || samples.iter().any(|sample| !sample.is_finite()) { return None; }
    let mut energy = 0.0;
    let mut peak: f64 = 0.0;
    for &sample in samples {
        let magnitude = f64::from(sample).abs();
        energy += magnitude * magnitude;
        peak = peak.max(magnitude);
    }
    let rms_dbfs = decibels((energy / samples.len() as f64).sqrt());
    let peak_dbfs = decibels(peak);
    let range = if peak_dbfs >= -0.1 { 3 } else if peak_dbfs >= -3.0 { 2 } else if rms_dbfs < -44.0 { 0 } else { 1 };
    Some(UnisonoInputLevel { rms_dbfs, peak_dbfs, range })
}

pub fn estimate_pitch(samples: &[f32], sample_rate: f64) -> Option<(f64, f64)> {
    if !sample_rate.is_finite() || sample_rate <= 0.0 || samples.len() < 2_048 { return None; }
    let signal = &samples[samples.len().saturating_sub(8_192)..];
    if signal.iter().any(|sample| !sample.is_finite()) { return None; }
    let mean = signal.iter().map(|&x| f64::from(x)).sum::<f64>() / signal.len() as f64;
    let centered: Vec<f64> = signal.iter().map(|&x| f64::from(x) - mean).collect();
    let rms = (centered.iter().map(|x| x * x).sum::<f64>() / centered.len() as f64).sqrt();
    if rms < MIN_RMS { return None; }

    let min_lag = (sample_rate / MAX_FREQUENCY) as usize;
    let min_lag = min_lag.max(2);
    let max_lag = (sample_rate / MIN_FREQUENCY).ceil() as usize;
    if max_lag <= min_lag + 1 || centered.len() <= max_lag * 2 { return None; }

    let comparison_count = centered.len() - max_lag;
    let mut difference = vec![0.0; max_lag + 1];
    for lag in 1..=max_lag {
        let mut sum = 0.0;
        for i in 0..comparison_count {
            let delta = centered[i] - centered[i + lag];
            sum += delta * delta;
        }
        difference[lag] = sum;
    }
    let mut normalized = vec![1.0; max_lag + 1];
    let mut cumulative = 0.0;
    for lag in 1..=max_lag {
        cumulative += difference[lag];
        if cumulative > 0.0 { normalized[lag] = difference[lag] * lag as f64 / cumulative; }
    }
    let mut lag = min_lag;
    while lag <= max_lag {
        if normalized[lag] < MAX_NORMALIZED_DIFFERENCE {
            while lag < max_lag && normalized[lag + 1] < normalized[lag] { lag += 1; }
            break;
        }
        lag += 1;
    }
    if lag > max_lag || normalized[lag] >= MAX_NORMALIZED_DIFFERENCE { return None; }
    let mut refined_lag = lag as f64;
    if lag > 1 && lag < max_lag {
        let (left, middle, right) = (normalized[lag - 1], normalized[lag], normalized[lag + 1]);
        let curvature = left - 2.0 * middle + right;
        if curvature.abs() > 1e-12 {
            let offset = 0.5 * (left - right) / curvature;
            if offset.abs() <= 1.0 { refined_lag += offset; }
        }
    }
    let frequency = sample_rate / refined_lag;
    if !frequency.is_finite() || !(MIN_FREQUENCY..=MAX_FREQUENCY).contains(&frequency) { return None; }
    Some((frequency, 1.0 - normalized[lag]))
}

pub fn pitch_note(frequency: f64) -> Option<(i32, f64)> {
    if !frequency.is_finite() || frequency <= 0.0 { return None; }
    let semitone = 69.0 + 12.0 * (frequency / 440.0).log2();
    if !semitone.is_finite() || !(0.0..=127.0).contains(&semitone) { return None; }
    let midi = semitone.round() as i32;
    let target = 440.0 * 2.0_f64.powf((midi - 69) as f64 / 12.0);
    Some((midi, 1_200.0 * (frequency / target).log2()))
}

#[no_mangle]
pub unsafe extern "C" fn unisono_estimate_pitch(
    samples: *const f32, count: usize, sample_rate: f64,
    frequency_out: *mut f64, confidence_out: *mut f64,
) -> bool {
    if samples.is_null() || frequency_out.is_null() || confidence_out.is_null() { return false; }
    let Some((frequency, confidence)) = estimate_pitch(slice::from_raw_parts(samples, count), sample_rate) else { return false; };
    *frequency_out = frequency;
    *confidence_out = confidence;
    true
}

#[no_mangle]
pub unsafe extern "C" fn unisono_input_level(samples: *const f32, count: usize, output: *mut UnisonoInputLevel) -> bool {
    if samples.is_null() || output.is_null() { return false; }
    let Some(level) = input_level(slice::from_raw_parts(samples, count)) else { return false; };
    *output = level;
    true
}

#[no_mangle]
pub unsafe extern "C" fn unisono_pitch_note(frequency: f64, midi_out: *mut i32, cents_out: *mut f64) -> bool {
    if midi_out.is_null() || cents_out.is_null() { return false; }
    let Some((midi, cents)) = pitch_note(frequency) else { return false; };
    *midi_out = midi;
    *cents_out = cents;
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(frequency: f64, sample_rate: f64, amplitude: f32) -> Vec<f32> {
        (0..8_192).map(|i| amplitude * (std::f64::consts::TAU * frequency * i as f64 / sample_rate).sin() as f32).collect()
    }

    #[test]
    fn finds_reference_tones_and_rejects_silence() {
        for frequency in [82.41, 110.0, 220.0, 440.0, 880.0] {
            let result = estimate_pitch(&tone(frequency, 44_100.0, 0.3), 44_100.0).unwrap();
            assert!((result.0 - frequency).abs() < 1.0, "{frequency}: {}", result.0);
        }
        assert!(estimate_pitch(&vec![0.0; 8_192], 44_100.0).is_none());
    }

    #[test]
    fn note_and_level_match_swift_contract() {
        assert_eq!(pitch_note(440.0).unwrap().0, 69);
        let level = input_level(&vec![0.5; 8_192]).unwrap();
        assert!((level.rms_dbfs - -6.0206).abs() < 0.01);
        assert_eq!(level.range, 1);
    }
}
