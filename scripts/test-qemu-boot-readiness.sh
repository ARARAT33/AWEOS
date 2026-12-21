#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-qemu-readiness.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT

BUILD_DIR="$TEMP_ROOT/build"
FAKE_BIN="$TEMP_ROOT/bin"
mkdir -p "$BUILD_DIR" "$FAKE_BIN"
printf x > "$BUILD_DIR/AWEOS-x86_64.iso"

cat > "$FAKE_BIN/qemu-system-x86_64" <<'QEMU'
#!/bin/sh
set -eu
printf '%s\n' "$@" > "$AWEOS_QEMU_ARGS_LOG"
debug_log=""
debug_flags=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -D) shift; debug_log="${1:-}" ;;
        -d) shift; debug_flags="${1:-}" ;;
    esac
    shift
done
[ -n "$debug_log" ] || { echo "ERROR: QEMU did not receive -D debug log path." >&2; exit 23; }
[ -n "$debug_flags" ] || { echo "ERROR: QEMU did not receive -d debug flags." >&2; exit 24; }
printf 'fake QEMU debug trace flags=%s\n' "$debug_flags" > "$debug_log"
cat "$AWEOS_QEMU_FAKE_LOG"
QEMU
chmod 0755 "$FAKE_BIN/qemu-system-x86_64"

# A rootfs hand-off marker alone must never be treated as a successful desktop boot.
printf '%s\n' 'AWEOS ROOTFS READY: mode=aweui' > "$TEMP_ROOT/rootfs-only.log"
if PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/rootfs-only.log" \
    AWEOS_QEMU_ARGS_LOG="$TEMP_ROOT/qemu-rootfs-only.args" \
    bash "$SCRIPT_DIR/run-qemu-tests.sh" "$BUILD_DIR" bios > "$TEMP_ROOT/rootfs-only.out" 2>&1; then
    echo "ERROR: QEMU boot test accepted rootfs hand-off without compositor readiness." >&2
    exit 1
fi
grep -Fq 'rootfs hand-off alone is not desktop readiness' "$TEMP_ROOT/rootfs-only.out"

# The explicit compositor first-frame marker is required for an AYUI boot pass.
printf '%s\n' \
    'AWEOS ROOTFS READY: mode=aweui' \
    'AWEOS COMPOSITOR READY: session=ayui backend=winit first-frame=1' \
    > "$TEMP_ROOT/compositor-ready.log"
PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/compositor-ready.log" \
    AWEOS_QEMU_ARGS_LOG="$TEMP_ROOT/qemu-bios.args" \
    bash "$SCRIPT_DIR/run-qemu-tests.sh" "$BUILD_DIR" bios > "$TEMP_ROOT/compositor-ready.out" 2>&1
grep -Fq 'SUCCESS: AWEOS BIOS boot reached a running AYUI compositor.' "$TEMP_ROOT/compositor-ready.out"
grep -Fxq -- '-D' "$TEMP_ROOT/qemu-bios.args"
grep -Fxq -- "$BUILD_DIR/qemu-bios-debug.log" "$TEMP_ROOT/qemu-bios.args"
grep -Fxq -- '-d' "$TEMP_ROOT/qemu-bios.args"
grep -Fxq -- 'int,guest_errors,cpu_reset' "$TEMP_ROOT/qemu-bios.args"
grep -Fq 'fake QEMU debug trace flags=int,guest_errors,cpu_reset' "$BUILD_DIR/qemu-bios-debug.log"

# A headless AYUI session is a real compositor process serving Wayland
# clients but renders no first frame; the boot test must accept it with an
# explicit headless success message, never as a windowed first-frame pass.
printf '%s\n' \
    'AWEOS ROOTFS READY: mode=aweui' \
    'AWEOS COMPOSITOR READY: session=ayui backend=headless first-frame=0' \
    > "$TEMP_ROOT/headless-ready.log"
PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/headless-ready.log" \
    AWEOS_QEMU_ARGS_LOG="$TEMP_ROOT/qemu-headless.args" \
    bash "$SCRIPT_DIR/run-qemu-tests.sh" "$BUILD_DIR" bios > "$TEMP_ROOT/headless-ready.out" 2>&1
grep -Fq 'SUCCESS: AWEOS BIOS boot reached a running AYUI headless Wayland session' "$TEMP_ROOT/headless-ready.out"

# A present OVMF image must run the UEFI path with the same readiness checks.
printf x > "$TEMP_ROOT/OVMF.fd"
AWEOS_OVMF_FIRMWARE="$TEMP_ROOT/OVMF.fd" \
    PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/compositor-ready.log" \
    AWEOS_QEMU_ARGS_LOG="$TEMP_ROOT/qemu-uefi.args" \
    bash "$SCRIPT_DIR/run-qemu-tests.sh" "$BUILD_DIR" uefi > "$TEMP_ROOT/uefi-ready.out" 2>&1
grep -Fq 'SUCCESS: AWEOS UEFI boot reached a running AYUI compositor.' "$TEMP_ROOT/uefi-ready.out"
grep -Fxq -- "$BUILD_DIR/qemu-uefi-debug.log" "$TEMP_ROOT/qemu-uefi.args"
test -s "$BUILD_DIR/qemu-uefi-debug.log"

# A kernel panic must never be masked by a readiness marker: the panic check
# must take precedence over any ROOTFS/COMPOSITOR marker in the same log.
printf '%s\n' \
    'AWEOS ROOTFS READY: mode=aweui' \
    'AWEOS COMPOSITOR READY: session=ayui backend=winit first-frame=1' \
    'Kernel panic - not syncing: Attempted to kill init!' \
    > "$TEMP_ROOT/panic-with-marker.log"
if PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/panic-with-marker.log" \
    AWEOS_QEMU_ARGS_LOG="$TEMP_ROOT/qemu-panic.args" \
    bash "$SCRIPT_DIR/run-qemu-tests.sh" "$BUILD_DIR" bios > "$TEMP_ROOT/panic-with-marker.out" 2>&1; then
    echo "ERROR: QEMU boot test accepted a kernel panic because a readiness marker was present." >&2
    exit 1
fi
grep -Fq 'FAIL: kernel/root-filesystem failure detected' "$TEMP_ROOT/panic-with-marker.out"

# A readiness marker must never compensate for an abnormal QEMU exit: a
# crashed or killed emulator is a failed boot even if its log shows markers.
cat > "$FAKE_BIN/qemu-crash" <<'CRASH'
#!/bin/sh
echo 'AWEOS ROOTFS READY: mode=aweui'
echo 'AWEOS COMPOSITOR READY: session=ayui backend=winit first-frame=1'
exit 70
CRASH
chmod 0755 "$FAKE_BIN/qemu-crash"
sed 's#qemu-system-x86_64#qemu-crash#' "$SCRIPT_DIR/run-qemu-tests.sh" > "$TEMP_ROOT/run-qemu-crash.sh"
if AWEOS_OVMF_FIRMWARE="$TEMP_ROOT/OVMF.fd" \
    PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/crash-with-marker.log" \
    AWEOS_QEMU_ARGS_LOG="$TEMP_ROOT/qemu-crash.args" \
    bash "$TEMP_ROOT/run-qemu-crash.sh" "$BUILD_DIR" bios > "$TEMP_ROOT/crash-with-marker.out" 2>&1; then
    echo "ERROR: QEMU boot test accepted an abnormal emulator exit because a readiness marker was present." >&2
    exit 1
fi
grep -Fq 'FAIL: QEMU exited with status 70 during BIOS boot.' "$TEMP_ROOT/crash-with-marker.out"

# Missing OVMF must be a hard failure, never a silently skipped UEFI test.
if AWEOS_OVMF_FIRMWARE="$TEMP_ROOT/missing-ovmf.fd" \
    PATH="$FAKE_BIN:$PATH" AWEOS_QEMU_FAKE_LOG="$TEMP_ROOT/compositor-ready.log" \
    bash "$SCRIPT_DIR/run-qemu-tests.sh" "$BUILD_DIR" uefi > "$TEMP_ROOT/uefi-missing.out" 2>&1; then
    echo "ERROR: QEMU boot test silently accepted a missing OVMF firmware image." >&2
    exit 1
fi
grep -Fq 'ERROR: OVMF firmware not found; UEFI boot test is required.' "$TEMP_ROOT/uefi-missing.out"

echo "PASS: QEMU boot validation requires compositor readiness and cannot skip UEFI firmware."
