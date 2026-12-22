# SimpleSoundSource: design

## Overview

SimpleSoundSource is a macOS menu bar tool that controls where the audio of each running program goes. For
every process that is producing sound it offers a route: play as usual, mute, send to another output
device, or send to a virtual device that recording software sees as a microphone.

Two use cases drive the design:

1. **Silence or move one source.** Several programs play at once (a game engine editor, a build running
   tests with sound, a video in the browser) and one of them should be muted or moved to different
   speakers without touching the others.
2. **Record one source in isolation.** A recorder such as OBS or QuickTime should capture the audio of one
   program and nothing else, while other audio keeps playing on the speakers.

Target platform: macOS 26 or later, Apple Silicon.

## Goals

- A menu bar app lists the sources that are currently producing sound.
- Each source gets a route (see [Routes](#routes)).
- The system has a virtual device named "SimpleSoundSource" that recorders see as an input.
- Several running instances of the same program are listed separately and can be told apart.
- A chosen route is remembered and restored the next time the source or the tool starts.

## Non-goals

- Equalizer and effects.
- Notarized distribution, a .pkg installer, auto-update.
- Intel Macs and macOS older than 26.
- Programs that render audio internally without sending it to an audio device (for example an offline
  video export): there is nothing to capture.

## Roadmap

Planned right after the first version, each with its own design:

- Per-source volume.
- Multiple virtual devices.
- Recording a source to a file from the tool itself.

The first version keeps these cheap to add:

- the driver describes its device with data (name, identifier, buffer size); adding a second device also
  needs changes in the plug-in, which is wired to the first record and to fixed object IDs;
- a route to another output device stores a device identifier; the recording routes are fixed cases;
- audio copied from a tap to its destination passes through a single function, which is where a volume
  multiplier and file recording attach.

## Constraints

- Audio that is not routed through the tool (the "as usual" route) is never affected: no clicks, dropouts
  or added delay.
- A crash of the tool or the driver must not leave system audio broken. When the app quits or crashes,
  every source returns to normal output on its own.
- The tool never changes the system default output device.

## Alternatives considered

**Loopback driver plus system process taps (chosen).** The driver exposes a device with an output and an
input: whatever is played into the output can be read from the input. The app captures a process's audio
with the macOS process tap API (available since macOS 14.2) and plays it into the virtual device or into
another real device. The driver stays small and knows nothing about processes; all logic lives in the app.
BlackHole and Loopback are built this way.

**Input-only driver fed through shared memory.** The device would have no visible output, but the app and
the driver would need their own communication channel. Audio server plug-ins run in a sandboxed system
process where inter-process communication is restricted, which makes this the riskiest part of the system
for no user-visible gain.

**Driver as the default output device that splits audio by process.** This is how such tools worked before
process taps existed. It requires taking over the system output, which violates the constraints above, and
is considerably more complex.

## Design

Two components in one repository.

### Driver: `SimpleSoundSource.driver` (Rust)

- A macOS audio server plug-in (AudioServerPlugIn), built as a `cdylib`, packaged into a `.driver` bundle
  with an `Info.plist`, installed into `/Library/Audio/Plug-Ins/HAL/`.
- One device, "SimpleSoundSource", with one output stream and one input stream: stereo, 32-bit float,
  48 kHz and 44.1 kHz.
- Loopback through a ring buffer between output and input. The system mixes multiple output clients.
- The device clock is derived from host time; there is no hardware behind it.
- The audio I/O path does not allocate, take locks or panic. A panic never crosses the C boundary.
- No volume or mute controls; the device passes audio through unchanged.

Rust is used because the plug-in interface is a plain C ABI and the I/O path must run without a runtime:
no garbage collection and no implicit reference counting.

### App: `SimpleSoundSource.app` (Swift, SwiftUI)

- Lives in the menu bar and has no Dock icon. Clicking the icon opens the source list.
- **One row per sound source.** A source is a process that is currently outputting audio. Processes of the
  same program are not merged. A running program with a saved route other than "as usual" stays listed while
  silent, so the route can be cleared. Saved routes of programs that are not running are listed in the
  settings window. Processes that output no audio are not listed.
- **Row naming.** The name and icon come from the owning application: a browser's audio comes from a
  helper process, but the row reads "Google Chrome", not "Chrome Helper". A label that names what the
  instance has open (from a labeling rule) is always appended, as in "Editor — MyProject"; a helper
  process's name is appended only when several rows share a name.
- **Instance labels.** A label comes from the first of these that applies: a labeling rule for that
  program, the helper process's own name, the PID. A labeling rule maps a bundle identifier prefix to a
  command-line argument whose value identifies the instance (typically a project or document path; the
  label is its last path component). The app ships with a small built-in table of rules; the Unity editor
  and its `-projectPath` argument is one entry.
- **Capture.** Each source with a route other than "as usual" gets its own process tap and a private
  aggregate device; an I/O callback copies the tap to the destination device.
- **Permission.** Capturing requires the system audio recording permission
  (`NSAudioCaptureUsageDescription`); macOS asks once. Without it macOS usually reports no error and the
  captured audio is silent; a row shows "Permission needed" only when macOS refuses the tap. The
  button "Audio capture permission…" in the settings window opens the Settings pane.
- **Footer.** A gear button on the right with a menu: Settings… and Quit.
- **Settings window.** Saved routes of programs that are not running; the permission button; driver status
  with an install, update or remove button; launch at login.

### Routes

| Destination | Where the source is heard |
|---|---|
| System output (default) | on its normal output |
| Muted | nowhere |
| SimpleSoundSource | only on the virtual device |
| Another output device | only on the chosen device |

For the virtual device and for another output device, "Also play on system output" sends the source there
and keeps it on its normal output as well.

With the "System output" destination the tool does not touch the process at all.

### Persistence

- A route is stored under the owning application's bundle identifier plus the source's stable instance
  detail, when it has one (the value from a labeling rule, or a helper's bundle identifier). PIDs are never
  stored.
- A source without a stable detail shares one saved route with every source of that application.
- Routes are kept in UserDefaults.
- When a process with a saved route appears, the route is applied automatically.
- If the destination is unavailable (driver not installed, device disconnected), the source plays as usual
  and its row shows a warning.

### Driver installation

- A button in the app copies the bundle into `/Library/Audio/Plug-Ins/HAL/` and restarts the audio server.
  macOS asks for an administrator password, and audio in all apps is interrupted briefly.
- The bundle is signed locally (developer certificate or ad-hoc).
- Removal works the same way.

## Known limitations

- **Delay.** Rerouted audio is delayed by up to a few tens of milliseconds. There is no latency
  compensation or alignment with video. Long recordings must not drift.
- **Visible output.** The virtual device also appears as an output system-wide. Anything that plays into
  it directly ends up in the recording too.

## Risks to verify first

Each of these is checked with a short experiment before the main work:

1. macOS 26 loads a locally signed plug-in from `/Library/Audio/Plug-Ins/HAL/` and lists its device as
   both input and output.
2. A minimal Rust plug-in is loaded by the audio server without errors.
3. A muting process tap silences one instance of a program while other instances of the same program keep
   playing.
4. A process tap is torn down cleanly when its process exits.

## Acceptance criteria

- With several instances of one program open and one of them playing, the list names each instance
  distinctly; the "off" route silences the chosen one while other audio keeps playing.
- With "SimpleSoundSource" selected as the input in QuickTime and a source set to "recording only", the
  recorded file contains that source and none of the other audio that played at the same time.
- A route is restored after the source restarts and after the tool restarts.
- Force-quitting the tool returns every source to normal output.
- A 10-minute recording through the virtual device has no clicks and no drift.

## Implementation notes

- References for the plug-in interface: Apple's NullAudio and SimpleAudioDriver samples, and BlackHole.
  BlackHole is GPL-3.0, so it serves as an API reference only; no code is copied from it.
- Automated tests cover route, naming and persistence logic and the driver's buffer and clock arithmetic.
  The audio path is verified by hand against the acceptance criteria.
