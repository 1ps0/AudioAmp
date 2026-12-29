use audio_amp_core::engine::{CEILING, Engine, InputBuffer, Layout, OutputBuffer};
use audio_amp_core::limiter::Limiter;
use std::f64::consts::PI;

const RATE: f64 = 48_000.0;

fn engine(slots: usize) -> Engine {
    Engine::new(
        RATE,
        Layout {
            slots,
            first_tap_buffer: 0,
            left: 0,
            right: 1,
        },
    )
}

fn sine(frequency: f64, amplitude: f64, phase: f64, frames: usize) -> Vec<f32> {
    (0..frames)
        .flat_map(|n| {
            let x = (amplitude * (2.0 * PI * frequency * n as f64 / RATE + phase).sin()) as f32;
            [x, x]
        })
        .collect()
}

fn run(engine: &Engine, inputs: &[&[f32]]) -> Vec<f32> {
    let mut output = vec![0.0; inputs[0].len()];
    for (block, out) in output.chunks_mut(1024).enumerate() {
        let at = block * 1024;
        let ins: Vec<_> = inputs
            .iter()
            .map(|i| InputBuffer {
                samples: &i[at..at + out.len()],
                channels: 2,
            })
            .collect();
        unsafe {
            engine.render(
                &ins,
                &mut [OutputBuffer {
                    samples: out,
                    channels: 2,
                }],
            )
        };
    }
    output
}

fn left(stereo: &[f32]) -> Vec<f64> {
    stereo.iter().step_by(2).map(|x| *x as f64).collect()
}

/// Independent, longer reconstruction filter than the limiter uses.
fn true_peak(x: &[f64]) -> f64 {
    let half = 32i64;
    let mut peak = 0.0f64;
    for n in half..x.len() as i64 - half {
        for step in 0..16 {
            let f = step as f64 / 16.0;
            let mut y = 0.0;
            for k in -half + 1..=half {
                let d = f - k as f64;
                let s = if d == 0.0 {
                    1.0
                } else {
                    (PI * d).sin() / (PI * d)
                };
                y += x[(n + k) as usize] * s * (0.5 + 0.5 * (PI * d / half as f64).cos());
            }
            peak = peak.max(y.abs());
        }
    }
    peak
}

fn amplitude(x: &[f64], frequency: f64) -> f64 {
    let n = x.len() as f64;
    let (mut re, mut im, mut total) = (0.0, 0.0, 0.0);
    for (i, v) in x.iter().enumerate() {
        let w = 0.5 - 0.5 * (2.0 * PI * i as f64 / n).cos();
        let a = 2.0 * PI * frequency * i as f64 / RATE;
        re += v * w * a.cos();
        im += v * w * a.sin();
        total += w;
    }
    2.0 * (re * re + im * im).sqrt() / total
}

fn decibels(ratio: f64) -> f64 {
    20.0 * ratio.log10()
}

#[test]
fn unity_gain_is_bit_exact_even_at_full_scale() {
    let engine = engine(1);
    let input = sine(997.0, 1.0, 0.3, 48_000);
    let output = run(&engine, &[&input]);
    let delay = Limiter::new(RATE).delay() * 2;
    assert_eq!(output[delay..], input[..input.len() - delay]);
}

#[test]
fn boost_below_the_ceiling_is_exactly_linear() {
    let mut engine = engine(1);
    engine.set_gain(0, 2.0);
    engine.snap_gains();
    let input = sine(997.0, 0.25, 0.3, 48_000);
    let output = run(&engine, &[&input]);
    let delay = Limiter::new(RATE).delay() * 2;
    for (out, original) in output[delay..].iter().zip(&input) {
        assert_eq!(*out, original * 2.0);
    }
}

#[test]
fn limiter_holds_true_peak_ceiling() {
    let mut worst = f64::MIN;
    for (frequency, phase) in [
        (60.0, 0.0),
        (997.0, 0.3),
        (12_000.0, PI / 4.0),
        (15_000.0, 0.2),
        (18_000.0, 0.7),
    ] {
        let mut engine = engine(1);
        engine.set_maximum(4.0);
        engine.set_gain(0, 4.0);
        engine.snap_gains();
        let mut input = vec![0.0; 2_000];
        input.extend(sine(frequency, 0.95, phase, 6_000));
        let peak = true_peak(&left(&run(&engine, &[&input])));
        println!("{frequency} Hz: {:.2} dBTP", decibels(peak));
        worst = worst.max(peak);
    }
    assert!(worst < 1.0, "true peak {:.2} dBTP", decibels(worst));
}

#[test]
fn limiter_holds_sample_ceiling_on_noise_bursts() {
    let mut engine = engine(2);
    engine.set_maximum(4.0);
    engine.set_gain(0, 4.0);
    engine.set_gain(1, 3.0);
    engine.snap_gains();
    let mut seed = 1u32;
    let mut noise = |n: usize| -> Vec<f32> {
        (0..n)
            .map(|i| {
                seed ^= seed << 13;
                seed ^= seed >> 17;
                seed ^= seed << 5;
                let loud = (i / 5_000) % 2 == 0;
                (seed as f32 / u32::MAX as f32 * 2.0 - 1.0) * if loud { 1.0 } else { 0.01 }
            })
            .collect()
    };
    let (a, b) = (noise(96_000), noise(96_000));
    let peak = run(&engine, &[&a, &b])
        .iter()
        .fold(0.0f32, |p, x| p.max(x.abs()));
    assert!(peak <= CEILING * 1.0001, "peak {peak}");
}

#[test]
fn limiting_near_nyquist_does_not_fold_audible_aliases() {
    let mut engine = engine(1);
    engine.set_gain(0, 2.0);
    engine.snap_gains();
    let output = left(&run(&engine, &[&sine(15_000.0, 0.9, 0.2, 96_000)]));
    let settled = &output[48_000..];
    let fundamental = amplitude(settled, 15_000.0);
    // Clipping would fold the 3rd harmonic (45 kHz) to 3 kHz and the 5th (75 kHz) to 21 kHz.
    for alias in [3_000.0, 21_000.0] {
        let level = decibels(amplitude(settled, alias) / fundamental);
        println!("alias at {alias} Hz: {level:.1} dB");
        assert!(level < -90.0);
    }
}

#[test]
fn steady_limiting_keeps_harmonic_distortion_low() {
    for (frequency, allowed) in [(50.0, -45.0), (1_000.0, -70.0)] {
        let mut engine = engine(1);
        engine.set_gain(0, 2.0);
        engine.snap_gains();
        let output = left(&run(&engine, &[&sine(frequency, 0.9, 0.0, 96_000)]));
        let settled = &output[48_000..];
        let fundamental = amplitude(settled, frequency);
        let harmonics: f64 = (2..=9)
            .map(|h| amplitude(settled, frequency * h as f64).powi(2))
            .sum::<f64>()
            .sqrt();
        let level = decibels(harmonics / fundamental);
        println!("{frequency} Hz harmonic distortion: {level:.1} dB");
        assert!(level < allowed);
    }
}

#[test]
fn gain_changes_have_no_steps() {
    let engine = engine(1);
    let input = vec![0.4f32; 96_000];
    run(&engine, &[&input]);
    engine.set_gain(0, 0.0);
    let output = left(&run(&engine, &[&input]));
    let largest = output
        .windows(2)
        .map(|w| (w[1] - w[0]).abs())
        .fold(0.0, f64::max);
    assert!(largest < 0.001, "step {largest}");
    assert_eq!(*output.last().unwrap(), 0.0);
}

#[test]
fn combined_app_and_master_gain_respects_the_maximum() {
    let mut engine = engine(1);
    engine.set_maximum(2.0);
    engine.set_gain(0, 2.0);
    engine.set_master(2.0);
    engine.snap_gains();
    let output = run(&engine, &[&vec![0.1f32; 9_600]]);
    assert!((output.last().unwrap() - 0.2).abs() < 1e-6);
}

#[test]
fn invalid_samples_do_not_poison_the_output() {
    let engine = engine(1);
    let mut input = vec![0.1f32; 9_600];
    input[100] = f32::NAN;
    input[201] = f32::INFINITY;
    let output = run(&engine, &[&input]);
    assert!(output.iter().all(|x| x.is_finite()));
    assert_eq!(*output.last().unwrap(), 0.1);
}

#[test]
fn renders_much_faster_than_real_time() {
    let mut engine = engine(4);
    engine.set_gain(0, 2.0);
    engine.snap_gains();
    let input = sine(997.0, 0.5, 0.0, 480_000);
    let start = std::time::Instant::now();
    run(&engine, &[&input, &input, &input, &input]);
    let load = start.elapsed().as_secs_f64() / 10.0 * 100.0;
    println!("load: {load:.2}% of one core for 4 boosted apps");
    assert!(load < 20.0);
}
