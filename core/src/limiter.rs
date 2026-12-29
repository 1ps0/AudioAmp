use std::f64::consts::PI;

const TAPS: usize = 16;
const HALF: usize = TAPS / 2;
const PHASES: usize = 3;
const LOOKAHEAD_SECONDS: f64 = 0.002;
const RELEASE_SECONDS: f64 = 0.2;

/// Stereo-linked lookahead limiter that detects peaks between samples at 4x resolution.
pub struct Limiter {
    window: usize,
    delay: usize,
    release: f32,
    kernels: [[f32; TAPS]; PHASES],
    recent: [[f32; TAPS * 2]; 2],
    recent_at: usize,
    line: Vec<[f32; 2]>,
    line_at: usize,
    minimum: SlidingMinimum,
    held: f32,
    averaged: Vec<f32>,
    average_at: usize,
    sum: f64,
}

impl Limiter {
    pub fn new(sample_rate: f64) -> Self {
        let window = ((sample_rate * LOOKAHEAD_SECONDS).round() as usize).max(1);
        let delay = window + HALF - 1;
        Self {
            window,
            delay,
            release: (1.0 - (-1.0 / (sample_rate * RELEASE_SECONDS)).exp()) as f32,
            kernels: interpolation_kernels(),
            recent: [[0.0; TAPS * 2]; 2],
            recent_at: 0,
            line: vec![[0.0; 2]; delay + 1],
            line_at: 0,
            minimum: SlidingMinimum::new(window + 1),
            held: 1.0,
            averaged: vec![1.0; window],
            average_at: 0,
            sum: window as f64,
        }
    }

    pub fn delay(&self) -> usize {
        self.delay
    }

    /// Returns the delayed frame and the gain applied to it. No ceiling means unity gain.
    #[inline]
    pub fn process(&mut self, frame: [f32; 2], ceiling: Option<f32>) -> ([f32; 2], f32) {
        self.remember(frame);
        let needed = match ceiling {
            Some(limit) => {
                let peak = self.peak();
                if peak > limit { limit / peak } else { 1.0 }
            }
            None => 1.0,
        };

        let floor = self.minimum.push(needed);
        if floor <= self.held {
            self.held = floor;
        } else {
            self.held += (floor - self.held) * self.release;
            if floor - self.held < 1e-6 {
                self.held = floor;
            }
        }

        self.sum += self.held as f64 - self.averaged[self.average_at] as f64;
        self.averaged[self.average_at] = self.held;
        self.average_at = (self.average_at + 1) % self.window;
        let gain = (self.sum / self.window as f64) as f32;

        self.line[self.line_at] = frame;
        self.line_at = (self.line_at + 1) % self.line.len();
        let delayed = self.line[self.line_at];
        ([delayed[0] * gain, delayed[1] * gain], gain)
    }

    // Each sample is stored twice so the newest TAPS samples are always contiguous.
    #[inline]
    fn remember(&mut self, frame: [f32; 2]) {
        self.recent_at = (self.recent_at + TAPS - 1) % TAPS;
        for (history, sample) in self.recent.iter_mut().zip(frame) {
            history[self.recent_at] = sample;
            history[self.recent_at + TAPS] = sample;
        }
    }

    #[inline]
    fn peak(&self) -> f32 {
        let mut peak = 0.0f32;
        for history in &self.recent {
            let newest_first = &history[self.recent_at..self.recent_at + TAPS];
            peak = peak
                .max(newest_first[HALF].abs())
                .max(newest_first[HALF - 1].abs());
            for kernel in &self.kernels {
                let value: f32 = kernel.iter().zip(newest_first).map(|(k, x)| k * x).sum();
                peak = peak.max(value.abs());
            }
        }
        peak
    }
}

fn interpolation_kernels() -> [[f32; TAPS]; PHASES] {
    let mut kernels = [[0.0; TAPS]; PHASES];
    for (phase, kernel) in kernels.iter_mut().enumerate() {
        let fraction = (phase + 1) as f64 / (PHASES + 1) as f64;
        let mut weights = [0.0f64; TAPS];
        for (i, weight) in weights.iter_mut().enumerate() {
            let distance = i as f64 - HALF as f64 + fraction;
            let sinc = (PI * distance).sin() / (PI * distance);
            *weight = sinc * (PI * distance / TAPS as f64).cos();
        }
        let total: f64 = weights.iter().sum();
        for (k, weight) in kernel.iter_mut().zip(weights) {
            *k = (weight / total) as f32;
        }
    }
    kernels
}

/// Fixed-capacity monotonic queue: the minimum of the last `length` values in O(1) amortized.
struct SlidingMinimum {
    length: u64,
    entries: Vec<(u64, f32)>,
    head: usize,
    count: usize,
    now: u64,
}

impl SlidingMinimum {
    fn new(length: usize) -> Self {
        Self {
            length: length as u64,
            entries: vec![(0, 1.0); length + 1],
            head: 0,
            count: 0,
            now: 0,
        }
    }

    #[inline]
    fn push(&mut self, value: f32) -> f32 {
        let capacity = self.entries.len();
        while self.count > 0 && self.entries[(self.head + self.count - 1) % capacity].1 >= value {
            self.count -= 1;
        }
        self.entries[(self.head + self.count) % capacity] = (self.now, value);
        self.count += 1;
        if self.entries[self.head].0 + self.length <= self.now {
            self.head = (self.head + 1) % capacity;
            self.count -= 1;
        }
        self.now += 1;
        self.entries[self.head].1
    }
}
