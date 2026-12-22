//! Zero-timestamp arithmetic for the device clock.

/// The most recent point at which the device's sample time and the host clock
/// are known to coincide.
pub struct ZeroTimestamp {
    pub sample_time: f64,
    pub host_time: u64,
    pub seed: u64,
}

/// `anchor_host`: host time when I/O started. `host_ticks_per_period`:
/// host ticks in one zero-timestamp period at the current sample rate.
pub fn zero_timestamp(
    now_host: u64,
    anchor_host: u64,
    host_ticks_per_period: f64,
    period_frames: u32,
) -> ZeroTimestamp {
    let periods = (now_host.saturating_sub(anchor_host) as f64 / host_ticks_per_period) as u64;
    let offset = (periods as f64 * host_ticks_per_period) as u64;
    ZeroTimestamp {
        sample_time: periods as f64 * f64::from(period_frames),
        host_time: anchor_host.wrapping_add(offset),
        // The timeline never changes under one anchor, so the seed is fixed.
        seed: 1,
    }
}

/// Host ticks in `period_frames` frames; one tick lasts
/// `timebase_numer / timebase_denom` nanoseconds.
pub fn host_ticks_per_period(
    sample_rate: f64,
    period_frames: u32,
    timebase_numer: u32,
    timebase_denom: u32,
) -> f64 {
    let period_ns = f64::from(period_frames) * 1e9 / sample_rate;
    period_ns * f64::from(timebase_denom) / f64::from(timebase_numer)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ticks_per_period_at_48k() {
        // 16384 frames at 48 kHz = 341_333_333.3 ns; timebase 125/3 ns per tick
        let t = host_ticks_per_period(48000.0, 16384, 125, 3);
        assert!((t - 8_192_000.0).abs() < 1.0);
    }

    #[test]
    fn zero_timestamp_advances_one_period_at_a_time() {
        let z = zero_timestamp(1_000 + 2 * 8_192_000 + 5, 1_000, 8_192_000.0, 16384);
        assert_eq!(z.sample_time, 2.0 * 16384.0);
        assert_eq!(z.host_time, 1_000 + 2 * 8_192_000);
    }

    #[test]
    fn no_drift_at_44_1k_over_more_than_ten_minutes() {
        const RATE: u128 = 44100;
        const PERIOD: u32 = 16384;
        const ANCHOR: u64 = 1 << 40;
        let ticks = host_ticks_per_period(RATE as f64, PERIOD, 125, 3);
        // 1700 periods of 16384 frames are 631 s.
        for k in 0..=1700u64 {
            // The exact host time of period `k`, rounded down to a whole tick.
            let exact =
                (u128::from(k) * u128::from(PERIOD) * 1_000_000_000 * 3 / (RATE * 125)) as u64;
            let z = zero_timestamp(ANCHOR + exact + 1, ANCHOR, ticks, PERIOD);
            assert_eq!(z.sample_time, (k * u64::from(PERIOD)) as f64, "period {k}");
            assert!((z.host_time - ANCHOR).abs_diff(exact) <= 1, "period {k}");
        }
    }

    #[test]
    fn zero_timestamp_before_first_period_is_anchor() {
        let z = zero_timestamp(1_500, 1_000, 8_192_000.0, 16384);
        assert_eq!((z.sample_time, z.host_time), (0.0, 1_000));
    }
}
