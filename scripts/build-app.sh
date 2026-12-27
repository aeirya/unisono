#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"
arch=$(uname -m)
system_version=$(sw_vers -productVersion)
sdk_version=$(xcrun --show-sdk-version)
sdk_root=$(xcrun --show-sdk-path)
build_dir="$repo_root/build"
app="$build_dir/Unisono.app"

"$repo_root/scripts/build-rust-core.sh" "$build_dir/rust"
swiftc -O -Xlinker -dead_strip -target "$arch-apple-macosx$system_version" -sdk "$sdk_root" \
  -I "$repo_root/rust/include" Unisono/*.swift \
  -L "$build_dir/rust" -lunisono_core -o "$build_dir/Unisono"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$build_dir/Unisono" "$app/Contents/MacOS/Unisono"
cp Unisono/Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Unisono/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Unisono "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.aeirya.unisono "$app/Contents/Info.plist"
plutil -replace LSMinimumSystemVersion -string "$system_version" "$app/Contents/Info.plist"
codesign --force --deep --sign - --entitlements Unisono/Unisono.entitlements "$app"
printf 'Built %s for %s on macOS %s (SDK %s)\n' "$app" "$arch" "$system_version" "$sdk_version"
