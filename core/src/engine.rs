use crate::limiter::Limiter;
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering::Relaxed};

pub const MAX_SLOTS: usize = 32;
pub const CEILING: f32 = 0.891_250_9;
const HARD_MAX_GAIN: f32 = 4.0;
const GAIN_SMOOTHING_SECONDS: f64 = 0.01;

struct AtomicF32(AtomicU32);

impl AtomicF32 {
    const fn new(value: f32) -> Self {
        Self(AtomicU32::new(value.to_bits()))
    }
    fn get(&self) -> f32 {
        f32::from_bits(self.0.load(Relaxed))
    }
    fn set(&self, value: f32) {
        self.0.store(value.to_bits(), Relaxed)
    }
    fn raise(&self, value: f32) {
        self.0.fetch_max(value.to_bits(), Relaxed);
    }
    fn lower(&self, value: f32) {
        self.0.fetch_min(value.to_bits(), Relaxed);
    }
    fn take(&self, reset: f32) -> f32 {
        f32::from_bits(self.0.swap(reset.to_bits(), Relaxed))
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct Meters {
    pub input_peak: f32,
    pub output_peak: f32,
    pub limiter_gain: f32,
    pub callbacks: u64,
    pub audible_callbacks: u64,
}

pub struct Layout {
    pub slots: usize,
    pub first_tap_buffer: usize,
    pub left: usize,
    pub right: usize,
}

pub struct InputBuffer<'a> {
    pub samples: &'a [f32],
    pub channels: usize,
}

pub struct OutputBuffer<'a> {
    pub samples: &'a mut [f32],
    pub channels: usize,
}

struct RenderState {
    gains: [f32; MAX_SLOTS],
    limiter: Limiter,
}

/// Control threads touch only the atomics; `render` is owned by the single audio thread.
pub struct Engine {
    layout: Layout,
    smoothing: f32,
    targets: [AtomicF32; MAX_SLOTS],
    master: AtomicF32,
    maximum: AtomicF32,
    input_peak: AtomicF32,
    output_peak: AtomicF32,
    limiter_gain: AtomicF32,
    callbacks: AtomicU64,
    audible_callbacks: AtomicU64,
    render: UnsafeCell<RenderState>,
}

unsafe impl Sync for Engine {}

fn sanitize_gain(gain: f32) -> f32 {
    if gain.is_finite() {
        gain.clamp(0.0, HARD_MAX_GAIN)
    } else {
        1.0
    }
}

impl Engine {
    pub fn new(sample_rate: f64, layout: Layout) -> Self {
        Self {
            layout,
            smoothing: (1.0 - (-1.0 / (sample_rate * GAIN_SMOOTHING_SECONDS)).exp()) as f32,
            targets: [const { AtomicF32::new(1.0) }; MAX_SLOTS],
            master: AtomicF32::new(1.0),
            maximum: AtomicF32::new(2.0),
            input_peak: AtomicF32::new(0.0),
            output_peak: AtomicF32::new(0.0),
            limiter_gain: AtomicF32::new(1.0),
            callbacks: AtomicU64::new(0),
            audible_callbacks: AtomicU64::new(0),
            render: UnsafeCell::new(RenderState {
                gains: [1.0; MAX_SLOTS],
                limiter: Limiter::new(sample_rate),
            }),
        }
    }

    pub fn first_tap_buffer(&self) -> usize {
        self.layout.first_tap_buffer
    }

    pub fn slots(&self) -> usize {
        self.layout.slots
    }

    pub fn set_gain(&self, slot: usize, gain: f32) {
        if let Some(target) = self.targets.get(slot) {
            target.set(sanitize_gain(gain));
        }
    }

    pub fn set_master(&self, gain: f32) {
        self.master.set(sanitize_gain(gain));
    }

    pub fn set_maximum(&self, gain: f32) {
        self.maximum.set(sanitize_gain(gain).max(1.0));
    }

    fn target(&self, slot: usize) -> f32 {
        (self.targets[slot].get() * self.master.get()).min(self.maximum.get())
    }

    /// Jumps to the current targets instead of ramping. Call before audio starts.
    pub fn snap_gains(&mut self) {
        for slot in 0..self.layout.slots {
            let target = self.target(slot);
            self.render.get_mut().gains[slot] = target;
        }
    }

    pub fn take_meters(&self) -> Meters {
        Meters {
            input_peak: self.input_peak.take(0.0),
            output_peak: self.output_peak.take(0.0),
            limiter_gain: self.limiter_gain.take(1.0),
            callbacks: self.callbacks.load(Relaxed),
            audible_callbacks: self.audible_callbacks.load(Relaxed),
        }
    }

    /// # Safety
    /// Only one thread may call this at a time.
    pub unsafe fn render(&self, inputs: &[InputBuffer], outputs: &mut [OutputBuffer]) {
        let state = unsafe { &mut *self.render.get() };
        let frames = outputs
            .iter()
            .filter(|b| b.channels > 0)
            .map(|b| b.samples.len() / b.channels)
            .min()
            .unwrap_or(0);
        let mut targets = [1.0f32; MAX_SLOTS];
        for (slot, target) in targets.iter_mut().enumerate().take(inputs.len()) {
            *target = self.target(slot);
        }

        let mut input_peak = 0.0f32;
        let mut output_peak = 0.0f32;
        let mut limiter_gain = 1.0f32;

        for frame in 0..frames {
            let mut mix = [0.0f32; 2];
            let mut boosting = false;
            for (slot, input) in inputs.iter().enumerate() {
                let gain = &mut state.gains[slot];
                *gain += (targets[slot] - *gain) * self.smoothing;
                if (targets[slot] - *gain).abs() < 1e-5 {
                    *gain = targets[slot];
                }
                boosting |= *gain > 1.0;

                let at = frame * input.channels;
                if input.channels == 0 || at + input.channels > input.samples.len() {
                    continue;
                }
                let left = finite(input.samples[at]);
                let right = finite(input.samples[at + usize::from(input.channels > 1)]);
                input_peak = input_peak.max(left.abs()).max(right.abs());
                mix[0] += left * *gain;
                mix[1] += right * *gain;
            }

            let (out, gain) = state.limiter.process(mix, boosting.then_some(CEILING));
            limiter_gain = limiter_gain.min(gain);
            output_peak = output_peak.max(out[0].abs()).max(out[1].abs());
            self.write(outputs, frame, out);
        }

        self.input_peak.raise(input_peak);
        self.output_peak.raise(output_peak);
        self.limiter_gain.lower(limiter_gain);
        self.callbacks.fetch_add(1, Relaxed);
        if input_peak > 0.0 {
            self.audible_callbacks.fetch_add(1, Relaxed);
        }
    }

    #[inline]
    fn write(&self, outputs: &mut [OutputBuffer], frame: usize, out: [f32; 2]) {
        let mono = self.layout.left == self.layout.right;
        let mut first = 0;
        for buffer in outputs {
            let at = frame * buffer.channels;
            for (offset, sample) in buffer.samples[at..at + buffer.channels]
                .iter_mut()
                .enumerate()
            {
                let channel = first + offset;
                *sample = if channel == self.layout.left {
                    if mono {
                        (out[0] + out[1]) * 0.5
                    } else {
                        out[0]
                    }
                } else if channel == self.layout.right {
                    out[1]
                } else {
                    0.0
                };
            }
            first += buffer.channels;
        }
    }
}

#[inline]
fn finite(sample: f32) -> f32 {
    if sample.is_finite() { sample } else { 0.0 }
}
