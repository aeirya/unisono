# Unisono

A minimal native macOS 13+ menu bar app for singing pitch practice. It listens to the default microphone, estimates one sustained fundamental pitch locally, and displays the nearest equal-tempered note (with octave) and frequency, e.g. `A4 · 440.2 Hz`.

## Run

1. On a Mac with Xcode 15 or newer, open `Unisono.xcodeproj` and select the **Unisono** scheme and **My Mac** destination.
2. Press **Run** (`⌘R`). Unisono starts in the menu bar without a Dock icon.
3. Allow the microphone permission prompt. Click the **Unisono waveform icon** in the menu bar to open the live panel, then sing a sustained note. The panel shows the note, frequency, and mic level. It also lets you pause, resume, or quit.
4. If access is denied, enable **Unisono** in **System Settings → Privacy & Security → Microphone**, then click **Resume mic**. If permission does not refresh, relaunch the app.

The mic meter shows the average signal level in dBFS, relative to the microphone's digital maximum (0 dBFS). It still updates when there is no reliable note. Brief peaks trigger the loud and near clipping indicators. This is a guide to input gain, not a measurement of sound pressure in the room.

Use **Boost mic** to temporarily raise a supported microphone's system input volume to about 95%. **Restore mic** returns to the saved level. Unisono also attempts to restore it when you pause, quit, or switch microphones. If you changed the system input level yourself after the boost, Unisono keeps your newer setting. After an unexpected exit, the panel can offer to restore the saved level.

Turn on **Show note in menu bar** to replace the waveform with a live note such as `C♯3`. The waveform returns during silence or when the mic is paused.

The pitch panel stays open when recording starts, even if macOS hides the waveform to make room for its microphone indicator. Open Unisono again from Finder to bring back the panel if the menu bar item is hidden.

Turn on **Show floating widget** for a compact view of the note, frequency, and mic level. Drag it anywhere on screen and Option-click to toggle whether it stays above other apps. Use the same checkbox to hide it.

Control-click the Unisono menu bar button or click the gear in the widget to open Preferences. Set the acceptable pitch range and graph orientation there. Right-click the widget for Expand/Collapse, Hide and Mute, Preferences, and Quit. Expand the widget and click the crossed-eye button in its bottom-right corner to mute and hide the app; click the menu bar icon to restore the widget. Option-click the widget to toggle whether it stays above other apps.

From Terminal (on macOS with Xcode):

```sh
xcodebuild -project Unisono.xcodeproj -scheme Unisono -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Unisono.xcodeproj -scheme Unisono -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

The `CODE_SIGNING_ALLOWED=NO` override is for CI/build checks, not installation on another Mac. Build and run from Xcode with normal local signing for microphone access.

## How it works

`MicrophoneMonitor` requests permission, captures the default input using `AVAudioEngine`, and sends sample copies to a serial analysis queue. `PitchDetector` uses a YIN-style cumulative normalized difference and parabolic lag interpolation, rejecting silence, weak and unreliable estimates. `PitchNote` maps Hz to the nearest 12-tone equal-tempered note using A4 = 440 Hz. An AppKit status item opens the SwiftUI pitch panel.

Analysis uses a rolling 8,192-sample window and refreshes about every 4,096 samples (roughly 11 updates/s at 44.1 kHz). The reliable pitch range is approximately **75–1,100 Hz**. The note and frequency clear when there is no reliable estimate. There is no recording, audio upload, telemetry, reference tone, practice mode, or history.

The GitHub Actions macOS job builds the app, runs the pitch and level XCTest suite, and checks the native status button, panel reopening, and rendered readouts with a synthetic A4. Microphone capture and the system permission prompt can be checked interactively on a Mac.
