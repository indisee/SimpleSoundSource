//! Loopback buffer indexed by absolute sample time.

use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU64, Ordering};

/// Ring of interleaved frames: what is written at a sample position can be
/// read back at the same position for the next `buffer_frames` frames.
///
/// Sample positions use wrapping arithmetic, so the timeline may cross
/// `u64::MAX`. Nothing here allocates, locks or panics after `new`.
pub struct LoopBuffer {
    samples: UnsafeCell<Box<[f32]>>,
    /// Position just past the newest written frame.
    end: AtomicU64,
    frames: u64,
    channels: usize,
}

// SAFETY: the samples are accessed without synchronization. The caller must
// ensure that `write`, `read` and `clear` never run concurrently with each
// other: they are called from the device's real-time I/O thread, or while no
// I/O is running.
unsafe impl Sync for LoopBuffer {}

impl LoopBuffer {
    /// # Panics
    /// If `buffer_frames` is not a power of two or `channels` is zero.
    pub fn new(buffer_frames: usize, channels: u32) -> Self {
        assert!(buffer_frames.is_power_of_two() && channels > 0);
        let channels = channels as usize;
        Self {
            samples: UnsafeCell::new(vec![0.0; buffer_frames * channels].into_boxed_slice()),
            end: AtomicU64::new(0),
            frames: buffer_frames as u64,
            channels,
        }
    }

    /// Store interleaved frames at absolute sample position `sample_time`.
    ///
    /// A trailing partial frame is ignored. A write that ends a whole buffer
    /// or more behind the newest frame starts a new timeline.
    pub fn write(&self, sample_time: u64, interleaved: &[f32]) {
        let count = (interleaved.len() / self.channels) as u64;
        if count == 0 {
            return;
        }
        let new_end = sample_time.wrapping_add(count);
        let mut end = self.end.load(Ordering::Relaxed);
        if new_end.wrapping_sub(end) as i64 <= -(self.frames as i64) {
            self.clear();
            end = sample_time;
        }

        // Skip frames that fall outside the window this write leaves behind.
        let latest = if new_end.wrapping_sub(end) as i64 > 0 {
            new_end
        } else {
            end
        };
        let oldest = latest.wrapping_sub(self.frames);
        let skip = (oldest.wrapping_sub(sample_time) as i64).max(0) as u64;

        // Silence the positions jumped over, which hold an earlier lap.
        let gap = sample_time.wrapping_sub(end) as i64;
        for i in 0..(gap.max(0) as u64).min(self.frames) {
            self.frame_mut(end.wrapping_add(i)).fill(0.0);
        }

        let chunks = interleaved.chunks_exact(self.channels);
        for (i, frame) in chunks.enumerate().skip(skip as usize) {
            self.frame_mut(sample_time.wrapping_add(i as u64))
                .copy_from_slice(frame);
        }
        self.end.store(latest, Ordering::Relaxed);
    }

    /// Fill `out` from position `sample_time`; frames never written, or
    /// written more than `buffer_frames` ago, read as 0.0.
    pub fn read(&self, sample_time: u64, out: &mut [f32]) {
        out.fill(0.0);
        let end = self.end.load(Ordering::Relaxed);
        for (i, frame) in out.chunks_exact_mut(self.channels).enumerate() {
            let position = sample_time.wrapping_add(i as u64);
            // 1 is the newest frame, `self.frames` the oldest one still held.
            let age = end.wrapping_sub(position);
            if age >= 1 && age <= self.frames {
                frame.copy_from_slice(self.frame_mut(position));
            }
        }
    }

    pub fn clear(&self) {
        // SAFETY: see `unsafe impl Sync`.
        unsafe { (&mut *self.samples.get()).fill(0.0) };
        self.end.store(0, Ordering::Relaxed);
    }

    /// The slot of one frame. Callers drop it before asking for another.
    #[allow(clippy::mut_from_ref)]
    fn frame_mut(&self, position: u64) -> &mut [f32] {
        let start = (position % self.frames) as usize * self.channels;
        // SAFETY: see `unsafe impl Sync`; no other reference into the
        // samples is alive while this one is used.
        unsafe { &mut (&mut *self.samples.get())[start..start + self.channels] }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn read_returns_what_was_written() {
        let b = LoopBuffer::new(8, 2);
        b.write(0, &[0.1, 0.2, 0.3, 0.4]);
        let mut out = [9.0f32; 4];
        b.read(0, &mut out);
        assert_eq!(out, [0.1, 0.2, 0.3, 0.4]);
    }

    #[test]
    fn wraps_around_the_end() {
        let b = LoopBuffer::new(8, 2);
        let data: Vec<f32> = (0..8).map(|i| i as f32).collect(); // 4 frames at 6..10
        b.write(6, &data);
        let mut out = [0.0f32; 8];
        b.read(6, &mut out);
        assert_eq!(&out[..], &data[..]);
    }

    #[test]
    fn unwritten_frames_read_as_silence() {
        let b = LoopBuffer::new(8, 2);
        let mut out = [9.0f32; 4];
        b.read(100, &mut out);
        assert_eq!(out, [0.0; 4]);
    }

    #[test]
    fn stale_frames_read_as_silence() {
        let b = LoopBuffer::new(8, 2);
        b.write(0, &[1.0, 1.0]);
        b.write(8, &[0.5, 0.5]); // same slot, one lap later
        let mut out = [9.0f32; 2];
        b.read(0, &mut out); // position 0 is a lap behind
        assert_eq!(out, [0.0, 0.0]);
    }

    fn read<const N: usize>(b: &LoopBuffer, sample_time: u64) -> [f32; N] {
        let mut out = [9.0f32; N];
        b.read(sample_time, &mut out);
        out
    }

    #[test]
    fn skipped_frames_read_as_silence() {
        let b = LoopBuffer::new(4, 1);
        b.write(0, &[1.0, 2.0, 3.0, 4.0]);
        b.write(6, &[7.0]); // positions 4 and 5 are never written
        assert_eq!(read(&b, 3), [4.0, 0.0, 0.0, 7.0]);
    }

    #[test]
    fn jump_longer_than_the_buffer_leaves_only_the_new_frames() {
        let b = LoopBuffer::new(4, 1);
        b.write(0, &[1.0, 2.0, 3.0, 4.0]);
        b.write(101, &[5.0]);
        assert_eq!(read(&b, 98), [0.0, 0.0, 0.0, 5.0]);
    }

    #[test]
    fn write_longer_than_the_buffer_keeps_the_last_lap() {
        let b = LoopBuffer::new(4, 1);
        b.write(0, &[1.0, 2.0, 3.0, 4.0, 5.0, 6.0]);
        assert_eq!(read(&b, 0), [0.0, 0.0, 3.0, 4.0, 5.0, 6.0, 0.0]);
    }

    #[test]
    fn late_write_does_not_overwrite_newer_frames() {
        let b = LoopBuffer::new(4, 1);
        b.write(4, &[5.0, 6.0, 7.0, 8.0]);
        b.write(3, &[30.0, 50.0]); // position 3 has already left the window
        assert_eq!(read(&b, 3), [0.0, 50.0, 6.0, 7.0, 8.0]);
    }

    #[test]
    fn write_a_lap_behind_restarts_the_timeline() {
        let b = LoopBuffer::new(4, 1);
        b.write(100, &[1.0, 2.0, 3.0, 4.0]);
        b.write(0, &[5.0, 6.0]);
        assert_eq!(read(&b, 0), [5.0, 6.0, 0.0]);
        assert_eq!(read(&b, 102), [0.0, 0.0]);
    }

    #[test]
    fn positions_wrap_around_u64_max() {
        let b = LoopBuffer::new(8, 1);
        b.write(u64::MAX - 1, &[1.0, 2.0, 3.0, 4.0]);
        assert_eq!(read(&b, u64::MAX - 1), [1.0, 2.0, 3.0, 4.0]);
        assert_eq!(read(&b, 0), [3.0, 4.0]);
    }

    #[test]
    fn empty_and_partial_frames_are_harmless() {
        let b = LoopBuffer::new(8, 2);
        b.write(u64::MAX, &[]);
        b.read(u64::MAX, &mut []);
        b.write(0, &[1.0, 2.0, 3.0]);
        assert_eq!(read(&b, 0), [1.0, 2.0, 0.0]);
    }

    #[test]
    fn clear_silences_everything() {
        let b = LoopBuffer::new(8, 2);
        b.write(0, &[1.0, 1.0]);
        b.clear();
        assert_eq!(read(&b, 0), [0.0, 0.0]);
    }

    #[test]
    fn can_be_shared_between_threads() {
        fn assert_sync<T: Sync>() {}
        assert_sync::<LoopBuffer>();
    }
}
