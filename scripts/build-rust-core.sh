#!/bin/sh
set -eu
export PATH="$HOME/.cargo/bin:$PATH"

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output_dir=${1:?usage: build-rust-core.sh OUTPUT_DIR}
rust_target=$(rustc -vV | sed -n 's/^host: //p')
cargo build --locked --release --manifest-path "$repo_root/rust/unisono-core/Cargo.toml" --target "$rust_target"
mkdir -p "$output_dir"
cp "$repo_root/rust/unisono-core/target/$rust_target/release/libunisono_core.a" "$output_dir/libunisono_core.a"
