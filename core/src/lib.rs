pub mod engine;
pub mod limiter;

use engine::{Engine, InputBuffer, Layout, MAX_SLOTS, Meters, OutputBuffer};
use std::ffi::c_void;
use std::slice;

#[repr(C)]
pub struct AudioBuffer {
    channels: u32,
    byte_size: u32,
    data: *mut c_void,
}

#[repr(C)]
pub struct AudioBufferList {
    count: u32,
    buffers: [AudioBuffer; 1],
}

const MAX_OUTPUT_BUFFERS: usize = 64;

unsafe fn buffers<'a>(list: *const AudioBufferList) -> &'a [AudioBuffer] {
    if list.is_null() {
        return &[];
    }
    unsafe {
        let first = (&raw const (*list).buffers).cast::<AudioBuffer>();
        slice::from_raw_parts(first, (*list).count as usize)
    }
}

fn sample_count(buffer: &AudioBuffer) -> usize {
    if buffer.data.is_null() {
        0
    } else {
        buffer.byte_size as usize / size_of::<f32>()
    }
}

/// Returns null when the layout is unsupported.
#[unsafe(no_mangle)]
pub extern "C" fn amp_engine_create(
    sample_rate: f64,
    slots: u32,
    first_tap_buffer: u32,
    left: u32,
    right: u32,
) -> *mut Engine {
    let valid_rate = sample_rate.is_finite() && (8_000.0..=768_000.0).contains(&sample_rate);
    if !valid_rate || slots == 0 || slots as usize > MAX_SLOTS {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Engine::new(
        sample_rate,
        Layout {
            slots: slots as usize,
            first_tap_buffer: first_tap_buffer as usize,
            left: left as usize,
            right: right as usize,
        },
    )))
}

/// # Safety
/// `engine` must come from `amp_engine_create`, and its IOProc must already be destroyed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_engine_destroy(engine: *mut Engine) {
    if !engine.is_null() {
        drop(unsafe { Box::from_raw(engine) });
    }
}

/// # Safety
/// `engine` must be live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_engine_set_gain(engine: *const Engine, slot: u32, gain: f32) {
    unsafe { &*engine }.set_gain(slot as usize, gain);
}

/// # Safety
/// `engine` must be live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_engine_set_master(engine: *const Engine, gain: f32) {
    unsafe { &*engine }.set_master(gain);
}

/// # Safety
/// `engine` must be live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_engine_set_maximum(engine: *const Engine, gain: f32) {
    unsafe { &*engine }.set_maximum(gain);
}

/// # Safety
/// `engine` must be live and its IOProc must not be running.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_engine_snap_gains(engine: *mut Engine) {
    unsafe { &mut *engine }.snap_gains();
}

/// # Safety
/// `engine` must be live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_engine_take_meters(engine: *const Engine) -> Meters {
    unsafe { &*engine }.take_meters()
}

/// An `AudioDeviceIOProc`. `client` is the engine.
///
/// # Safety
/// Called by Core Audio with valid Float32 buffer lists.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amp_io_proc(
    _device: u32,
    _now: *const c_void,
    input: *const AudioBufferList,
    _input_time: *const c_void,
    output: *mut AudioBufferList,
    _output_time: *const c_void,
    client: *mut c_void,
) -> i32 {
    if client.is_null() {
        return 0;
    }
    let engine = unsafe { &*client.cast_const().cast::<Engine>() };

    let mut inputs = [const {
        InputBuffer {
            samples: &[],
            channels: 0,
        }
    }; MAX_SLOTS];
    let taps = unsafe { buffers(input) }
        .iter()
        .skip(engine.first_tap_buffer());
    for (slot, buffer) in inputs[..engine.slots()].iter_mut().zip(taps) {
        let count = sample_count(buffer);
        if count > 0 {
            slot.samples = unsafe { slice::from_raw_parts(buffer.data.cast::<f32>(), count) };
            slot.channels = buffer.channels as usize;
        }
    }

    let raw_outputs = unsafe { buffers(output.cast_const()) };
    let mut outputs: [OutputBuffer; MAX_OUTPUT_BUFFERS] = std::array::from_fn(|_| OutputBuffer {
        samples: &mut [],
        channels: 0,
    });
    let used = raw_outputs.len().min(MAX_OUTPUT_BUFFERS);
    for (slot, buffer) in outputs.iter_mut().zip(raw_outputs) {
        let count = sample_count(buffer);
        if count > 0 {
            slot.samples = unsafe { slice::from_raw_parts_mut(buffer.data.cast::<f32>(), count) };
            slot.channels = buffer.channels as usize;
        }
    }

    unsafe { engine.render(&inputs[..engine.slots()], &mut outputs[..used]) };
    0
}
