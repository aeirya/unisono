# Unisono

A minimal native macOS 13+ menu bar app for singing pitch practice. It listens to the default microphone, estimates one sustained fundamental pitch locally, and displays the nearest equal-tempered note (with octave) and frequency, e.g. `A4 · 440.2 Hz`.

## Run

1. On a Mac with Xcode 15 or newer, open `Unisono.xcodeproj` and select the **Unisono** scheme and **My Mac** destination.
2. Press **Run** (`⌘R`). Unisono is menu-bar-only; it does not open a window or show in the Dock.
3. Allow the microphone permission prompt. Sing a sustained note and watch the menu bar. Click the title to see the status, pause/resume listening, or quit.
4. If access is denied, enable **Unisono** in **System Settings → Privacy & Security → Microphone**, then click **Resume microphone**. If permission does not refresh, relaunch the app.

From Terminal (on macOS with Xcode):

```sh
xcodebuild -project Unisono.xcodeproj -scheme Unisono -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Unisono.xcodeproj -scheme Unisono -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

The `CODE_SIGNING_ALLOWED=NO` override is for CI/build checks, not installation on another Mac. Build and run from Xcode with normal local signing for microphone access.

## How it works

`MicrophoneMonitor` requests permission, captures the default input using `AVAudioEngine`, and sends sample copies to a serial analysis queue. `PitchDetector` uses a YIN-style cumulative normalized difference and parabolic lag interpolation, rejecting silence, weak and unreliable estimates. `PitchNote` maps Hz to the nearest 12-tone equal-tempered note using A4 = 440 Hz. The UI is only `UnisonoApp` (SwiftUI `MenuBarExtra`).

Analysis uses a rolling 8,192-sample window and refreshes about every 4,096 samples (roughly 11 updates/s at 44.1 kHz). The reliable pitch range is approximately **75–1,100 Hz**. A weakly voiced, noisy, polyphonic, or silent input shows `Unisono` instead of a stale reading. There is no recording, audio upload, telemetry, reference tone, practice mode, or history.

Tests generate sine waves at 110, 220, 440, 523.25 and 880 Hz, a harmonic-rich 220 Hz signal, silence, low-level audio and unpitched noise. The GitHub Actions macOS job builds the app and runs the XCTest suite. Automated synthetic-signal tests do **not** verify real microphone behavior or the actual system permission prompt, which require interactive testing on a Mac.
