#!/usr/bin/env bash
set -euo pipefail

# Fail-closed regression for the fatal-RIP symbol attribution tool:
# 1. the terminal (last) CPU exception is selected, never a hardware IRQ
#    and never a benign handled early-boot page fault,
# 2. the RIP is attributed to the enclosing System.map symbol with offset,
# 3. IRQ-only traces, missing inputs and symbol-less RIPs fail closed.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TOOL="$SCRIPT_DIR/attribute-fault-rip.sh"

fail() {
    echo "ERROR: $1" >&2
    exit 1
}

[ -f "$TOOL" ] || fail "missing $TOOL"

tmp="/tmp/awe-fixture.$$"
mkdir -p "$tmp"

cat > "$tmp/System.map" <<'MAP'
ffffffff81000000 T startup_64
ffffffff81000400 T secondary_startup_64
ffffffff82800000 D __start_rodata
ffffffff87000000 T kernel_init
ffffffff8717c000 T idt_setup_traps
ffffffff8717d000 T early_idt_handler_array
ffffffff88000000 T _stext
MAP

# Realistic trace: handled page faults first, interleaved hardware IRQ,
# then the fatal write with a wild direct-map CR2 (observed signature).
cat > "$tmp/qemu-bios-debug.log" <<'TRACE'
Servicing hardware INT=0x20
     0: v=20 e=0000 i=0 cpl=0 IP=0008:ffffffff81000010 pc=ffffffff81000010
check_exception old: 0xffffffff new 0xe
     1: v=0e e=0000 i=0 cpl=0 IP=0008:ffffffff8717c100 pc=ffffffff8717c100 cr2=0000000000000000
check_exception old: 0xe new 0xffffffff
Servicing hardware INT=0x20
     2: v=20 e=0000 i=0 cpl=0 IP=0008:ffffffff81000010 pc=ffffffff81000010
check_exception old: 0xffffffff new 0xe
     3: v=0e e=0002 i=0 cpl=0 IP=0008:ffffffff8717c593 pc=ffffffff8717c593 cr2=ffff8b3c788bc000
TRACE

out="$(bash "$TOOL" "$tmp/qemu-bios-debug.log" "$tmp/System.map" "BIOS")" \
    || fail "tool exited non-zero on a valid terminal-exception fixture."
grep -q 'idt_setup_traps' <<< "$out" \
    || fail "RIP 0xffffffff8717c593 was not attributed to idt_setup_traps (got: $out)"
grep -q '+1427 bytes' <<< "$out" \
    || fail "offset into the symbol is wrong (got: $out)"
grep -q 'v=0e e=0002' <<< "$out" \
    || fail "terminal vector/error-code not surfaced (got: $out)"
grep -q 'cr2=ffff8b3c788bc000' <<< "$out" \
    || fail "terminal CR2 not surfaced (got: $out)"
grep -q 'pc=ffffffff8717c100' <<< "$out" \
    && fail "a benign handled early fault was attributed instead of the terminal record."

# IRQ-only trace: no CPU exceptions -> must fail closed.
printf '%s\n' \
    'Servicing hardware INT=0x20' \
    '     0: v=20 e=0000 i=0 cpl=0 IP=0008:ffffffff81000010 pc=ffffffff81000010' \
    > "$tmp/irq-only.log"
if bash "$TOOL" "$tmp/irq-only.log" "$tmp/System.map" "BIOS" > "$tmp/irq-out" 2>&1; then
    fail "IRQ-only trace did not fail closed."
fi
grep -q 'no CPU exception records' "$tmp/irq-out" \
    || fail "IRQ-only failure reason not reported."

# Missing System.map -> must fail closed.
printf 'check_exception old: 0xffffffff new 0xe\n     0: v=0e e=0000 i=0 cpl=0 pc=ffffffff8717c593\n' > "$tmp/minimal.log"
if bash "$TOOL" "$tmp/minimal.log" "$tmp/missing.map" "BIOS" > "$tmp/map-out" 2>&1; then
    fail "missing System.map did not fail closed."
fi

# Empty trace -> must fail closed.
: > "$tmp/empty.log"
if bash "$TOOL" "$tmp/empty.log" "$tmp/System.map" "BIOS" > "$tmp/empty-out" 2>&1; then
    fail "empty trace did not fail closed."
fi

# RIP below all symbols -> must fail closed with an explicit reason.
printf 'check_exception old: 0xffffffff new 0xe\n     0: v=0e e=0002 i=0 cpl=0 pc=0000000000001000 cr2=0000000000000000\n' > "$tmp/wild.log"
if bash "$TOOL" "$tmp/wild.log" "$tmp/System.map" "BIOS" > "$tmp/wild-out" 2>&1; then
    fail "symbol-less RIP did not fail closed."
fi
grep -q 'could not be attributed' "$tmp/wild-out" \
    || fail "symbol-less RIP failure reason not reported."

echo "PASS: fatal-RIP symbol attribution is fail-closed and terminal-fault correct."
