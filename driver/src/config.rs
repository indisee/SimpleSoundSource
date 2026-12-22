//! The virtual devices, described as data.

/// Static description of one virtual loopback device.
pub struct DeviceConfig {
    pub name: &'static str,
    pub uid: &'static str,
    pub model_uid: &'static str,
    pub channels: u32,
    /// Supported sample rates in Hz.
    pub sample_rates: &'static [f64],
    /// Loop buffer length in frames; a power of two.
    pub buffer_frames: usize,
    /// Frames between two zero timestamps.
    pub zero_timestamp_period: u32,
}

/// Every device the driver publishes.
pub const DEVICES: &[DeviceConfig] = &[DeviceConfig {
    name: "SimpleSoundSource",
    uid: "SimpleSoundSource:device:0",
    model_uid: "SimpleSoundSource:model",
    channels: 2,
    sample_rates: &[48000.0, 44100.0],
    buffer_frames: 65536,
    zero_timestamp_period: 16384,
}];
