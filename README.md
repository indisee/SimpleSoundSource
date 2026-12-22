# SimpleSoundSource

A macOS menu bar app that controls where the audio of each running program goes. A program can play as
usual, be silenced, play on another output device, or be sent to a virtual device that recording software
sees as an input. The last one records a single program while everything else keeps playing on the
speakers.

The project has two parts: the app (Swift, SwiftUI) and the virtual loopback device, an audio server
plug-in written in Rust. See [docs/design.md](docs/design.md) for how they work.

## Requirements

- macOS 26 or later on Apple Silicon.
- Xcode with Swift 6 (tested with Xcode 27.2, Swift 6.4). The standalone Command Line Tools may not be
  enough: with Swift 6.2.1 the release build crashed the compiler and the tests did not find the `Testing`
  module.
- A Rust toolchain with support for the 2024 edition (tested with Rust 1.100).

## Build

From the repository root:

```sh
scripts/build-app.sh
```

This builds `build/SimpleSoundSource.app` with the driver inside it. Start it with:

```sh
open build/SimpleSoundSource.app
```

By default the build is signed ad-hoc. macOS ties the audio capture permission to the app's code
signature, so an ad-hoc signed build asks for it again after every rebuild, while a build signed with a
stable identity keeps the grant. To sign with a certificate from your keychain, put its name in
`SIGN_IDENTITY`:

```sh
SIGN_IDENTITY="<certificate name>" scripts/build-app.sh
```

## Install the driver

The virtual device comes from a driver that is installed once. Click the menu bar icon, open the settings with the gear button,
then click **Install** next to "Driver: not installed". macOS asks for an administrator password, and
audio in all apps is interrupted for a moment. The driver is copied to `/Library/Audio/Plug-Ins/HAL/`.

"Muted" and real output devices work without the driver. The "SimpleSoundSource" destination needs it.

## Usage

The window lists the programs that are playing sound. For each one, choose where its sound goes:

| Destination | Where the program is heard |
|---|---|
| System output (default) | on the normal output, as without the app |
| Muted | nowhere |
| SimpleSoundSource | only on the virtual device, for a recorder to pick up |
| The name of an output device | only on that device |

The speaker button beside the destination, "Also play on system output", is available when the destination
is the virtual device or an output device. With it on, the program is sent there and also keeps playing on
the normal output.

With "System output" the app does not touch the program's audio at all.

A route is remembered and applied again when the program or the app starts. A running program with a saved route
stays in the list while it is silent, so the route can be changed back. Saved routes of programs that are
not running are listed in the settings window, opened with the gear button. Several instances of a program are
listed separately; instances that cannot be told apart by anything but their process ID share one saved
route. When the app quits, every program returns to normal output.

A warning sign in a row means that the route is not applied. Point at the sign to read why:

- "Destination unavailable — playing as usual": the destination is not there, because the output device was
  disconnected or the driver is not installed. The tooltip does not say which of the two.
- "Could not route this source": setting up the route failed.

**Launch at login** in the settings window starts the app with the system.

### Recording

Set the program's destination to "SimpleSoundSource" (turn on the speaker button to keep hearing it), then choose **SimpleSoundSource** as the
input (microphone) in the recording software, for example in QuickTime Player's new audio recording.

## Permissions

- **System audio recording.** The app needs it to capture a program's audio; macOS asks the first time.
  If it is missing, macOS usually reports no error and the captured audio is silent. When macOS does refuse
  the capture, the row shows "Permission needed" with an **Open Settings** button. That button and **Audio
  capture permission…** in the settings window open System Settings → Privacy & Security → Screen &
  System Audio Recording, where the permission can be granted.
- **Microphone.** The recording software, not this app, may ask for microphone access to read the
  "SimpleSoundSource" input.
- **Administrator password.** Asked only to install, update or remove the driver.

## Command line

The app's executable has options for debugging. List the audio processes and output devices:

```sh
build/SimpleSoundSource.app/Contents/MacOS/SimpleSoundSource --list
```

Route one process without saving the route, for 10 seconds or, without `--seconds`, until Ctrl-C:

```sh
build/SimpleSoundSource.app/Contents/MacOS/SimpleSoundSource --route <pid> record --seconds 10
```

The route is `off`, `record`, `both`, `normal` or `device:<UID>`, with a UID from `--list`. When run from a
terminal, macOS may ask for the audio capture permission on behalf of the terminal application.

Print whether the driver is installed (`installed`, `notInstalled` or `outdated`):

```sh
build/SimpleSoundSource.app/Contents/MacOS/SimpleSoundSource --driver-state
```

## Uninstall

1. In the app's window, turn off **Launch at login** and click **Remove** next to "Driver: installed".
2. Click **Quit** and delete the app.
3. Delete the saved routes:

   ```sh
   defaults delete org.simplesoundsource.app
   ```

The driver can also be removed without the app. This interrupts audio in all apps for a moment:

```sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/SimpleSoundSource.driver && sudo killall coreaudiod
```

## Known limitations

- The virtual device also appears as an output in system menus. Choosing it as the system output sends all
  sound into the recording, and nothing is heard. Anything else that plays into it is recorded too.
- Routed sound is delayed slightly, by up to a few tens of milliseconds by design; the delay has not been
  measured. There is no compensation or alignment with video.
- Every running process of a program with a saved route is tapped, whether or not it is playing. The
  destination device is therefore kept active, and the macOS audio capture indicator is expected to stay on
  while that program is open.
- A program that plays audio from a helper process is listed under the helper or its owning application,
  as the system reports it.
- Audio that a program renders without sending it to an audio device, such as an offline export, cannot be
  captured.
- macOS usually reports no error when the audio capture permission is missing: the captured audio is then
  silent. Only when macOS refuses the capture does the row show "Permission needed" with **Open Settings**.
  See [Permissions](#permissions).
- There is exactly one virtual device, stereo, at 48000 or 44100 Hz.
- macOS 26 or later and Apple Silicon only.
- The build is not notarized.

## Project layout

```
app/       Swift package: SSSCore (logic), SSSAudio (CoreAudio), SimpleSoundSource (the app)
driver/    Rust audio server plug-in
scripts/   build-app.sh, build-driver.sh, loopback-check.swift
docs/      design, results of checks
```

## Development

Run the tests:

```sh
cargo test --manifest-path driver/Cargo.toml
swift test --package-path app
```

Build the driver bundle alone:

```sh
scripts/build-driver.sh
```

With the driver installed, check the virtual device end to end (plays a tone into it and measures its
input). Reading the input needs the microphone permission for the terminal application:

```sh
swift scripts/loopback-check.swift
```

The app offers **Update** only when the `CFBundleVersion` in `driver/bundle/Info.plist` differs from the
installed one, so raise it when the driver changes.

What has been verified so far, and what has not, is recorded in [docs/spikes.md](docs/spikes.md).

## Roadmap

- Per-source volume.
- Several virtual devices.
- Recording a source to a file from the app itself.

## License

MIT. See [LICENSE](LICENSE).
