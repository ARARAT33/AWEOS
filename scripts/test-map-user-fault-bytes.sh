#!/usr/bin/env bash
# Regression: map-user-fault-bytes.sh extracts the marked faulting byte signature
# from a kernel Code: line, fails closed without one, and (when GNU grep -P is
# available, as on CI) locates the signature inside rootfs binaries.
# The mapper is tracked as mode 100644, so always invoke it through Bash.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAPPER="${SCRIPT_DIR}/map-user-fault-bytes.sh"
tmp="$(pwd)/.map-fault-test-tmp"
rm -rf "$tmp"
mkdir -p "$tmp"

# Kernel-style Code: line; the faulting instruction starts at the marked byte.
serial="$tmp/serial.log"
cat > "$serial" <<'EOF'
[    2.030730] traps: aweui[42] trap invalid opcode ip:7f0e8a900cc1 sp:7ffdd266aa70
[    2.030730] code: Unable to access opcode bytes at RIP 0x7f0e8a900cb7.
[    2.030730] Code: 48 89 df e8 aa bb cc <c5> f9 ef c0 48 89 07 e8 00 11 22 33
EOF

sig="$(bash "$MAPPER" --print-signature "$serial" "$tmp")"
[ "$sig" = "signature=c5 f9 ef c0 48 89 07 e8" ] || {
    echo "FAIL: wrong signature extraction: ${sig}" >&2
    exit 1
}

# Negative: a serial log without a Code: line must fail closed.
grep -v 'Code: ' "$serial" > "$tmp/nocode.log"
if bash "$MAPPER" --print-signature "$tmp/nocode.log" "$tmp" >/dev/null 2>&1; then
    echo "FAIL: mapper accepted a log without a Code: line" >&2
    exit 1
fi

# Byte search needs GNU grep -P (available on CI runners); verify it here.
if ! printf 'ab' | grep -aP 'a' >/dev/null 2>&1; then
    echo "SKIP: GNU grep -P unavailable in this environment; signature checks passed."
    exit 0
fi

# Positive: the signature bytes exist inside a staged rootfs binary.
rootfs="$tmp/rootfs"
mkdir -p "$rootfs/usr/bin" "$rootfs/bin"
printf '\x7fELF\x00\x00\x01\x00\x00\x00\x48\x89\xdf\xe8\xaa\xbb\xcc\xc5\xf9\xef\xc0\x48\x89\x07\xe8\x00\x11\x22\x33' > "$rootfs/usr/bin/aweui"
printf '\x00\x01\x02\x03\x04' > "$rootfs/bin/busybox"

out="$(bash "$MAPPER" "$serial" "$rootfs")"
# Avoid turning the expected fixture match into a GitHub error annotation.
printf '%s\n' "$out" | sed 's/^::error:://'
grep -q "signature=c5 f9 ef c0 48 89 07 e8 (len=8)" <<<"$out" || { echo "FAIL: signature not reported" >&2; exit 1; }
grep -q "FAULT MAP MATCH: ${rootfs}/usr/bin/aweui offset=0x11" <<<"$out" || { echo "FAIL: match not reported" >&2; exit 1; }
! grep -q "busybox" <<<"$out" || { echo "FAIL: false positive in unrelated binary" >&2; exit 1; }

# The observed post-syscall fault: "mov eax, 0x120; syscall" immediately before
# the marked faulting byte must be decoded and reported as syscall=288.
serial_syscall="$tmp/serial-syscall.log"
cat > "$serial_syscall" <<'EOF'
[    2.632144] traps: aweui[1] general protection ip:7f36bdc0bb34 sp:7ffc1c2e8a28
[    2.632144] Code: 55 e8 48 89 75 f0 89 7d fc 89 4d f8 e8 f5 ca f6 ff 44 8b 55 f8 48 8b 55 e8 41 89 c0 48 8b 75 f0 8b 7d fc b8 20 01 00 00 0f 05 <48> 3d 00 f0 ff ff 77 2c 44 89 c7 89 45 fc e8 49 cb f6 ff 8b 45 fc
EOF

printf '\x7fELF\x00\x00\x01\x00\x00\x00\x48\x3d\x00\xf0\xff\xff\x77\x2c' > "$rootfs/usr/bin/aweui2"
out_syscall="$(bash "$MAPPER" "$serial_syscall" "$rootfs")"
printf '%s\n' "$out_syscall" | sed 's/^::error:://'
grep -q "signature=48 3d 00 f0 ff ff 77 2c (len=8) syscall=288" <<<"$out_syscall" || {
    echo "FAIL: syscall number not decoded from the Code: window" >&2
    exit 1
}
grep -q "FAULT MAP MATCH: ${rootfs}/usr/bin/aweui2 offset=0x8 signature=48 3d 00 f0 ff ff 77 2c syscall=288" <<<"$out_syscall" || {
    echo "FAIL: syscall-attributed match not reported" >&2
    exit 1
}

# A plain fault without the mov eax/syscall prologue must NOT report a syscall.
out_plain="$(bash "$MAPPER" "$serial" "$rootfs")"
! grep -q "syscall=" <<<"$out_plain" || { echo "FAIL: spurious syscall decode" >&2; exit 1; }

# Negative: no binary contains the signature; mapper must fail closed.
mkdir -p "$tmp/empty-rootfs"
if bash "$MAPPER" "$serial" "$tmp/empty-rootfs" >/dev/null 2>&1; then
    echo "FAIL: mapper accepted a rootfs without the signature" >&2
    exit 1
fi

echo "PASS: map-user-fault-bytes regression"
