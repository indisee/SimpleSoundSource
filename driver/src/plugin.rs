//! The `AudioServerPlugInDriverInterface` implementation: COM plumbing,
//! device lifecycle and I/O. Property values live in `properties`.
//!
//! No entry point can unwind into the host: a panic in an `extern "C"`
//! function aborts, and the crate is built with `panic = "abort"`.

// The SDK's constant names appear in match patterns.
#![allow(non_upper_case_globals)]

use std::ffi::c_void;
use std::ptr;
use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicU32, AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, OnceLock, PoisonError};

use crate::clock;
use crate::config::{DEVICES, DeviceConfig};
use crate::properties;
use crate::ring::LoopBuffer;
use crate::sys::*;

/// The one device of this version.
pub(crate) const DEVICE: &DeviceConfig = &DEVICES[0];

pub(crate) const PLUGIN_ID: AudioObjectID = kAudioObjectPlugInObject;
pub(crate) const DEVICE_ID: AudioObjectID = 2;
pub(crate) const INPUT_STREAM_ID: AudioObjectID = 3;
pub(crate) const OUTPUT_STREAM_ID: AudioObjectID = 4;

pub(crate) const BAD_OBJECT: OSStatus = kAudioHardwareBadObjectError as OSStatus;
pub(crate) const BAD_SIZE: OSStatus = kAudioHardwareBadPropertySizeError as OSStatus;
pub(crate) const ILLEGAL: OSStatus = kAudioHardwareIllegalOperationError as OSStatus;
pub(crate) const UNKNOWN_PROPERTY: OSStatus = kAudioHardwareUnknownPropertyError as OSStatus;
pub(crate) const UNSUPPORTED: OSStatus = kAudioHardwareUnsupportedOperationError as OSStatus;
pub(crate) const UNSUPPORTED_FORMAT: OSStatus = kAudioDeviceUnsupportedFormatError as OSStatus;

/// `E_NOINTERFACE` from CFPlugInCOM.h, a macro bindgen does not translate.
const NO_INTERFACE: HRESULT = 0x8000_0004_u32 as HRESULT;

// The UUID macros of the SDK, in the byte order of `CFUUIDBytes`.
const PLUGIN_TYPE_UUID: u128 = 0x443ABAB8_E7B3_491A_B985_BEB9187030DB;
const DRIVER_INTERFACE_UUID: u128 = 0xEEA5773D_CC43_49F1_8E00_8F96E7D23B17;
const IUNKNOWN_UUID: u128 = 0x00000000_0000_0000_C000_000000000046;

/// Everything that changes while the plug-in runs.
///
/// Fields read on the I/O path are atomics. They change only while no I/O is
/// running, so they need no ordering among themselves.
pub(crate) struct State {
    ref_count: AtomicU32,
    host: AtomicPtr<AudioServerPlugInHostInterface>,
    timebase: mach_timebase_info,
    /// Clients that started I/O and have not stopped it.
    running_clients: Mutex<u32>,
    /// Bits of an `f64`.
    sample_rate: AtomicU64,
    /// Bits of an `f64`; follows `sample_rate`.
    host_ticks_per_period: AtomicU64,
    /// Host time of sample 0.
    anchor_host: AtomicU64,
    pub(crate) input_active: AtomicBool,
    pub(crate) output_active: AtomicBool,
    buffer: LoopBuffer,
}

impl State {
    fn new() -> Self {
        let mut timebase = mach_timebase_info { numer: 1, denom: 1 };
        // SAFETY: the pointer is valid for the call.
        unsafe { mach_timebase_info(&mut timebase) };
        let state = Self {
            ref_count: AtomicU32::new(0),
            host: AtomicPtr::new(ptr::null_mut()),
            timebase,
            running_clients: Mutex::new(0),
            sample_rate: AtomicU64::new(0),
            host_ticks_per_period: AtomicU64::new(0),
            anchor_host: AtomicU64::new(0),
            input_active: AtomicBool::new(true),
            output_active: AtomicBool::new(true),
            buffer: LoopBuffer::new(DEVICE.buffer_frames, DEVICE.channels),
        };
        state.set_sample_rate(DEVICE.sample_rates[0]);
        state
    }

    pub(crate) fn sample_rate(&self) -> f64 {
        f64::from_bits(self.sample_rate.load(Ordering::Relaxed))
    }

    pub(crate) fn is_running(&self) -> bool {
        *self.running_clients() > 0
    }

    pub(crate) fn host(&self) -> Option<&AudioServerPlugInHostInterface> {
        // SAFETY: the host keeps its interface valid for the plug-in's life.
        unsafe { self.host.load(Ordering::Acquire).as_ref() }
    }

    fn running_clients(&self) -> MutexGuard<'_, u32> {
        self.running_clients
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn set_sample_rate(&self, rate: f64) {
        let ticks = clock::host_ticks_per_period(
            rate,
            DEVICE.zero_timestamp_period,
            self.timebase.numer,
            self.timebase.denom,
        );
        self.sample_rate.store(rate.to_bits(), Ordering::Relaxed);
        self.host_ticks_per_period
            .store(ticks.to_bits(), Ordering::Relaxed);
    }

    /// Start a new timeline at the current host time. Only while no I/O is
    /// running: `LoopBuffer::clear` must not overlap a read or a write.
    fn restart_timeline(&self) {
        self.buffer.clear();
        self.anchor_host.store(host_now(), Ordering::Relaxed);
    }
}

fn host_now() -> u64 {
    // SAFETY: no preconditions.
    unsafe { mach_absolute_time() }
}

/// Lets immutable statics hold raw pointers.
#[repr(transparent)]
struct Shared<T>(T);
// SAFETY: used only for data that is never written after compile time.
unsafe impl<T> Sync for Shared<T> {}

static INTERFACE: Shared<AudioServerPlugInDriverInterface> =
    Shared(AudioServerPlugInDriverInterface {
        _reserved: ptr::null_mut(),
        QueryInterface: Some(query_interface),
        AddRef: Some(add_ref),
        Release: Some(release),
        Initialize: Some(initialize),
        CreateDevice: Some(create_device),
        DestroyDevice: Some(destroy_device),
        AddDeviceClient: Some(add_device_client),
        RemoveDeviceClient: Some(remove_device_client),
        PerformDeviceConfigurationChange: Some(perform_device_configuration_change),
        AbortDeviceConfigurationChange: Some(abort_device_configuration_change),
        HasProperty: Some(properties::has_property),
        IsPropertySettable: Some(properties::is_property_settable),
        GetPropertyDataSize: Some(properties::get_property_data_size),
        GetPropertyData: Some(properties::get_property_data),
        SetPropertyData: Some(properties::set_property_data),
        StartIO: Some(start_io),
        StopIO: Some(stop_io),
        GetZeroTimeStamp: Some(get_zero_time_stamp),
        WillDoIOOperation: Some(will_do_io_operation),
        BeginIOOperation: Some(begin_io_operation),
        DoIOOperation: Some(do_io_operation),
        EndIOOperation: Some(end_io_operation),
    });

/// The COM object: a pointer to the function table. Its address is the
/// driver reference.
static OBJECT: Shared<*const AudioServerPlugInDriverInterface> = Shared(&raw const INTERFACE.0);

static STATE: OnceLock<State> = OnceLock::new();

fn driver_ref() -> *mut c_void {
    (&raw const OBJECT).cast_mut().cast()
}

/// The state behind a driver reference passed in by the host.
pub(crate) fn state(driver: *mut c_void) -> Result<&'static State, OSStatus> {
    if driver != driver_ref() {
        return Err(BAD_OBJECT);
    }
    STATE.get().ok_or(BAD_OBJECT)
}

fn device_state(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
) -> Result<&'static State, OSStatus> {
    let state = state(driver.cast())?;
    if device == DEVICE_ID {
        Ok(state)
    } else {
        Err(BAD_OBJECT)
    }
}

pub(crate) fn status(result: Result<(), OSStatus>) -> OSStatus {
    result.err().unwrap_or(0)
}

/// Write through an out-parameter the caller may have left null.
///
/// # Safety
/// `out` is null or valid for writing a `T`.
unsafe fn store<T>(out: *mut T, value: T) {
    if !out.is_null() {
        unsafe { out.write(value) };
    }
}

/// CFPlugIn factory named in the bundle's Info.plist. Returns a reference the
/// caller owns, or null for any type other than the audio server plug-in.
///
/// # Safety
/// `requested_type` is null or a valid `CFUUIDRef`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sss_driver_create(
    _allocator: CFAllocatorRef,
    requested_type: CFUUIDRef,
) -> *mut c_void {
    if requested_type.is_null()
        || uuid_value(unsafe { CFUUIDGetUUIDBytes(requested_type) }) != PLUGIN_TYPE_UUID
    {
        return ptr::null_mut();
    }
    let state = STATE.get_or_init(State::new);
    state.ref_count.fetch_add(1, Ordering::Relaxed);
    driver_ref()
}

fn uuid_value(bytes: CFUUIDBytes) -> u128 {
    // SAFETY: `CFUUIDBytes` is sixteen `u8` fields.
    u128::from_be_bytes(unsafe { std::mem::transmute::<CFUUIDBytes, [u8; 16]>(bytes) })
}

// COM

unsafe extern "C" fn query_interface(
    driver: *mut c_void,
    uuid: REFIID,
    out_interface: *mut LPVOID,
) -> HRESULT {
    let state = match state(driver) {
        Ok(state) => state,
        Err(error) => return error,
    };
    if out_interface.is_null() {
        return ILLEGAL;
    }
    if !matches!(uuid_value(uuid), DRIVER_INTERFACE_UUID | IUNKNOWN_UUID) {
        unsafe { out_interface.write(ptr::null_mut()) };
        return NO_INTERFACE;
    }
    state.ref_count.fetch_add(1, Ordering::Relaxed);
    unsafe { out_interface.write(driver) };
    0
}

unsafe extern "C" fn add_ref(driver: *mut c_void) -> ULONG {
    state(driver).map_or(0, |state| {
        state.ref_count.fetch_add(1, Ordering::Relaxed) + 1
    })
}

/// The object is static, so the count only reports; nothing is freed at zero.
unsafe extern "C" fn release(driver: *mut c_void) -> ULONG {
    state(driver).map_or(0, |state| {
        state
            .ref_count
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_sub(1))
            .map_or(0, |previous| previous - 1)
    })
}

// Lifecycle

unsafe extern "C" fn initialize(
    driver: AudioServerPlugInDriverRef,
    host: AudioServerPlugInHostRef,
) -> OSStatus {
    status(state(driver.cast()).map(|state| state.host.store(host.cast_mut(), Ordering::Release)))
}

unsafe extern "C" fn create_device(
    _driver: AudioServerPlugInDriverRef,
    _description: CFDictionaryRef,
    _client_info: *const AudioServerPlugInClientInfo,
    _out_device: *mut AudioObjectID,
) -> OSStatus {
    UNSUPPORTED
}

unsafe extern "C" fn destroy_device(
    _driver: AudioServerPlugInDriverRef,
    _device: AudioObjectID,
) -> OSStatus {
    UNSUPPORTED
}

unsafe extern "C" fn add_device_client(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client_info: *const AudioServerPlugInClientInfo,
) -> OSStatus {
    status(device_state(driver, device).map(|_| ()))
}

unsafe extern "C" fn remove_device_client(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client_info: *const AudioServerPlugInClientInfo,
) -> OSStatus {
    status(device_state(driver, device).map(|_| ()))
}

/// Ask the host to pause I/O and switch the device to
/// `DEVICE.sample_rates[rate_index]`.
pub(crate) fn request_sample_rate(rate_index: usize) {
    // The host may take locks it already holds while it is setting a
    // property, so the request goes out from another thread.
    unsafe extern "C" fn send(rate_index: *mut c_void) {
        let Some(host) = STATE.get().and_then(State::host) else {
            return;
        };
        if let Some(request) = host.RequestDeviceConfigurationChange {
            unsafe { request(host, DEVICE_ID, rate_index.addr() as u64, ptr::null_mut()) };
        }
    }
    // SAFETY: the context is a plain number, so nothing has to outlive this.
    unsafe {
        dispatch_async_f(
            dispatch_get_global_queue(0, 0),
            ptr::without_provenance_mut(rate_index),
            Some(send),
        );
    }
}

/// The change action is an index into `DEVICE.sample_rates`.
unsafe extern "C" fn perform_device_configuration_change(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    action: UInt64,
    _info: *mut c_void,
) -> OSStatus {
    status(device_state(driver, device).and_then(|state| {
        let rate = usize::try_from(action)
            .ok()
            .and_then(|index| DEVICE.sample_rates.get(index))
            .ok_or(ILLEGAL)?;
        // The lock keeps a first client from starting halfway through.
        let _clients = state.running_clients();
        state.set_sample_rate(*rate);
        state.restart_timeline();
        Ok(())
    }))
}

unsafe extern "C" fn abort_device_configuration_change(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _action: UInt64,
    _info: *mut c_void,
) -> OSStatus {
    status(device_state(driver, device).map(|_| ()))
}

unsafe extern "C" fn start_io(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client: UInt32,
) -> OSStatus {
    status(device_state(driver, device).and_then(|state| {
        let mut clients = state.running_clients();
        let count = clients.checked_add(1).ok_or(ILLEGAL)?;
        if *clients == 0 {
            state.restart_timeline();
        }
        *clients = count;
        Ok(())
    }))
}

unsafe extern "C" fn stop_io(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client: UInt32,
) -> OSStatus {
    status(device_state(driver, device).and_then(|state| {
        let mut clients = state.running_clients();
        *clients = clients.checked_sub(1).ok_or(ILLEGAL)?;
        Ok(())
    }))
}

// I/O path: nothing below allocates, locks or panics.

unsafe extern "C" fn get_zero_time_stamp(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client: UInt32,
    out_sample_time: *mut Float64,
    out_host_time: *mut UInt64,
    out_seed: *mut UInt64,
) -> OSStatus {
    status(device_state(driver, device).map(|state| {
        let zero = clock::zero_timestamp(
            host_now(),
            state.anchor_host.load(Ordering::Relaxed),
            f64::from_bits(state.host_ticks_per_period.load(Ordering::Relaxed)),
            DEVICE.zero_timestamp_period,
        );
        unsafe {
            store(out_sample_time, zero.sample_time);
            store(out_host_time, zero.host_time);
            store(out_seed, zero.seed);
        }
    }))
}

unsafe extern "C" fn will_do_io_operation(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client: UInt32,
    operation: UInt32,
    out_will_do: *mut Boolean,
    out_in_place: *mut Boolean,
) -> OSStatus {
    status(device_state(driver, device).map(|_| {
        let will_do = matches!(
            operation,
            kAudioServerPlugInIOOperationReadInput | kAudioServerPlugInIOOperationWriteMix
        );
        unsafe {
            store(out_will_do, will_do.into());
            store(out_in_place, 1);
        }
    }))
}

unsafe extern "C" fn begin_io_operation(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client: UInt32,
    _operation: UInt32,
    _frames: UInt32,
    _cycle: *const AudioServerPlugInIOCycleInfo,
) -> OSStatus {
    status(device_state(driver, device).map(|_| ()))
}

unsafe extern "C" fn do_io_operation(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    stream: AudioObjectID,
    _client: UInt32,
    operation: UInt32,
    frames: UInt32,
    cycle: *const AudioServerPlugInIOCycleInfo,
    main_buffer: *mut c_void,
    _secondary_buffer: *mut c_void,
) -> OSStatus {
    status(device_state(driver, device).and_then(|state| {
        if cycle.is_null() || main_buffer.is_null() {
            return Err(ILLEGAL);
        }
        // SAFETY: checked for null; the host passes a valid cycle description.
        let cycle = unsafe { &*cycle };
        let samples = main_buffer.cast::<f32>();
        let count = frames as usize * DEVICE.channels as usize;
        // SAFETY (both slices): the buffer holds `frames` frames in the
        // stream's format and belongs to this call.
        // `LoopBuffer` expects its calls not to overlap. The SDK only says
        // that I/O runs on a real-time thread. If calls did overlap, the
        // result would be torn samples rather than access out of bounds,
        // because the indices are bounded.
        match (operation, stream) {
            (kAudioServerPlugInIOOperationWriteMix, OUTPUT_STREAM_ID) => {
                let samples = unsafe { std::slice::from_raw_parts(samples, count) };
                let position = sample_position(&cycle.mOutputTime);
                state.buffer.write(position, samples);
                Ok(())
            }
            (kAudioServerPlugInIOOperationReadInput, INPUT_STREAM_ID) => {
                let samples = unsafe { std::slice::from_raw_parts_mut(samples, count) };
                let position = sample_position(&cycle.mInputTime);
                state.buffer.read(position, samples);
                Ok(())
            }
            (
                kAudioServerPlugInIOOperationWriteMix | kAudioServerPlugInIOOperationReadInput,
                _,
            ) => Err(BAD_OBJECT),
            _ => Err(UNSUPPORTED),
        }
    }))
}

unsafe extern "C" fn end_io_operation(
    driver: AudioServerPlugInDriverRef,
    device: AudioObjectID,
    _client: UInt32,
    _operation: UInt32,
    _frames: UInt32,
    _cycle: *const AudioServerPlugInIOCycleInfo,
) -> OSStatus {
    status(device_state(driver, device).map(|_| ()))
}

/// Buffer position of a timestamp. Input times just after start can be
/// negative; they wrap to positions that `LoopBuffer` treats as earlier.
fn sample_position(time: &AudioTimeStamp) -> u64 {
    time.mSampleTime as i64 as u64
}
