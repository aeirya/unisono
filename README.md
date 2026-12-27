# Unisono

Unisono is a native macOS pitch monitor for singing practice. The main window shows the detected note, tuning offset, recent pitch trace, microphone level, and input controls. A compact floating widget and menu bar item stay available while the main window is closed.

## Build and run

Install the Rust toolchain and Apple Command Line Tools, then run:

```sh
./scripts/build-app.sh
open build/Unisono.app
```

The local build targets this Mac's CPU and current macOS version. It is ad-hoc signed for local use; distribution signing and notarization are not configured.

Allow microphone access on first use. If access is denied, enable Unisono in **System Settings → Privacy & Security → Microphone**, then resume capture from the main window or widget.

## Use

- The floating widget is visible by default. Drag it to reposition it; Option-click toggles whether it stays above other apps.
- Open **Settings** from the main window or widget to change menu bar display, widget visibility, pitch tolerance, and graph orientation.
- The menu bar icon opens a compact live panel. Control-click it for settings.
- **Boost mic** temporarily raises supported input volume to about 95%. **Restore mic** returns the saved level. Unisono also attempts to restore it when pausing, quitting, or switching microphones. If the system level changed after boosting, Unisono keeps the newer value.

The level meter reports average input in dBFS and flags brief loud or near-clipping peaks. It measures the digital input signal, not sound pressure in the room.

## Implementation

Swift owns macOS audio capture, windows, settings, the menu bar, and widget. Rust handles pitch estimation, level math, and pitch-to-note conversion through the C interface in `rust/include/unisono_core.h`.

Analysis uses an 8,192-sample window and refreshes about every 2,048 samples, roughly 22 times per second at 44.1 kHz. The reliable pitch range is approximately 75–1,100 Hz. Audio is processed locally; there is no recording, upload, telemetry, practice mode, or saved pitch history.

Run the Rust core checks with:

```sh
cargo test --locked --manifest-path rust/unisono-core/Cargo.toml
```
