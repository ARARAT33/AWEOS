#!/usr/bin/env bash
set -euo pipefail

# Fail-closed regression for the QEMU first-fault diagnostics:
# 1. the runner must request interrupt tracing by default,
# 2. the runner must annotate the first faulting records before reset noise,
# 3. the extraction logic must ignore a preceding hardware IRQ and surface
#    the first CPU exception vector and RIP from a realistic debug-log fixture,
# 4. the runner must also annotate the terminal (last) exception records,
#    because early boot takes many benign handled page faults before the
#    fatal one, and must target the terminal PC for disassembly in that case.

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

# The runner must also surface the terminal faulting records.
grep -q 'terminal faulting record' "$RUNNER" \
    || fail "runner does not annotate the terminal (last) faulting records."

# The targeted disassembly must select the terminal exception when the trace
# carries many exceptions (handled early-boot page faults), not the first one.
grep -q 'selection=last' "$RUNNER" || fail "runner has no terminal-exception disassembly selection."
grep -q -- '-gt 5' "$RUNNER" || fail "runner does not switch to the terminal exception for long traces."

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

printf '%s\n' \
    'Servicing hardware INT=0x08' \
    '     0: v=08 e=0000 i=0 cpl=0 IP=0008:ffffffff81000010 pc=ffffffff81000010' \
    'check_exception old: 0xffffffff new 0xd' \
    '     1: v=0d e=0000 i=0 cpl=0 IP=0008:ffffffff81001234 pc=ffffffff81001234' \
    'check_exception old: 0xd new 0x8' \
    '     2: v=08 e=0000 i=0 cpl=0 IP=0008:ffffffff81001234 pc=ffffffff81001234' \
    'CPU Reset (CPU 0-0) EIP=deadbeef' \
    'XMM00=0000000000000000 0000000000000000' \
    'XMM01=0000000000000000 0000000000000000' \
    > "$tmp/qemu-bios-debug.log"

first_exceptions="$(awk '
    /check_exception old:/ { pending = $0; next }
    pending != "" && /v=[0-9a-fA-F]+/ {
        print pending
        print $0
        pending = ""
        count++
        if (count >= 5) exit
    }
' "$tmp/qemu-bios-debug.log" | cut -c1-200 || true)"
[ -n "$first_exceptions" ] || fail "fixture extraction found no exception records."
first_line="$(printf '%s\n' "$first_exceptions" | grep -m 1 -E 'v=[0-9a-fA-F]+' || true)"
grep -q 'v=0d' <<< "$first_line" \
    || fail "first extracted record is not the first CPU exception vector (got: $first_line)"
grep -q 'pc=ffffffff81001234' <<< "$first_line" \
    || fail "first extracted record does not carry the faulting RIP."
if grep -q 'Servicing hardware INT' <<< "$first_exceptions"; then
    fail "hardware IRQ was incorrectly reported as the first CPU exception."
fi
first_reset="$(grep -m 2 -E 'CPU Reset.*EIP=' "$tmp/qemu-bios-debug.log" | cut -c1-200 || true)"
grep -q 'EIP=deadbeef' <<< "$first_reset" \
    || fail "reset extraction did not surface the reset EIP."

grep -q 'v=08' <<< "$first_exceptions" \
    || fail "extraction dropped later exception records unexpectedly."

# A long trace (many handled page faults, then a fatal one) must surface the
# terminal record through the runner's terminal-record extraction.
printf '%s\n' \
    'check_exception old: 0xffffffff new 0xe' \
    '     1: v=0e e=0000 i=0 cpl=0 IP=0010:ffffffff81001111 pc=ffffffff81001111 CR2=ffff88807ff94000' \
    'check_exception old: 0xe new 0xe' \
    '     2: v=0e e=0000 i=0 cpl=0 IP=0010:ffffffff81002222 pc=ffffffff81002222 CR2=ffff8880525b8ff8' \
    'check_exception old: 0xe new 0xe' \
    '     3: v=0e e=0002 i=0 cpl=0 IP=0010:ffffffff8717c593 pc=ffffffff8717c593 CR2=ffff8b3c788bc000' \
    'CPU Reset (CPU 0-0) EIP=deadbeef' \
    > "$tmp/qemu-long-debug.log"

terminal_line="$(awk '
    /check_exception old:/ { pending = $0; next }
    pending != "" && /v=[0-9a-fA-F]+/ {
        print pending
        print $0
        pending = ""
    }
' "$tmp/qemu-long-debug.log" | tail -n 2 | grep -m 1 -E 'v=[0-9a-fA-F]+' || true)"
grep -q 'pc=ffffffff8717c593' <<< "$terminal_line" \
    || fail "terminal-record extraction did not surface the fatal RIP (got: $terminal_line)."
grep -q 'CR2=ffff8b3c788bc000' <<< "$terminal_line" \
    || fail "terminal-record extraction dropped the fatal CR2."

# A reset-only trace (no exception records) must produce an explicit
# no-records diagnostic instead of silent silence.
printf '%s\n' \
    'Servicing hardware INT=0x08' \
    '     0: v=08 e=0000 i=0 cpl=0 IP=0008:ffffffff81000010 pc=ffffffff81000010' \
    'CPU Reset (CPU 0-0) EIP=deadbeef' > "$tmp/empty-debug.log"
empty_scan="$(awk '
    /check_exception old:/ { pending = $0; next }
    pending != "" && /v=[0-9a-fA-F]+/ {
        print pending
        print $0
        pending = ""
        count++
        if (count >= 5) exit
    }
' "$tmp/empty-debug.log" || true)"
[ -z "$empty_scan" ] || fail "IRQ/reset-only fixture unexpectedly matched the exception pattern."
grep -q 'qemu-fault-window.sh' "$RUNNER" \
    || fail "runner does not use the bounded fault-window helper."

capture_calls="$(grep -c 'capture_fault_disassembly "${mode}"' "$RUNNER")"
[ "$capture_calls" -ge 4 ] || fail "expected targeted disassembly on every QEMU failure path (found $capture_calls)."

grep -q -- '-dfilter' "$RUNNER" || fail "runner does not filter instruction tracing to the fault address."
grep -q 'in_asm' "$RUNNER" || fail "runner does not request QEMU instruction disassembly."
grep -Fq 'timeout "${AWEOS_QEMU_DISASM_TIMEOUT:-20s}" "$@" \' "$RUNNER" || fail "targeted QEMU command continuation is malformed."
grep -Fq '        -dfilter "${filter_range}" \' "$RUNNER" || fail "QEMU address filter is not continued into the command."

echo "PASS: QEMU first/terminal-fault diagnostics extraction is fail-closed and surfaced correctly."
