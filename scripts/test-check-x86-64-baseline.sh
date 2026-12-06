#!/usr/bin/env bash
# Regression for scripts/check-x86-64-baseline.sh.
#
# Builds real ELF fixtures with the local assembler (no fake files):
#   - a baseline-only object that must pass;
#   - a VEX-encoded object (vzeroupper) that must be rejected;
#   - a POPCNT object that must be rejected;
# and verifies the fail-closed behavior for missing files, non-ELF inputs,
# and an environment without objdump.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CHECK="$SCRIPT_DIR/check-x86-64-baseline.sh"
BASH_BIN="$(command -v bash)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-baseline-gate-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT

for tool in as objdump; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "SKIP: $tool is not available in this environment; baseline gate regression not exercised."
        exit 0
    fi
done

cat > "$TEMP_ROOT/clean.s" <<'ASM'
.text
.globl aweos_clean
aweos_clean:
    xor %eax, %eax
    mov $1, %edi
    syscall
    ret
ASM

# VEX prefix fixture: vzeroupper (bytes c5 f8 77).
cat > "$TEMP_ROOT/avx.s" <<'ASM'
.text
.globl aweos_avx
aweos_avx:
    .byte 0xc5, 0xf8, 0x77
    ret
ASM

# POPCNT fixture: popcnt %eax, %eax (bytes f3 0f b8 c0).
cat > "$TEMP_ROOT/popcnt.s" <<'ASM'
.text
.globl aweos_popcnt
aweos_popcnt:
    .byte 0xf3, 0x0f, 0xb8, 0xc0
    ret
ASM

as -o "$TEMP_ROOT/clean.o" "$TEMP_ROOT/clean.s"
as -o "$TEMP_ROOT/avx.o" "$TEMP_ROOT/avx.s"
as -o "$TEMP_ROOT/popcnt.o" "$TEMP_ROOT/popcnt.s"

# 1. A baseline-only object must pass.
if ! bash "$CHECK" "$TEMP_ROOT/clean.o" > "$TEMP_ROOT/clean.out" 2>&1; then
    echo "ERROR: baseline gate rejected a baseline-only object:" >&2
    cat "$TEMP_ROOT/clean.out" >&2
    exit 1
fi

# 2. The VEX fixture must be rejected, with the mnemonic named.
if bash "$CHECK" "$TEMP_ROOT/avx.o" > "$TEMP_ROOT/avx.out" 2>&1; then
    echo "ERROR: baseline gate accepted a VEX-encoded (vzeroupper) object." >&2
    exit 1
fi
grep -Fq 'vzeroupper' "$TEMP_ROOT/avx.out"

# 3. The POPCNT fixture must be rejected, with the mnemonic named.
if bash "$CHECK" "$TEMP_ROOT/popcnt.o" > "$TEMP_ROOT/popcnt.out" 2>&1; then
    echo "ERROR: baseline gate accepted a POPCNT object." >&2
    exit 1
fi
grep -Fq 'popcnt' "$TEMP_ROOT/popcnt.out"

# 4. Missing input file must fail closed.
if bash "$CHECK" "$TEMP_ROOT/does-not-exist.o" > "$TEMP_ROOT/missing.out" 2>&1; then
    echo "ERROR: baseline gate accepted a missing input file." >&2
    exit 1
fi

# 5. A non-ELF input must fail closed.
printf 'not an elf file\n' > "$TEMP_ROOT/plain.txt"
if bash "$CHECK" "$TEMP_ROOT/plain.txt" > "$TEMP_ROOT/plain.out" 2>&1; then
    echo "ERROR: baseline gate accepted a non-ELF input." >&2
    exit 1
fi

# 6. Remove objdump from PATH while invoking Bash by its resolved absolute path.
# Calling "bash" through env's restricted PATH would only test command lookup
# for Bash, not the scanner's fail-closed behavior for a missing objdump.
if env PATH="/nonexistent-aweos-baseline-gate" "$BASH_BIN" "$CHECK" "$TEMP_ROOT/clean.o" \
    > "$TEMP_ROOT/no-objdump.out" 2>&1; then
    echo "ERROR: baseline gate passed without objdump available." >&2
    exit 1
fi
grep -Fq 'objdump is required' "$TEMP_ROOT/no-objdump.out"

echo "PASS: x86-64 baseline gate accepts baseline objects, rejects VEX and POPCNT objects, and fails closed."
