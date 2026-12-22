//! The property tables of the plug-in, device and stream objects.
//!
//! `lookup` is the single source of truth: whether a property exists, its size
//! and its data all come from the same value, so they cannot disagree.

// The SDK's constant names appear in match patterns.
#![allow(non_upper_case_globals)]

use std::ffi::c_void;
use std::mem::{offset_of, size_of};
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};

use crate::plugin::{
    BAD_OBJECT, BAD_SIZE, DEVICE, DEVICE_ID, ILLEGAL, INPUT_STREAM_ID, OUTPUT_STREAM_ID, PLUGIN_ID,
    State, UNKNOWN_PROPERTY, UNSUPPORTED, UNSUPPORTED_FORMAT, request_sample_rate, state, status,
};
use crate::sys::*;

const MANUFACTURER: &str = "SimpleSoundSource";

enum Value {
    /// Returned whole or not at all.
    Fixed(Vec<u8>),
    /// Returned as as many whole items as fit the caller's buffer.
    Array { bytes: Vec<u8>, item_size: usize },
    /// Returned as a new CFString that the caller releases.
    String(&'static str),
    /// The device whose UID is in the qualifier.
    DeviceForUid,
}

/// Structs without padding, whose bytes can be copied out.
///
/// # Safety
/// The type has no padding bytes.
unsafe trait Plain: Copy {}
unsafe impl Plain for u32 {}
unsafe impl Plain for f64 {}
unsafe impl Plain for AudioValueRange {}
unsafe impl Plain for AudioStreamBasicDescription {}
unsafe impl Plain for AudioStreamRangedDescription {}
unsafe impl Plain for AudioChannelDescription {}

fn bytes_of<T: Plain>(items: &[T]) -> Vec<u8> {
    // SAFETY: `Plain` types have no uninitialized bytes.
    unsafe { std::slice::from_raw_parts(items.as_ptr().cast::<u8>(), size_of_val(items)) }.to_vec()
}

impl Value {
    fn fixed<T: Plain>(value: T) -> Self {
        Self::Fixed(bytes_of(&[value]))
    }

    fn array<T: Plain>(items: &[T]) -> Self {
        Self::Array {
            bytes: bytes_of(items),
            item_size: size_of::<T>(),
        }
    }

    fn size(&self) -> usize {
        match self {
            Self::Fixed(bytes) | Self::Array { bytes, .. } => bytes.len(),
            Self::String(_) => size_of::<CFStringRef>(),
            Self::DeviceForUid => size_of::<AudioObjectID>(),
        }
    }

    /// Copy the value into a buffer of `capacity` bytes; returns the number
    /// of bytes written.
    ///
    /// # Safety
    /// `out` is valid for writing `capacity` bytes, and `qualifier` for
    /// reading `qualifier_size` bytes.
    unsafe fn write(
        &self,
        qualifier_size: usize,
        qualifier: *const c_void,
        capacity: usize,
        out: *mut c_void,
    ) -> Result<usize, OSStatus> {
        let size = match self {
            Self::Array { item_size, .. } => self.size().min(capacity / item_size * item_size),
            _ if capacity < self.size() => return Err(BAD_SIZE),
            _ => self.size(),
        };
        match self {
            Self::Fixed(bytes) | Self::Array { bytes, .. } => unsafe {
                ptr::copy_nonoverlapping(bytes.as_ptr(), out.cast(), size);
            },
            Self::String(text) => unsafe {
                out.cast::<CFStringRef>().write_unaligned(cf_string(text));
            },
            Self::DeviceForUid => {
                if qualifier_size != size_of::<CFStringRef>() || qualifier.is_null() {
                    return Err(BAD_SIZE);
                }
                let id = unsafe {
                    let uid = qualifier.cast::<CFStringRef>().read_unaligned();
                    device_for_uid(uid)?
                };
                unsafe { out.cast::<AudioObjectID>().write_unaligned(id) };
            }
        }
        Ok(size)
    }
}

fn cf_string(text: &str) -> CFStringRef {
    // SAFETY: the pointer and length describe valid UTF-8.
    unsafe {
        CFStringCreateWithBytes(
            ptr::null(),
            text.as_ptr(),
            text.len() as CFIndex,
            kCFStringEncodingUTF8,
            0,
        )
    }
}

/// # Safety
/// `uid` is null or a valid CFString.
unsafe fn device_for_uid(uid: CFStringRef) -> Result<AudioObjectID, OSStatus> {
    if uid.is_null() {
        return Err(ILLEGAL);
    }
    let own = cf_string(DEVICE.uid);
    let found = unsafe { CFEqual(uid.cast(), own.cast()) } != 0;
    unsafe { CFRelease(own.cast()) };
    Ok(if found {
        DEVICE_ID
    } else {
        kAudioObjectUnknown
    })
}

fn lookup(
    state: &State,
    object: AudioObjectID,
    address: &AudioObjectPropertyAddress,
) -> Result<Value, OSStatus> {
    match object {
        PLUGIN_ID => plugin_property(address.mSelector),
        DEVICE_ID => device_property(state, address),
        INPUT_STREAM_ID | OUTPUT_STREAM_ID => stream_property(state, object, address.mSelector),
        _ => return Err(BAD_OBJECT),
    }
    .ok_or(UNKNOWN_PROPERTY)
}

fn plugin_property(selector: AudioObjectPropertySelector) -> Option<Value> {
    Some(match selector {
        kAudioObjectPropertyBaseClass => Value::fixed(kAudioObjectClassID),
        kAudioObjectPropertyClass => Value::fixed(kAudioPlugInClassID),
        kAudioObjectPropertyOwner => Value::fixed(kAudioObjectUnknown),
        kAudioObjectPropertyManufacturer => Value::String(MANUFACTURER),
        kAudioObjectPropertyOwnedObjects | kAudioPlugInPropertyDeviceList => {
            Value::array(&[DEVICE_ID])
        }
        kAudioPlugInPropertyTranslateUIDToDevice => Value::DeviceForUid,
        // Empty: resources are in the plug-in's own bundle.
        kAudioPlugInPropertyResourceBundle => Value::String(""),
        kAudioObjectPropertyCustomPropertyInfoList => no_custom_properties(),
        _ => return None,
    })
}

fn device_property(state: &State, address: &AudioObjectPropertyAddress) -> Option<Value> {
    let directional = matches!(
        address.mScope,
        kAudioObjectPropertyScopeInput | kAudioObjectPropertyScopeOutput
    );
    Some(match address.mSelector {
        kAudioObjectPropertyBaseClass => Value::fixed(kAudioObjectClassID),
        kAudioObjectPropertyClass => Value::fixed(kAudioDeviceClassID),
        kAudioObjectPropertyOwner => Value::fixed(PLUGIN_ID),
        kAudioObjectPropertyName => Value::String(DEVICE.name),
        kAudioObjectPropertyManufacturer => Value::String(MANUFACTURER),
        // The streams are the only objects the device owns.
        kAudioObjectPropertyOwnedObjects | kAudioDevicePropertyStreams => {
            Value::array(streams(address.mScope))
        }
        kAudioObjectPropertyControlList => Value::array::<AudioObjectID>(&[]),
        kAudioObjectPropertyCustomPropertyInfoList => no_custom_properties(),
        kAudioDevicePropertyDeviceUID => Value::String(DEVICE.uid),
        kAudioDevicePropertyModelUID => Value::String(DEVICE.model_uid),
        kAudioDevicePropertyTransportType => Value::fixed(kAudioDeviceTransportTypeVirtual),
        kAudioDevicePropertyRelatedDevices => Value::array(&[DEVICE_ID]),
        // 0: not known to share a clock with any other device.
        kAudioDevicePropertyClockDomain => Value::fixed(0u32),
        kAudioDevicePropertyDeviceIsAlive => Value::fixed(1u32),
        kAudioDevicePropertyDeviceIsRunning => Value::fixed(u32::from(state.is_running())),
        kAudioDevicePropertyIsHidden => Value::fixed(0u32),
        kAudioDevicePropertyNominalSampleRate => Value::fixed(state.sample_rate()),
        kAudioDevicePropertyAvailableNominalSampleRates => {
            Value::array(&DEVICE.sample_rates.iter().map(range).collect::<Vec<_>>())
        }
        kAudioDevicePropertyZeroTimeStampPeriod => Value::fixed(DEVICE.zero_timestamp_period),
        kAudioDevicePropertyDeviceCanBeDefaultDevice if directional => Value::fixed(1u32),
        kAudioDevicePropertyDeviceCanBeDefaultSystemDevice if directional => Value::fixed(0u32),
        kAudioDevicePropertyLatency | kAudioDevicePropertySafetyOffset if directional => {
            Value::fixed(0u32)
        }
        kAudioDevicePropertyPreferredChannelsForStereo if directional => {
            Value::Fixed(bytes_of(&[1u32, 2]))
        }
        kAudioDevicePropertyPreferredChannelLayout if directional => channel_layout(),
        _ => return None,
    })
}

fn stream_property(
    state: &State,
    stream: AudioObjectID,
    selector: AudioObjectPropertySelector,
) -> Option<Value> {
    let is_input = stream == INPUT_STREAM_ID;
    Some(match selector {
        kAudioObjectPropertyBaseClass => Value::fixed(kAudioObjectClassID),
        kAudioObjectPropertyClass => Value::fixed(kAudioStreamClassID),
        kAudioObjectPropertyOwner => Value::fixed(DEVICE_ID),
        kAudioObjectPropertyOwnedObjects => Value::array::<AudioObjectID>(&[]),
        kAudioObjectPropertyCustomPropertyInfoList => no_custom_properties(),
        kAudioStreamPropertyIsActive => Value::fixed(u32::from(
            active_flag(state, stream).load(Ordering::Relaxed),
        )),
        kAudioStreamPropertyDirection => Value::fixed(u32::from(is_input)),
        kAudioStreamPropertyTerminalType => Value::fixed(if is_input {
            kAudioStreamTerminalTypeMicrophone
        } else {
            kAudioStreamTerminalTypeSpeaker
        }),
        kAudioStreamPropertyStartingChannel => Value::fixed(1u32),
        kAudioStreamPropertyLatency => Value::fixed(0u32),
        kAudioStreamPropertyVirtualFormat | kAudioStreamPropertyPhysicalFormat => {
            Value::fixed(format(state.sample_rate()))
        }
        kAudioStreamPropertyAvailableVirtualFormats
        | kAudioStreamPropertyAvailablePhysicalFormats => {
            let formats = DEVICE
                .sample_rates
                .iter()
                .map(|rate| AudioStreamRangedDescription {
                    mFormat: format(*rate),
                    mSampleRateRange: range(rate),
                });
            Value::array(&formats.collect::<Vec<_>>())
        }
        _ => return None,
    })
}

fn streams(scope: AudioObjectPropertyScope) -> &'static [AudioObjectID] {
    match scope {
        kAudioObjectPropertyScopeGlobal => &[INPUT_STREAM_ID, OUTPUT_STREAM_ID],
        kAudioObjectPropertyScopeInput => &[INPUT_STREAM_ID],
        kAudioObjectPropertyScopeOutput => &[OUTPUT_STREAM_ID],
        _ => &[],
    }
}

fn active_flag(state: &State, stream: AudioObjectID) -> &AtomicBool {
    if stream == INPUT_STREAM_ID {
        &state.input_active
    } else {
        &state.output_active
    }
}

fn no_custom_properties() -> Value {
    Value::Array {
        bytes: Vec::new(),
        item_size: size_of::<AudioServerPlugInCustomPropertyInfo>(),
    }
}

fn range(rate: &f64) -> AudioValueRange {
    AudioValueRange {
        mMinimum: *rate,
        mMaximum: *rate,
    }
}

/// Packed, interleaved 32-bit float.
fn format(sample_rate: f64) -> AudioStreamBasicDescription {
    let bytes_per_frame = DEVICE.channels * size_of::<f32>() as u32;
    AudioStreamBasicDescription {
        mSampleRate: sample_rate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat
            | kAudioFormatFlagsNativeEndian
            | kAudioFormatFlagIsPacked,
        mBytesPerPacket: bytes_per_frame,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytes_per_frame,
        mChannelsPerFrame: DEVICE.channels,
        mBitsPerChannel: 8 * size_of::<f32>() as u32,
        mReserved: 0,
    }
}

/// An `AudioChannelLayout`, which ends in a variable-length array.
fn channel_layout() -> Value {
    let header = [
        kAudioChannelLayoutTag_UseChannelDescriptions,
        0, // no channel bitmap
        DEVICE.channels,
    ];
    let mut bytes = bytes_of(&header);
    debug_assert_eq!(
        bytes.len(),
        offset_of!(AudioChannelLayout, mChannelDescriptions)
    );
    for channel in 0..DEVICE.channels {
        bytes.extend(bytes_of(&[AudioChannelDescription {
            mChannelLabel: kAudioChannelLabel_Left + channel,
            mChannelFlags: 0,
            mCoordinates: [0.0; 3],
        }]));
    }
    Value::Fixed(bytes)
}

fn is_settable(object: AudioObjectID, selector: AudioObjectPropertySelector) -> bool {
    match object {
        DEVICE_ID => selector == kAudioDevicePropertyNominalSampleRate,
        INPUT_STREAM_ID | OUTPUT_STREAM_ID => matches!(
            selector,
            kAudioStreamPropertyIsActive
                | kAudioStreamPropertyVirtualFormat
                | kAudioStreamPropertyPhysicalFormat
        ),
        _ => false,
    }
}

/// Set a property for which `is_settable` is true.
///
/// # Safety
/// `data` is valid for reading `size` bytes.
unsafe fn set(
    state: &State,
    object: AudioObjectID,
    address: &AudioObjectPropertyAddress,
    size: usize,
    data: *const c_void,
) -> Result<(), OSStatus> {
    match address.mSelector {
        kAudioDevicePropertyNominalSampleRate => {
            let rate = unsafe { read::<f64>(size, data) }?;
            change_sample_rate(state, rate, ILLEGAL)
        }
        kAudioStreamPropertyIsActive => {
            let active = unsafe { read::<u32>(size, data) }? != 0;
            if active_flag(state, object).swap(active, Ordering::Relaxed) != active {
                notify_changed(state, object, address);
            }
            Ok(())
        }
        kAudioStreamPropertyVirtualFormat | kAudioStreamPropertyPhysicalFormat => {
            let wanted = unsafe { read::<AudioStreamBasicDescription>(size, data) }?;
            // Only the sample rate may differ from the current format.
            if bytes_of(&[wanted]) != bytes_of(&[format(wanted.mSampleRate)]) {
                return Err(UNSUPPORTED_FORMAT);
            }
            change_sample_rate(state, wanted.mSampleRate, UNSUPPORTED_FORMAT)
        }
        _ => Err(UNSUPPORTED),
    }
}

/// # Safety
/// `data` is valid for reading `size` bytes.
unsafe fn read<T: Plain>(size: usize, data: *const c_void) -> Result<T, OSStatus> {
    if size == size_of::<T>() {
        Ok(unsafe { data.cast::<T>().read_unaligned() })
    } else {
        Err(BAD_SIZE)
    }
}

fn change_sample_rate(state: &State, rate: f64, unsupported: OSStatus) -> Result<(), OSStatus> {
    let index = DEVICE
        .sample_rates
        .iter()
        .position(|supported| *supported == rate)
        .ok_or(unsupported)?;
    if rate != state.sample_rate() {
        request_sample_rate(index);
    }
    Ok(())
}

fn notify_changed(state: &State, object: AudioObjectID, address: &AudioObjectPropertyAddress) {
    if let Some(host) = state.host()
        && let Some(properties_changed) = host.PropertiesChanged
    {
        // SAFETY: `host` is the interface the host gave to `Initialize`.
        unsafe { properties_changed(host, object, 1, address) };
    }
}

// Entry points

/// # Safety
/// `address` is null or valid for the call.
unsafe fn resolve<'a>(
    driver: AudioServerPlugInDriverRef,
    object: AudioObjectID,
    address: *const AudioObjectPropertyAddress,
) -> Result<(&'static State, &'a AudioObjectPropertyAddress, Value), OSStatus> {
    let state = state(driver.cast())?;
    let address = unsafe { address.as_ref() }.ok_or(ILLEGAL)?;
    Ok((state, address, lookup(state, object, address)?))
}

pub(crate) unsafe extern "C" fn has_property(
    driver: AudioServerPlugInDriverRef,
    object: AudioObjectID,
    _client_pid: pid_t,
    address: *const AudioObjectPropertyAddress,
) -> Boolean {
    unsafe { resolve(driver, object, address) }.is_ok().into()
}

pub(crate) unsafe extern "C" fn is_property_settable(
    driver: AudioServerPlugInDriverRef,
    object: AudioObjectID,
    _client_pid: pid_t,
    address: *const AudioObjectPropertyAddress,
    out_settable: *mut Boolean,
) -> OSStatus {
    status(
        unsafe { resolve(driver, object, address) }.and_then(|(_, address, _)| {
            if out_settable.is_null() {
                return Err(ILLEGAL);
            }
            let settable = is_settable(object, address.mSelector);
            unsafe { out_settable.write(settable.into()) };
            Ok(())
        }),
    )
}

pub(crate) unsafe extern "C" fn get_property_data_size(
    driver: AudioServerPlugInDriverRef,
    object: AudioObjectID,
    _client_pid: pid_t,
    address: *const AudioObjectPropertyAddress,
    _qualifier_size: UInt32,
    _qualifier: *const c_void,
    out_size: *mut UInt32,
) -> OSStatus {
    status(
        unsafe { resolve(driver, object, address) }.and_then(|(_, _, value)| {
            if out_size.is_null() {
                return Err(ILLEGAL);
            }
            unsafe { out_size.write(value.size() as u32) };
            Ok(())
        }),
    )
}

pub(crate) unsafe extern "C" fn get_property_data(
    driver: AudioServerPlugInDriverRef,
    object: AudioObjectID,
    _client_pid: pid_t,
    address: *const AudioObjectPropertyAddress,
    qualifier_size: UInt32,
    qualifier: *const c_void,
    capacity: UInt32,
    out_size: *mut UInt32,
    out_data: *mut c_void,
) -> OSStatus {
    status(
        unsafe { resolve(driver, object, address) }.and_then(|(_, _, value)| {
            if out_size.is_null() || out_data.is_null() {
                return Err(ILLEGAL);
            }
            unsafe {
                let size = value.write(
                    qualifier_size as usize,
                    qualifier,
                    capacity as usize,
                    out_data,
                )?;
                out_size.write(size as u32);
            }
            Ok(())
        }),
    )
}

pub(crate) unsafe extern "C" fn set_property_data(
    driver: AudioServerPlugInDriverRef,
    object: AudioObjectID,
    _client_pid: pid_t,
    address: *const AudioObjectPropertyAddress,
    _qualifier_size: UInt32,
    _qualifier: *const c_void,
    size: UInt32,
    data: *const c_void,
) -> OSStatus {
    status(
        unsafe { resolve(driver, object, address) }.and_then(|(state, address, _)| {
            if !is_settable(object, address.mSelector) {
                return Err(UNSUPPORTED);
            }
            if data.is_null() {
                return Err(ILLEGAL);
            }
            unsafe { set(state, object, address, size as usize, data) }
        }),
    )
}
