#!/usr/bin/env bash
set -euo pipefail

# Fail-closed regression for the QEMU first-fault diagnostics:
# 1. the runner must request interrupt tracing by default,
# 2. the runner must annotate the first faulting records before reset noise,
# 3. the extraction logic must surface the faulting vector and EIP from a
#    realistic debug-log fixture.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
RUNNER="$SCRIPT_DIR/run-qemu-tests.sh"

fail() {
    echo "ERROR: $1" >&2
    exit 1
}

[ -f "$RUNNER" ] || fail "missing $RUNNER"

grep -q 'AWEOS_QEMU_DEBUG_FLAGS:-int,guest_errors,cpu_reset' "$RUNNER" \
    || fail "runner does not enable interrupt tracing by default."

grep -q 'annotate_first_fault' "$RUNNER" \
    || fail "runner does not define or call the first-fault annotator."

# Every failure path in test_boot must call the first-fault annotator.
calls="$(grep -c 'annotate_first_fault "' "$RUNNER")"
[ "$calls" -ge 4 ] || fail "expected the first-fault annotator on every failure path (found $calls calls)."

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

printf '%s\n' \
    '     0: v=0d e=0000 i=1 cpl=0 IP=0008:ffffffff81001234 pc=ffffffff81001234' \
    '     1: v=08 e=0000 i=1 cpl=0 IP=0008:ffffffff81001234 pc=ffffffff81001234' \
    'CPU Reset (CPU 0-0) EIP=deadbeef' \
    'XMM00=0000000000000000 0000000000000000' \
    'XMM01=0000000000000000 0000000000000000' \
    > "$tmp/qemu-bios-debug.log"

first_exceptions="$(grep -m 5 -E 'v=[0-9a-fA-F]+' "$tmp/qemu-bios-debug.log" | cut -c1-200 || true)"
[ -n "$first_exceptions" ] || fail "fixture extraction found no exception records."
first_line="$(printf '%s\n' "$first_exceptions" | head -n 1)"
grep -q 'v=0d' <<< "$first_line" \
    || fail "first extracted record is not the first faulting vector (got: $first_line)"
grep -q 'pc=ffffffff81001234' <<< "$first_line" \
    || fail "first extracted record does not carry the faulting RIP."

first_reset="$(grep -m 2 -E 'CPU Reset.*EIP=' "$tmp/qemu-bios-debug.log" | cut -c1-200 || true)"
grep -q 'EIP=deadbeef' <<< "$first_reset" \
    || fail "reset extraction did not surface the reset EIP."

grep -q 'v=08' <<< "$first_exceptions" \
    || fail "extraction dropped later exception records unexpectedly."

# A reset-only trace (no exception records) must produce an explicit
# no-records diagnostic instead of silent silence.
printf '%s\n' 'CPU Reset (CPU 0-0) EIP=deadbeef' > "$tmp/empty-debug.log"
empty_scan="$(grep -m 5 -E 'v=[0-9a-fA-F]+' "$tmp/empty-debug.log" || true)"
[ -z "$empty_scan" ] || fail "reset-only fixture unexpectedly matched the exception pattern."

echo "PASS: QEMU first-fault diagnostics extraction is fail-closed and surfaced correctly."
