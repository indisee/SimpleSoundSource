//! Drives the plug-in through its C function table the way the audio server
//! does, without the audio server.

use std::ffi::{CStr, c_char, c_void};
use std::mem::{size_of, zeroed};
use std::ptr;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use sss_driver::sss_driver_create;
use sss_driver::sys::*;

const PLUGIN: AudioObjectID = 1;
const DEVICE: AudioObjectID = 2;
const INPUT: AudioObjectID = 3;
const OUTPUT: AudioObjectID = 4;

const GLOBAL: u32 = kAudioObjectPropertyScopeGlobal;
const IN: u32 = kAudioObjectPropertyScopeInput;
const OUT: u32 = kAudioObjectPropertyScopeOutput;

const TYPE_UUID: u128 = 0x443ABAB8_E7B3_491A_B985_BEB9187030DB;
const INTERFACE_UUID: u128 = 0xEEA5773D_CC43_49F1_8E00_8F96E7D23B17;
const IUNKNOWN_UUID: u128 = 0x00000000_0000_0000_C000_000000000046;

// The fake host

#[derive(Debug, Clone, PartialEq)]
enum HostCall {
    PropertiesChanged { object: u32, selector: u32 },
    RequestChange { device: u32, action: u64 },
}

static HOST_CALLS: Mutex<Vec<HostCall>> = Mutex::new(Vec::new());

fn host_calls() -> MutexGuard<'static, Vec<HostCall>> {
    HOST_CALLS.lock().unwrap_or_else(PoisonError::into_inner)
}

unsafe extern "C" fn properties_changed(
    _host: AudioServerPlugInHostRef,
    object: AudioObjectID,
    count: UInt32,
    addresses: *const AudioObjectPropertyAddress,
) -> OSStatus {
    for address in unsafe { std::slice::from_raw_parts(addresses, count as usize) } {
        host_calls().push(HostCall::PropertiesChanged {
            object,
            selector: address.mSelector,
        });
    }
    0
}

unsafe extern "C" fn copy_from_storage(
    _host: AudioServerPlugInHostRef,
    _key: CFStringRef,
    out: *mut CFPropertyListRef,
) -> OSStatus {
    unsafe { out.write(ptr::null()) };
    0
}

unsafe extern "C" fn write_to_storage(
    _host: AudioServerPlugInHostRef,
    _key: CFStringRef,
    _data: CFPropertyListRef,
) -> OSStatus {
    0
}

unsafe extern "C" fn delete_from_storage(
    _host: AudioServerPlugInHostRef,
    _key: CFStringRef,
) -> OSStatus {
    0
}

unsafe extern "C" fn request_change(
    _host: AudioServerPlugInHostRef,
    device: AudioObjectID,
    action: UInt64,
    _info: *mut c_void,
) -> OSStatus {
    host_calls().push(HostCall::RequestChange { device, action });
    0
}

static HOST: AudioServerPlugInHostInterface = AudioServerPlugInHostInterface {
    PropertiesChanged: Some(properties_changed),
    CopyFromStorage: Some(copy_from_storage),
    WriteToStorage: Some(write_to_storage),
    DeleteFromStorage: Some(delete_from_storage),
    RequestDeviceConfigurationChange: Some(request_change),
};

// The driver under test

/// The plug-in is one static object per process, so tests take turns.
static TURN: Mutex<()> = Mutex::new(());

struct Driver {
    raw: AudioServerPlugInDriverRef,
    _turn: MutexGuard<'static, ()>,
}

/// Call a function table entry: `call!(driver, StartIO, DEVICE, 0)`.
macro_rules! call {
    ($driver:expr, $method:ident $(, $argument:expr)* $(,)?) => {
        unsafe { ((**$driver.raw).$method.unwrap())($driver.raw.cast(), $($argument),*) }
    };
}

fn uuid(value: u128) -> CFUUIDBytes {
    unsafe { std::mem::transmute::<[u8; 16], CFUUIDBytes>(value.to_be_bytes()) }
}

fn create(type_uuid: u128) -> *mut c_void {
    unsafe {
        let requested = CFUUIDCreateFromUUIDBytes(ptr::null(), uuid(type_uuid));
        let object = sss_driver_create(ptr::null(), requested);
        CFRelease(requested.cast());
        object
    }
}

impl Driver {
    fn new() -> Self {
        let turn = TURN.lock().unwrap_or_else(PoisonError::into_inner);
        let object = create(TYPE_UUID);
        assert!(!object.is_null());
        let driver = Self {
            raw: object.cast(),
            _turn: turn,
        };
        assert_eq!(call!(driver, Initialize, &HOST), 0);
        host_calls().clear();
        driver
    }

    fn has(&self, object: u32, selector: u32, scope: u32) -> bool {
        call!(self, HasProperty, object, 0, &address(selector, scope)) != 0
    }

    fn settable(&self, object: u32, selector: u32) -> bool {
        let mut settable = 9;
        let address = address(selector, GLOBAL);
        let error = call!(self, IsPropertySettable, object, 0, &address, &mut settable);
        assert_eq!(error, 0);
        settable != 0
    }

    fn size(&self, object: u32, selector: u32, scope: u32) -> Result<usize, OSStatus> {
        let mut size = 0;
        let address = address(selector, scope);
        match call!(
            self,
            GetPropertyDataSize,
            object,
            0,
            &address,
            0,
            ptr::null(),
            &mut size
        ) {
            0 => Ok(size as usize),
            error => Err(error),
        }
    }

    fn read(
        &self,
        object: u32,
        selector: u32,
        scope: u32,
        qualifier: Option<CFStringRef>,
        capacity: usize,
    ) -> Result<Vec<u8>, OSStatus> {
        let mut data = vec![0xAAu8; capacity.max(1)];
        let mut written = 0;
        let qualifier_size = qualifier.map_or(0, |_| size_of::<CFStringRef>() as u32);
        let qualifier_ptr = qualifier.as_ref().map_or(ptr::null(), ptr::from_ref);
        let address = address(selector, scope);
        let error = call!(
            self,
            GetPropertyData,
            object,
            0,
            &address,
            qualifier_size,
            qualifier_ptr.cast(),
            capacity as u32,
            &mut written,
            data.as_mut_ptr().cast(),
        );
        if error != 0 {
            return Err(error);
        }
        data.truncate(written as usize);
        Ok(data)
    }

    /// The whole property; asserts that the announced size is the real one.
    fn get<T: Copy>(&self, object: u32, selector: u32, scope: u32) -> Vec<T> {
        let size = self.size(object, selector, scope).unwrap();
        let bytes = self.read(object, selector, scope, None, size).unwrap();
        assert_eq!(bytes.len(), size);
        assert_eq!(size % size_of::<T>(), 0);
        bytes
            .chunks_exact(size_of::<T>())
            .map(|item| unsafe { item.as_ptr().cast::<T>().read_unaligned() })
            .collect()
    }

    fn string(&self, object: u32, selector: u32) -> String {
        let value = self.get::<CFStringRef>(object, selector, GLOBAL)[0];
        let mut text = [0 as c_char; 256];
        unsafe {
            let ok = CFStringGetCString(value, text.as_mut_ptr(), 256, kCFStringEncodingUTF8);
            assert_ne!(ok, 0);
            CFRelease(value.cast());
            CStr::from_ptr(text.as_ptr()).to_str().unwrap().to_owned()
        }
    }

    fn set<T>(&self, object: u32, selector: u32, value: T) -> OSStatus {
        let address = address(selector, GLOBAL);
        let size = size_of::<T>() as u32;
        let data = (&raw const value).cast();
        call!(
            self,
            SetPropertyData,
            object,
            0,
            &address,
            0,
            ptr::null(),
            size,
            data
        )
    }

    fn io(&self, operation: u32, stream: u32, sample_time: f64, samples: &mut [f32]) -> OSStatus {
        let mut cycle: AudioServerPlugInIOCycleInfo = unsafe { zeroed() };
        // The other timestamp is wrong on purpose: using it fails the test.
        cycle.mInputTime.mSampleTime = 30_000.0;
        cycle.mOutputTime.mSampleTime = 30_000.0;
        if operation == kAudioServerPlugInIOOperationWriteMix {
            cycle.mOutputTime.mSampleTime = sample_time;
        } else {
            cycle.mInputTime.mSampleTime = sample_time;
        }
        call!(
            self,
            DoIOOperation,
            DEVICE,
            stream,
            0,
            operation,
            (samples.len() / 2) as u32,
            &cycle,
            samples.as_mut_ptr().cast(),
            ptr::null_mut(),
        )
    }

    fn write_mix(&self, sample_time: f64, samples: &[f32]) {
        let operation = kAudioServerPlugInIOOperationWriteMix;
        let mut samples = samples.to_vec();
        assert_eq!(self.io(operation, OUTPUT, sample_time, &mut samples), 0);
    }

    fn read_input(&self, sample_time: f64, frames: usize) -> Vec<f32> {
        let operation = kAudioServerPlugInIOOperationReadInput;
        let mut samples = vec![9.0; frames * 2];
        assert_eq!(self.io(operation, INPUT, sample_time, &mut samples), 0);
        samples
    }

    fn zero_time_stamp(&self) -> (f64, u64, u64) {
        let (mut sample, mut host, mut seed) = (-1.0, 0, 0);
        let error = call!(
            self,
            GetZeroTimeStamp,
            DEVICE,
            0,
            &mut sample,
            &mut host,
            &mut seed
        );
        assert_eq!(error, 0);
        (sample, host, seed)
    }

    fn sample_rate(&self) -> f64 {
        self.get(DEVICE, kAudioDevicePropertyNominalSampleRate, GLOBAL)[0]
    }
}

fn address(selector: u32, scope: u32) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress {
        mSelector: selector,
        mScope: scope,
        mElement: 0,
    }
}

fn pattern(frames: usize) -> Vec<f32> {
    (0..frames * 2).map(|i| (i + 1) as f32 / 4096.0).collect()
}

fn assert_format(format: &AudioStreamBasicDescription, rate: f64) {
    assert_eq!(format.mSampleRate, rate);
    assert_eq!(format.mFormatID, kAudioFormatLinearPCM);
    assert_eq!(
        format.mFormatFlags,
        kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
    );
    assert_eq!(format.mBytesPerPacket, 8);
    assert_eq!(format.mFramesPerPacket, 1);
    assert_eq!(format.mBytesPerFrame, 8);
    assert_eq!(format.mChannelsPerFrame, 2);
    assert_eq!(format.mBitsPerChannel, 32);
}

fn wait_for_host_call() -> HostCall {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(call) = host_calls().pop() {
            return call;
        }
        assert!(Instant::now() < deadline, "the host was not called");
        std::thread::sleep(Duration::from_millis(1));
    }
}

// Tests

#[test]
fn factory_rejects_other_types() {
    let _driver = Driver::new();
    assert!(create(INTERFACE_UUID).is_null());
    assert!(unsafe { sss_driver_create(ptr::null(), ptr::null()) }.is_null());
}

#[test]
fn com_interface() {
    let driver = Driver::new();
    let count = call!(driver, AddRef);
    assert_eq!(call!(driver, Release), count - 1);

    for id in [INTERFACE_UUID, IUNKNOWN_UUID] {
        let mut interface = ptr::null_mut();
        assert_eq!(call!(driver, QueryInterface, uuid(id), &mut interface), 0);
        assert_eq!(interface, driver.raw.cast());
        assert_eq!(call!(driver, Release), count - 1);
    }

    let mut interface = driver.raw.cast();
    let error = call!(driver, QueryInterface, uuid(TYPE_UUID), &mut interface);
    assert_eq!(error as u32, 0x8000_0004); // E_NOINTERFACE
    assert!(interface.is_null());
    assert_eq!(call!(driver, AddRef), count);
    call!(driver, Release);
}

#[test]
fn plugin_object() {
    let driver = Driver::new();
    let devices: Vec<u32> = driver.get(PLUGIN, kAudioPlugInPropertyDeviceList, GLOBAL);
    assert_eq!(devices, [DEVICE]);
    let class: Vec<u32> = driver.get(PLUGIN, kAudioObjectPropertyClass, GLOBAL);
    assert_eq!(class, [kAudioPlugInClassID]);
    assert_eq!(
        driver.string(PLUGIN, kAudioPlugInPropertyResourceBundle),
        ""
    );

    for (uid, expected) in [
        ("SimpleSoundSource:device:0", DEVICE),
        ("another device", kAudioObjectUnknown),
    ] {
        let selector = kAudioPlugInPropertyTranslateUIDToDevice;
        let id = unsafe {
            let uid_ref = CFStringCreateWithBytes(
                ptr::null(),
                uid.as_ptr(),
                uid.len() as CFIndex,
                kCFStringEncodingUTF8,
                0,
            );
            let id = driver.read(PLUGIN, selector, GLOBAL, Some(uid_ref), 4);
            CFRelease(uid_ref.cast());
            id
        };
        assert_eq!(id.unwrap(), expected.to_ne_bytes());
        assert_eq!(
            driver.read(PLUGIN, selector, GLOBAL, None, 4),
            Err(kAudioHardwareBadPropertySizeError as OSStatus)
        );
    }
}

#[test]
fn device_object() {
    let driver = Driver::new();
    assert_eq!(
        driver.string(DEVICE, kAudioObjectPropertyName),
        "SimpleSoundSource"
    );
    assert_eq!(
        driver.string(DEVICE, kAudioDevicePropertyDeviceUID),
        "SimpleSoundSource:device:0"
    );

    let ids = |selector, scope| driver.get::<u32>(DEVICE, selector, scope);
    for selector in [
        kAudioDevicePropertyStreams,
        kAudioObjectPropertyOwnedObjects,
    ] {
        assert_eq!(ids(selector, GLOBAL), [INPUT, OUTPUT]);
        assert_eq!(ids(selector, IN), [INPUT]);
        assert_eq!(ids(selector, OUT), [OUTPUT]);
    }
    assert!(ids(kAudioObjectPropertyControlList, GLOBAL).is_empty());
    assert_eq!(ids(kAudioDevicePropertyRelatedDevices, GLOBAL), [DEVICE]);

    let value = |selector, scope| driver.get::<u32>(DEVICE, selector, scope)[0];
    assert_eq!(
        value(kAudioObjectPropertyBaseClass, GLOBAL),
        kAudioObjectClassID
    );
    assert_eq!(
        value(kAudioObjectPropertyClass, GLOBAL),
        kAudioDeviceClassID
    );
    assert_eq!(value(kAudioObjectPropertyOwner, GLOBAL), PLUGIN);
    assert_eq!(
        value(kAudioDevicePropertyTransportType, GLOBAL),
        kAudioDeviceTransportTypeVirtual
    );
    assert_eq!(value(kAudioDevicePropertyDeviceIsAlive, GLOBAL), 1);
    assert_eq!(value(kAudioDevicePropertyIsHidden, GLOBAL), 0);
    assert_eq!(
        value(kAudioDevicePropertyZeroTimeStampPeriod, GLOBAL),
        16384
    );
    for scope in [IN, OUT] {
        assert_eq!(value(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope), 1);
        assert_eq!(
            value(kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, scope),
            0
        );
        assert_eq!(value(kAudioDevicePropertyLatency, scope), 0);
        assert_eq!(value(kAudioDevicePropertySafetyOffset, scope), 0);
        assert_eq!(
            ids(kAudioDevicePropertyPreferredChannelsForStereo, scope),
            [1, 2]
        );
        // tag, bitmap, count, then five 32-bit fields per channel
        assert_eq!(
            ids(kAudioDevicePropertyPreferredChannelLayout, scope),
            [0, 0, 2, 1, 0, 0, 0, 0, 2, 0, 0, 0, 0]
        );
    }

    assert_eq!(driver.sample_rate(), 48000.0);
    let rates: Vec<AudioValueRange> = driver.get(
        DEVICE,
        kAudioDevicePropertyAvailableNominalSampleRates,
        GLOBAL,
    );
    let rates: Vec<_> = rates.iter().map(|r| (r.mMinimum, r.mMaximum)).collect();
    assert_eq!(rates, [(48000.0, 48000.0), (44100.0, 44100.0)]);
}

#[test]
fn stream_objects() {
    let driver = Driver::new();
    for (stream, direction) in [(INPUT, 1), (OUTPUT, 0)] {
        let value = |selector| driver.get::<u32>(stream, selector, GLOBAL)[0];
        assert_eq!(value(kAudioObjectPropertyClass), kAudioStreamClassID);
        assert_eq!(value(kAudioObjectPropertyOwner), DEVICE);
        assert_eq!(value(kAudioStreamPropertyDirection), direction);
        assert_eq!(value(kAudioStreamPropertyIsActive), 1);
        assert_eq!(value(kAudioStreamPropertyStartingChannel), 1);
        assert_eq!(value(kAudioStreamPropertyLatency), 0);

        for selector in [
            kAudioStreamPropertyVirtualFormat,
            kAudioStreamPropertyPhysicalFormat,
        ] {
            let formats: Vec<AudioStreamBasicDescription> = driver.get(stream, selector, GLOBAL);
            assert_eq!(formats.len(), 1);
            assert_format(&formats[0], 48000.0);
        }
        for selector in [
            kAudioStreamPropertyAvailableVirtualFormats,
            kAudioStreamPropertyAvailablePhysicalFormats,
        ] {
            let formats: Vec<AudioStreamRangedDescription> = driver.get(stream, selector, GLOBAL);
            assert_eq!(formats.len(), 2);
            for (format, rate) in formats.iter().zip([48000.0, 44100.0]) {
                assert_format(&format.mFormat, rate);
                assert_eq!(format.mSampleRateRange.mMinimum, rate);
                assert_eq!(format.mSampleRateRange.mMaximum, rate);
            }
        }
    }
}

#[test]
fn announced_sizes_match_the_data() {
    let driver = Driver::new();
    let common = [
        kAudioObjectPropertyBaseClass,
        kAudioObjectPropertyClass,
        kAudioObjectPropertyOwner,
        kAudioObjectPropertyOwnedObjects,
        kAudioObjectPropertyCustomPropertyInfoList,
    ];
    let device = [
        kAudioObjectPropertyName,
        kAudioObjectPropertyManufacturer,
        kAudioDevicePropertyModelUID,
        kAudioDevicePropertyClockDomain,
        kAudioDevicePropertyDeviceIsRunning,
        kAudioDevicePropertyPreferredChannelLayout,
        kAudioDevicePropertyAvailableNominalSampleRates,
    ];
    let checks = [PLUGIN, DEVICE, INPUT, OUTPUT]
        .into_iter()
        .flat_map(|object| common.map(|selector| (object, selector)))
        .chain(device.map(|selector| (DEVICE, selector)))
        .chain([(PLUGIN, kAudioObjectPropertyManufacturer)]);
    for (object, selector) in checks {
        assert!(driver.has(object, selector, OUT), "{object} {selector:#x}");
        let size = driver.size(object, selector, OUT).unwrap();
        // More room than needed must not change the amount written.
        let data = driver.read(object, selector, OUT, None, size + 64).unwrap();
        assert_eq!(data.len(), size, "{object} {selector:#x}");
    }

    // A short buffer: arrays are cut to whole items, scalars are refused.
    let streams = driver.read(DEVICE, kAudioDevicePropertyStreams, GLOBAL, None, 7);
    assert_eq!(streams.unwrap(), INPUT.to_ne_bytes());
    let rate = driver.read(
        DEVICE,
        kAudioDevicePropertyNominalSampleRate,
        GLOBAL,
        None,
        4,
    );
    assert_eq!(rate, Err(kAudioHardwareBadPropertySizeError as OSStatus));
}

#[test]
fn unknown_properties_and_objects_are_refused() {
    let driver = Driver::new();
    let bogus = u32::from_be_bytes(*b"zzzz");
    for (object, selector, scope, error) in [
        (PLUGIN, bogus, GLOBAL, kAudioHardwareUnknownPropertyError),
        (DEVICE, bogus, GLOBAL, kAudioHardwareUnknownPropertyError),
        (INPUT, bogus, GLOBAL, kAudioHardwareUnknownPropertyError),
        (
            DEVICE,
            kAudioDevicePropertyLatency,
            GLOBAL,
            kAudioHardwareUnknownPropertyError,
        ),
        (
            99,
            kAudioObjectPropertyClass,
            GLOBAL,
            kAudioHardwareBadObjectError,
        ),
    ] {
        let error = error as OSStatus;
        assert!(!driver.has(object, selector, scope));
        assert_eq!(driver.size(object, selector, scope), Err(error));
        assert_eq!(driver.read(object, selector, scope, None, 64), Err(error));
        assert_eq!(driver.set(object, selector, 0u32), error);
    }
    assert_eq!(
        call!(driver, StartIO, 99, 0),
        kAudioHardwareBadObjectError as OSStatus
    );
}

#[test]
fn settable_properties() {
    let driver = Driver::new();
    assert!(driver.settable(DEVICE, kAudioDevicePropertyNominalSampleRate));
    assert!(driver.settable(INPUT, kAudioStreamPropertyPhysicalFormat));
    assert!(!driver.settable(DEVICE, kAudioObjectPropertyName));
    assert_ne!(driver.set(DEVICE, kAudioDevicePropertyIsHidden, 1u32), 0);

    let selector = kAudioStreamPropertyIsActive;
    assert_eq!(driver.set(INPUT, selector, 0u32), 0);
    assert_eq!(driver.get::<u32>(INPUT, selector, GLOBAL), [0]);
    assert_eq!(driver.get::<u32>(OUTPUT, selector, GLOBAL), [1]);
    assert_eq!(driver.set(INPUT, selector, 1u32), 0);
    let change = HostCall::PropertiesChanged {
        object: INPUT,
        selector,
    };
    assert_eq!(*host_calls(), [change.clone(), change]);
}

#[test]
fn sample_rate_changes_go_through_the_host() {
    let driver = Driver::new();
    let selector = kAudioDevicePropertyNominalSampleRate;
    assert_ne!(driver.set(DEVICE, selector, 96000.0f64), 0);
    assert_eq!(driver.set(DEVICE, selector, 48000.0f64), 0); // already current
    driver.write_mix(0.0, &pattern(4));

    assert_eq!(driver.set(DEVICE, selector, 44100.0f64), 0);
    let HostCall::RequestChange { device, action } = wait_for_host_call() else {
        panic!("unexpected host call");
    };
    assert_eq!(device, DEVICE);
    assert_eq!(driver.sample_rate(), 48000.0); // not before the host agrees

    let perform = |action| {
        call!(
            driver,
            PerformDeviceConfigurationChange,
            DEVICE,
            action,
            ptr::null_mut()
        )
    };
    assert_ne!(perform(99), 0);
    assert_eq!(perform(action), 0);
    assert_eq!(driver.sample_rate(), 44100.0);
    assert_eq!(driver.read_input(0.0, 4), [0.0; 8]);

    // Back to 48 kHz through a stream format this time.
    let selector = kAudioStreamPropertyPhysicalFormat;
    let mut format = driver.get::<AudioStreamBasicDescription>(OUTPUT, selector, GLOBAL)[0];
    assert_format(&format, 44100.0);
    format.mSampleRate = 48000.0;
    let mut mono = format;
    mono.mChannelsPerFrame = 1;
    assert_eq!(
        driver.set(OUTPUT, selector, mono),
        kAudioDeviceUnsupportedFormatError as OSStatus
    );
    assert_eq!(driver.set(OUTPUT, selector, format), 0);
    let HostCall::RequestChange { action, .. } = wait_for_host_call() else {
        panic!("unexpected host call");
    };
    assert_eq!(perform(action), 0);
    assert_eq!(driver.sample_rate(), 48000.0);
    assert!(host_calls().is_empty());
}

#[test]
fn aborted_configuration_change_keeps_the_sample_rate() {
    let driver = Driver::new();
    let selector = kAudioDevicePropertyNominalSampleRate;
    assert_eq!(driver.set(DEVICE, selector, 44100.0f64), 0);
    let HostCall::RequestChange { action, .. } = wait_for_host_call() else {
        panic!("unexpected host call");
    };
    let error = call!(
        driver,
        AbortDeviceConfigurationChange,
        DEVICE,
        action,
        ptr::null_mut()
    );
    assert_eq!(error, 0);
    assert_eq!(driver.sample_rate(), 48000.0);
    assert!(host_calls().is_empty());
}

#[test]
fn only_read_input_and_write_mix_are_claimed() {
    let driver = Driver::new();
    for (operation, expected) in [
        (kAudioServerPlugInIOOperationReadInput, 1),
        (kAudioServerPlugInIOOperationWriteMix, 1),
        (kAudioServerPlugInIOOperationThread, 0),
        (kAudioServerPlugInIOOperationCycle, 0),
        (kAudioServerPlugInIOOperationConvertInput, 0),
        (kAudioServerPlugInIOOperationProcessInput, 0),
        (kAudioServerPlugInIOOperationProcessOutput, 0),
        (kAudioServerPlugInIOOperationMixOutput, 0),
        (kAudioServerPlugInIOOperationProcessMix, 0),
        (kAudioServerPlugInIOOperationConvertMix, 0),
    ] {
        let (mut will_do, mut in_place) = (9, 9);
        let error = call!(
            driver,
            WillDoIOOperation,
            DEVICE,
            0,
            operation,
            &mut will_do,
            &mut in_place
        );
        assert_eq!((error, will_do, in_place), (0, expected, 1));
    }
}

#[test]
fn output_loops_back_to_input() {
    let driver = Driver::new();
    let running = || driver.get::<u32>(DEVICE, kAudioDevicePropertyDeviceIsRunning, GLOBAL)[0];
    assert_eq!(running(), 0);
    let before = unsafe { mach_absolute_time() };
    assert_eq!(call!(driver, StartIO, DEVICE, 1), 0);
    let (sample_time, host_time, seed) = driver.zero_time_stamp();
    let after = unsafe { mach_absolute_time() };
    assert_eq!((sample_time, seed), (0.0, 1));
    assert!((before..=after).contains(&host_time));
    assert_eq!(running(), 1);

    let samples = pattern(512);
    driver.write_mix(1024.0, &samples);
    assert_eq!(driver.read_input(1024.0, 512), samples);
    assert_eq!(driver.read_input(-512.0, 512), [0.0; 1024]);

    // A second client joins the running timeline.
    assert_eq!(call!(driver, StartIO, DEVICE, 2), 0);
    assert_eq!(driver.zero_time_stamp().1, host_time);
    assert_eq!(driver.read_input(1024.0, 512), samples);
    assert_eq!(call!(driver, StopIO, DEVICE, 2), 0);
    assert_eq!(running(), 1);
    assert_eq!(call!(driver, StopIO, DEVICE, 1), 0);
    assert_eq!(running(), 0);
    assert_ne!(call!(driver, StopIO, DEVICE, 1), 0);

    // The next first client starts a new timeline without the old audio.
    assert_eq!(call!(driver, StartIO, DEVICE, 1), 0);
    assert!(driver.zero_time_stamp().1 > host_time);
    assert_eq!(driver.read_input(1024.0, 512), [0.0; 1024]);
    assert_eq!(call!(driver, StopIO, DEVICE, 1), 0);
}

#[test]
fn io_on_the_wrong_stream_is_refused() {
    let driver = Driver::new();
    let mut samples = [0.0; 4];
    for (operation, stream) in [
        (kAudioServerPlugInIOOperationWriteMix, INPUT),
        (kAudioServerPlugInIOOperationReadInput, OUTPUT),
        (kAudioServerPlugInIOOperationProcessMix, OUTPUT),
    ] {
        assert_ne!(driver.io(operation, stream, 0.0, &mut samples), 0);
    }
}
