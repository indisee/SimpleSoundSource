# Spikes

Results of the up-front checks and of the checks of the first version.

## Muting process tap

The code was a throwaway script and is no longer in the repository. Tested on
macOS 26.7.3.

### What was run

A run from a shell that had no system audio recording permission, against one
process that CoreAudio reported as running output. The script was given that
process ID and a duration of 5 seconds.

### What was observed

```
tapping and muting, process is running: true
  1s  peak 0.0000  callbacks 96
  2s  peak 0.0000  callbacks 93
  3s  peak 0.0000  callbacks 94
  4s  peak 0.0000  callbacks 94
  5s  peak 0.0000  callbacks 94
stopping: --seconds 5 elapsed
```

- The process tap and the private aggregate device (tap only, no sub-devices)
  were created, and the IOProc was called about 94 times a second.
- No CoreAudio call reported an error, including during cleanup. The exit code
  was 0.
- Every captured peak was zero. The cause was the missing system audio
  recording permission: macOS reports no error and delivers silence. With the
  permission the tap delivers audio (see [v1 verification](#v1-verification)).
- Whether the process was muted was not checked by listening.

## Driver load and loopback

Code: `driver/`, `scripts/build-driver.sh`, `scripts/loopback-check.swift`.

### What is checked without installing

- `cargo test` in `driver/` runs `tests/plugin_smoke.rs`, which drives the
  plug-in through its C function table with a fake host: properties, sample rate
  changes, and a pattern written to the output and read back from the input.
- `scripts/build-driver.sh` produces an ad-hoc signed bundle that passes
  `codesign --verify`.

This does not show that the audio server loads the plug-in. The steps below do.
They were run on macOS 26.7 with the ad-hoc signed bundle.

### Manual checks

Run from Terminal in the repository root. Installing needs an administrator
password and interrupts audio in all apps for a moment.

1. Note the current default devices in System Settings > Sound, then build and
   install:

   ```sh
   scripts/build-driver.sh
   sudo rm -rf /Library/Audio/Plug-Ins/HAL/SimpleSoundSource.driver && sudo cp -R build/SimpleSoundSource.driver /Library/Audio/Plug-Ins/HAL/ && sudo killall coreaudiod
   ```

   Expected: the default output and input are the same as before.

   Result: installed, and the audio server loaded the plug-in. Whether the default
   devices stayed the same was not recorded.

2. Check that the device is listed:

   ```sh
   system_profiler SPAudioDataType | grep -A6 SimpleSoundSource
   ```

   Expected: one device with 2 input and 2 output channels.

   Result: "SimpleSoundSource" is listed with 2 input channels, 2 output
   channels, 48000 Hz, transport Virtual.

   If it is missing, read the log. If the cause is the signature, the signing
   approach has to change.

   ```sh
   log show --last 2m --predicate 'process == "coreaudiod" OR process CONTAINS "Core-Audio-Driver"'
   ```

3. Play a tone through the device and measure it at the input. Allow microphone
   access for Terminal if asked; without it the input is silent.

   ```sh
   swift scripts/loopback-check.swift; echo "exit $?"
   ```

   Expected: `peak=0.5…`, `exit 0`, and nothing audible.

   Result: `peak=0.5`, `exit 0`.

4. Measure without playing anything:

   ```sh
   swift scripts/loopback-check.swift --listen 3; echo "exit $?"
   ```

   Expected: `peak=0.0`, `exit 0`.

   Result: `peak=0.0`, `exit 0`.

So macOS loads a locally signed Rust plug-in, and audio played into the device
comes back at its input unchanged in level.

The script uses one CoreAudio IOProc for both directions. An earlier version
based on `AVAudioEngine` read only silence from the device while a tone was
playing into it; the cause was not investigated.

To remove the driver:

```sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/SimpleSoundSource.driver && sudo killall coreaudiod
```

## v1 verification

Measured with the built app and the system audio recording permission granted. A
command-line player played a 440 Hz test tone at 44.1 kHz, the player's process
was routed, and the input of the virtual device (running at 48000 Hz) was
measured.

| Route | Input of the virtual device |
|---|---|
| SimpleSoundSource | the tone at 440 Hz, peak 0.055; the sample rate conversion keeps the pitch |
| SimpleSoundSource, also on system output | the same on the device's input |
| Muted | silent |

After a route ended the input was silent again, and no private aggregate device
or process was left.

Not verified yet:

- by listening: what is heard on the speakers or another output with each route;
- silencing one of several running instances of the same program;
- quitting a program while it is routed;
- the menu bar window on screen;
- installing and removing the driver through the app;
- a restart of the audio server while routes are active;
- a route being restored after its source or the app restarts;
- force quit of the app returning every source to normal output;
- a recorder's file holding only the routed source while other audio plays;
- a 10-minute recording without clicks or drift.
