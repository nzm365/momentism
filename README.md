# Momentism

**M**y **O**wn **M**inimal **E**qualizer, **N**oise & **T**ransparency **I**nterface for **S**ennheiser **M**OMENTUM.

English | [日本語](README.ja.md)

A background app that changes the settings of the Sennheiser MOMENTUM 5 Wireless from Windows and the Mac.
Noise cancellation, transparency, the equalizer and more, from your computer instead of your phone.
I made it because the official app (Sennheiser Smart Control Plus) has no desktop version.
What follows describes the Windows version. The Mac version is covered under [Mac version](#mac-version).

> **This is unofficial software.** It is not affiliated with Sennheiser or Sonova.
> Please read the [disclaimer](#disclaimer) before using it.

![The Sound page](docs/screenshot-en.png)

It runs against a real device (M5AEBT, firmware 6.21.5). In the self-test of 2026-12-04, all 7 read items and
all 25 write items passed.

## Features

- Battery, codec and sample rate, firmware, and whether it is charging
- Noise cancellation and transparency, adaptive mode, wind noise reduction
- Bass boost, spatial audio, head tracking
- Equalizer (8 bands, ±6 dB) with presets you can name and save
- On-head detection, Smart Pause, auto answer, Comfort Call, transparency during calls
- Auto power off, tones and voice prompts, touch-control lock, battery protection
- Connect and disconnect (it does not reconnect on its own while disconnected)
- Settings to start with Windows and to not use Bluetooth audio
- Japanese and English UI

The close button leaves the app in the tray. Quit it from the tray menu.
Settings changed on the headphones or in the phone app show up in this window too.

## Download

Get `momentism-<version>-windows-x64.zip` from [Releases](https://github.com/nzm365/momentism/releases/latest),
unpack it and run `momentism.exe`. There is no installer.

- It is not code-signed, so SmartScreen may warn on first run ("More info" → "Run anyway")
- Settings are stored in `%APPDATA%\momentism`
- To remove it, turn the two switches on the App page back off, then delete the executable and the settings folder

## Requirements

- Windows 11 (Windows 10 is not supported)
- The headphones **paired with Windows over Bluetooth** (audio can stay on USB)
- Hold the power button for 5 seconds to enter pairing mode (20 seconds resets the headphones)

Settings travel over Bluetooth Classic (GAIA on RFCOMM). Control over USB or BLE did not work.

### If you don't want Bluetooth audio

Once paired, Windows also tries to use the headphones as a Bluetooth audio device (A2DP for music, HFP for calls).
If you listen over USB, turn on **"Don't use Bluetooth audio"** on the App page. It takes ten seconds or so
(on the Windows side, it disables the Audio Sink, Hands-Free and AVRCP services).

Everything in this app keeps working with the switch on (GAIA, used for settings, is a separate service and
connects over RFCOMM).
Pressing Disconnect in the app then drops the Bluetooth link between the headphones and Windows completely.
With the switch off, Windows keeps them connected as an audio device after you disconnect.

## Usage

```powershell
.\momentism.exe
```

| Option | What it does |
|---|---|
| `--hidden` | Starts in the tray without opening the window |
| `--page=1` | Chooses the first page to show (0: Noise control, 1: Sound, 2: Wearing & calls, 3: Headphones, 4: App) |
| `--lang=en` / `--lang=ja` | Fixes the UI language. Without it, the app follows the Windows display language |
| `--selftest=result.txt` | Checks every item on the real device (read → change → read back → restore), writes the result and exits |
| Environment variable `MOMENTUM_LOG` | Appends every command sent and received to the given file |
| Environment variable `MOMENTUM_PROBE` | Subscribes to notifications from every feature number 0–31. Use it to investigate unknown features |

Turning on "Start with Windows" registers the executable's current location with `--hidden`.
If you move the executable, switch it off and on again.

Settings flip briefly during `--selftest`. Quit the tray app first.

## Building

Visual Studio is not needed. The project uses the GNU flavour of Rust and MinGW-w64.

```powershell
winget install Rustlang.Rustup
rustup default stable-x86_64-pc-windows-gnu
winget install BrechtSanders.WinLibs.POSIX.UCRT
```

Open a new terminal, then run:

```powershell
cargo test
cargo build --release
```

`scripts\package.ps1` makes the distribution zip. It collects the executable and the license files under `dist\`.

## Layout

| File | Role |
|---|---|
| `src/gaia.rs` | Building and parsing GAIA V3 frames |
| `src/device.rs` | Connecting, sending commands, interpreting responses and notifications |
| `src/main.rs` | Glue to the window, tray, single-instance handling |
| `src/presets.rs` | Reading and writing saved equalizer presets |
| `src/system.rs` | Start with Windows, and disabling and restoring the Bluetooth audio services |
| `src/icon.rs` | Icon drawing |
| `ui/app.slint` | The window (Slint) |
| `lang/` | Translations (gettext .po) |
| `reference/` | Small programs used during the investigation |
| `scripts/package.ps1` | Builds the distribution zip |

## Mac version

![The Sound page on the Mac](docs/screenshot-mac-en.png)

`mac/` holds a Mac version written in SwiftUI. It does what the Windows version does, with these differences.

- It lives in the menu bar instead of the tray. Closing the window leaves it in the menu bar; quit it from the menu bar menu
- There is no "Don't use Bluetooth audio". Disconnect closes only this app's channel and leaves the audio connection alone
- Auto start is "Open at login" on the App page
- Presets are stored in `~/Library/Application Support/momentism`

It runs against a real device (M5AEBT, firmware 6.21.5) on macOS 27.2. In the self-test of 2026-12-05, all 7 read items and
all 25 write items passed.

It has been tested on a single Apple silicon Mac running macOS 27.2. macOS 14 to 26 and Intel Macs are build targets,
but the app has not been run on them.

### Requirements

- macOS 14 or later (both Apple silicon and Intel)
- The headphones **paired with the Mac over Bluetooth** (audio can stay on USB)

### Download

Get `momentism-<version>-macos.zip` from [Releases](https://github.com/nzm365/momentism/releases/latest),
unpack it and put `Momentism.app` in the Applications folder or anywhere you like.

It is not notarized by Apple, so macOS blocks it the first time. To open it:

1. Open `Momentism.app`. When macOS says it cannot be opened, press "Done"
2. Open System Settings → Privacy & Security and press "Open Anyway" near the bottom
3. Choose "Open Anyway" in the confirmation and authenticate with your password or Touch ID

After that, macOS asks for permission to use Bluetooth. It asks again whenever you replace the app with another version.

To remove it, turn "Open at login" back off, then delete the app and `~/Library/Application Support/momentism`.

### Building

You need Xcode, or the Command Line Tools (`xcode-select --install`).

```sh
mac/scripts/test.sh
mac/scripts/build-app.sh
open mac/build/Momentism.app
```

`mac/scripts/package.sh` makes the distribution zip (it needs Xcode). It collects the app and the license files under `dist/`.
The distributed app is always signed ad hoc.

If the keychain has an "Apple Development" certificate, the build signs with it. Without one the build signs ad hoc, and
macOS asks for the Bluetooth permission again after every rebuild. You can create the certificate in Xcode under Settings → Accounts → Manage Certificates.

### Launch options

Put them after `--args`, as in `open mac/build/Momentism.app --args --page=1`.

| Option | What it does |
|---|---|
| `--hidden` | Starts in the menu bar without opening the window |
| `--page=1` | Chooses the first page to show (same numbers as the Windows version) |
| `--lang=en` / `--lang=ja` | Fixes the UI language. Without it, the app follows the macOS language setting |
| `--demo` | Opens the window with sample data. It does not connect over Bluetooth and sends nothing |
| `--probe=result.txt` | Only reads every item on the real device, writes the result and exits. It changes no settings |
| `--selftest=result.txt` | The same self-test as the Windows version. Quit the menu bar app first |
| `--log=file` or environment variable `MOMENTUM_LOG` | Appends every command sent and received to the given file |

### Layout

| File | Role |
|---|---|
| `mac/Sources/MomentismCore/` | GAIA frames, interpreting commands and state, presets (the part that depends on neither the window nor Bluetooth) |
| `mac/Sources/Momentism/Bluetooth.swift` | Connecting with IOBluetooth (RFCOMM) |
| `mac/Sources/Momentism/DeviceController.swift` | Connection flow, reconnecting, the state shown in the window |
| `mac/Sources/Momentism/*View.swift`, `Pages.swift`, `Controls.swift` | The window (SwiftUI) |
| `mac/Sources/Momentism/Selftest.swift` | `--probe` and `--selftest` |
| `mac/Resources/` | Info.plist and translations (`Localizable.strings`) |
| `mac/Tests/` | Tests |
| `mac/scripts/` | Building, testing, icon drawing |

The source strings are English; the translation is in `mac/Resources/ja.lproj/Localizable.strings`.
`mac/scripts/make-icon.swift` draws the app icon, and the icons inside the window are SF Symbols.

## Translating

The source strings are English, written as `@tr("…")` in `ui/app.slint`. Adding a language takes three steps.

1. Copy `lang/ja/LC_MESSAGES/momentism.po` to `lang/<language code>/LC_MESSAGES/` and translate each `msgstr`
   (for `Segoe UI`, put the name of the UI font for that language)
2. Add the folder name and the Windows primary language ID to the table in `pick_language` in `src/main.rs`
3. Rebuild

Names of saved presets are not translated.

## How it talks to the headphones

The app looks for the GAIA service (UUID `a2129ff3-081b-4c45-8afe-469d9c4842ec`) among paired devices and
exchanges Qualcomm GAIA V3 frames over RFCOMM.

```text
FF 03 <length:u16> 04 95 <command:u16> <payload>
```

Bits 7–8 of the command ID give the kind (request / notification `|0x0080` / response `|0x0100` / error `|0x0180`).

The command table draws on the two sources below. Only numbers and value ranges were used; no code was copied.

- [PROTOCOL.md in Oein/sennheiser-desktop-client](https://github.com/Oein/sennheiser-desktop-client/blob/main/PROTOCOL.md) (an analysis for the MOMENTUM 4 / ACCENTUM)
- [Ariazonaa/momentum-control](https://github.com/Ariazonaa/momentum-control) (MIT)

What has been confirmed on the MOMENTUM 5 is in the constants and tests in `src/device.rs`.

Do not send GAIA to the iAP2 channel (UUID `00000000-deca-fade-deca-deafdecacaff`).
There is a report of another model powering off.

## What is not known yet

- How the middle of the noise control range sounds
- What that value does while adaptive mode is on
- Codec numbers (`0x0B` is shown as USB and `0x05` as aptX HD; others are shown as their number)
- The meaning of notification `0x3681`, which comes from the same feature as spatial audio

When the official app connects, this app's connection may drop once. It reconnects by itself.

My Sound, preferred audio mode, Sound Zones, switching multipoint and renaming the headphones are not supported.

## Disclaimer

This software is a hobby project by an individual and is not affiliated with Sennheiser or Sonova.
It is neither endorsed nor supported by them. "Sennheiser" and "MOMENTUM" are trademarks of their respective owners.

It comes with no warranty. The author is not liable for any damage that results from using it.
That includes faults in the headphones and effects on the manufacturer's warranty. See [LICENSE](LICENSE) for details.

Things to know before you use it:

- It uses an undocumented protocol, based on reverse-engineered findings
- It has been tested on a single device (M5AEBT, firmware 6.21.5)
- A firmware update may stop it from working or make it misbehave
- "Don't use Bluetooth audio" changes a Windows setting (the same switch restores it)
- Fixes and answers to questions are not guaranteed

If the headphones start behaving oddly, quit the app and check the settings in the official app.

## License

The source code is under the [MIT license](LICENSE).

The window of the Windows version uses [Slint](https://slint.dev) under its royalty-free license for desktop applications.
The Slint attribution that license requires is on the App page. If you distribute a modified build, keep it.

The licenses of the other libraries contained in the executable are collected in `THIRD-PARTY-LICENSES.txt` in the zip.

## Icons

There are no image files; `src/icon.rs` draws the icons from formulas.

| Where | Design | Size |
|---|---|---|
| Executable | White headphones on a rounded blue plate | 8 sizes from 16 to 256 px in one .ico |
| Title bar, taskbar | Same | 64 px |
| Notification area (tray) | Single-colour headphones, no plate | The tray's actual size |
| Navigation inside the window | Segoe Fluent Icons | 16 px |

Small sizes are redrawn with thicker strokes rather than scaled down.
The tray colour follows the Windows mode at startup. After changing the mode, restart the app.

`cargo test -- --ignored dump_previews` writes the icons to `target/preview-*.ico`.
Plain `--ignored` also runs a test that toggles the Bluetooth audio setting on the real device.
