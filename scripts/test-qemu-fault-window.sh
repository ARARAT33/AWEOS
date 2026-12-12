#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
HELPER="$SCRIPT_DIR/qemu-fault-window.sh"
fail() { echo "ERROR: $1" >&2; exit 1; }

[ -f "$HELPER" ] || fail "missing fault-window helper"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A timer IRQ appears first, but it is not a CPU exception. The first
# check_exception/v= pair is #UD at the guest linear PC reported by QEMU.
cat > "$tmp/trace.log" <<'EOF'
Servicing hardware INT=0x08
     0: v=08 e=0000 i=0 cpl=0 IP=0010:0000000000001000 pc=0000000000001000
check_exception old: 0xffffffff new 0x6
     1: v=06 e=0000 i=0 cpl=0 IP=0010:0000000003cf5ec7 pc=0000000003cf5ec7
check_exception old: 0x6 new 0xd
     2: v=0d e=0032 i=0 cpl=0 IP=0010:0000000003cf5ec7 pc=0000000003cf5ec7
EOF

result="$(bash "$HELPER" "$tmp/trace.log")"
expected="0x0000000003cf5ec7 0x0000000003cf5dc7..0x0000000003cf5fc7"
[ "$result" = "$expected" ] || fail "low-address filter mismatch: $result"

# Canonical high-half addresses must not overflow signed shell arithmetic.
cat > "$tmp/high.log" <<'EOF'
check_exception old: 0xffffffff new 0x0d
     0: v=0d e=0000 i=0 cpl=0 IP=0010:ffffffff81001234 pc=ffffffff81001234
EOF
result="$(bash "$HELPER" "$tmp/high.log")"
expected="0xffffffff81001234 0xffffffff81001134..0xffffffff81001334"
[ "$result" = "$expected" ] || fail "high-address filter mismatch: $result"

# An IRQ-only trace is not a valid fault location.
cat > "$tmp/irq-only.log" <<'EOF'
Servicing hardware INT=0x08
     0: v=08 e=0000 i=0 cpl=0 IP=0010:0000000000001000 pc=0000000000001000
EOF
if bash "$HELPER" "$tmp/irq-only.log" >/dev/null 2>&1; then
    fail "IRQ-only trace unexpectedly produced a fault window"
fi

# Missing and malformed traces must fail closed.
if bash "$HELPER" "$tmp/missing.log" >/dev/null 2>&1; then
    fail "missing trace unexpectedly passed"
fi
cat > "$tmp/malformed.log" <<'EOF'
check_exception old: 0xffffffff new 0x6
     0: v=06 e=0000 i=0 cpl=0 IP=0010:bad pc=not-an-address
EOF
if bash "$HELPER" "$tmp/malformed.log" >/dev/null 2>&1; then
    fail "malformed PC unexpectedly passed"
fi
if bash "$HELPER" "$tmp/high.log" 0x0 >/dev/null 2>&1; then
    fail "zero-byte window unexpectedly passed"
fi

# Early kernel boot takes many HANDLED page faults before the fatal fault.
# The default selection must stay on the first record; the "last" selection
# must surface the terminal record's PC instead.
cat > "$tmp/many.log" <<'EOF'
Servicing hardware INT=0x20
     0: v=20 e=0000 i=0 cpl=0 IP=0010:0000000000001000 pc=0000000000001000
check_exception old: 0xffffffff new 0xe
     1: v=0e e=0000 i=0 cpl=0 IP=0010:ffffffff81001111 pc=ffffffff81001111 SP=0000:ffffffff87a03f38 CR2=ffff88807ff94000
check_exception old: 0xe new 0xe
     2: v=0e e=0000 i=0 cpl=0 IP=0010:ffffffff81002222 pc=ffffffff81002222 SP=0000:ffffffff87a03f38 CR2=ffff8880525b8ff8
check_exception old: 0xe new 0xe
     3: v=0e e=0002 i=0 cpl=0 IP=0010:ffffffff8717c593 pc=ffffffff8717c593 SP=0000:ffffffff87a03d10 CR2=ffff8b3c788bc000
EOF

result="$(bash "$HELPER" "$tmp/many.log")"
case "$result" in
    0xffffffff81001111*) : ;;
    *) fail "default selection did not return the first exception PC: $result" ;;
esac

result="$(bash "$HELPER" "$tmp/many.log" 0x100 last)"
case "$result" in
    0xffffffff8717c593*) : ;;
    *) fail "'last' selection did not return the terminal exception PC: $result" ;;
esac

# IRQs interleaved between exceptions must not change the terminal record.
cat > "$tmp/many-irq.log" <<'EOF'
check_exception old: 0xffffffff new 0xe
     1: v=0e e=0000 i=0 cpl=0 IP=0010:ffffffff81001111 pc=ffffffff81001111 CR2=ffff88807ff94000
Servicing hardware INT=0x20
     0: v=20 e=0000 i=0 cpl=0 IP=0010:0000000000001000 pc=0000000000001000
check_exception old: 0xe new 0xe
     2: v=0e e=0002 i=0 cpl=0 IP=0010:ffffffff8717c593 pc=ffffffff8717c593 CR2=ffff8b3c788bc000
EOF
result="$(bash "$HELPER" "$tmp/many-irq.log" 0x100 last)"
case "$result" in
    0xffffffff8717c593*) : ;;
    *) fail "'last' selection was confused by an interleaved hardware IRQ: $result" ;;
esac

# An invalid selection must fail closed.
if bash "$HELPER" "$tmp/high.log" 0x100 middle >/dev/null 2>&1; then
    fail "invalid selection unexpectedly passed"
fi

# A trace with no exception records must fail closed in both selections.
if bash "$HELPER" "$tmp/irq-only.log" 0x100 last >/dev/null 2>&1; then
    fail "IRQ-only trace unexpectedly produced a window with 'last' selection"
fi

# The helper must fail closed with an explicit diagnostic when python3 is
# unavailable, instead of an opaque exit status in the middle of a boot
# diagnosis. Only the helper's own tools remain on PATH.
stub_bin="$tmp/nopython3-bin"
mkdir -p "$stub_bin"
for tool in awk sed head; do
    ln -s "$(command -v "$tool")" "$stub_bin/$tool" || fail "cannot stage $tool"
done
bash_bin="$(command -v bash)"
if out="$(env -i PATH="$stub_bin" "$bash_bin" "$HELPER" "$tmp/trace.log" 2>&1)"; then
    fail "helper unexpectedly produced a window without python3: $out"
fi
grep -q 'python3 is required' <<< "$out" \
    || fail "missing python3 produced an unclear failure: $out"

echo "PASS: QEMU first/terminal-exception address windows are bounded, IRQ-safe, and fail-closed."
