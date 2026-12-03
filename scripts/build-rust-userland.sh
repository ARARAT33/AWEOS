#!/usr/bin/env bash
# Build the AWEOS Rust workspace for the x86-64 architectural baseline.
set -euo pipefail

BUILD_DIR="${1:-build}"
CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-target}"
RUST_CPU_FLAGS="${AWEOS_RUST_CPU_FLAGS:--C target-cpu=x86-64}"
export CARGO_TARGET_DIR
mkdir -p "$BUILD_DIR"

# Preserve any caller flags, but append the AWEOS baseline target policy.
RUSTFLAGS="${RUSTFLAGS:+${RUSTFLAGS} }${RUST_CPU_FLAGS}" cargo build --workspace --release

RUST_BINS=(
    aweui
    aweui-installer
    aweui-settings
    aweui-control-center
    aweui-file-manager
    aweui-terminal
    aweui-system-monitor
    aweui-diagnostics
    aweui-text-editor
    aweui-calculator
    aweui-firstboot-setup
    aweui-user-app-template
)

for binary in "${RUST_BINS[@]}"; do
    source="${CARGO_TARGET_DIR}/release/${binary}"
    [ -x "$source" ] || {
        echo "ERROR: required Rust binary is missing or not executable: $source" >&2
        exit 1
    }
    bash "$(dirname "${BASH_SOURCE[0]}")/check-x86-64-baseline-isa.sh" "$source" || {
        echo "ERROR: Rust userland binary violates the x86-64 baseline: ${binary}" >&2
        exit 1
    }
    install -D -m 0755 "$source" "$BUILD_DIR/${binary}"
done
