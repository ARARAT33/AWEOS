#!/usr/bin/env bash
# Regression tests for the early-kernel BMI1/BMI2 verifier.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CHECKER="$SCRIPT_DIR/check-kernel-baseline-isa.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/aweos-kernel-isa-test.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
fail() { echo "ERROR: $1" >&2; exit 1; }
command -v cc >/dev/null 2>&1 || fail "cc is required for kernel ISA fixtures"
command -v objdump >/dev/null 2>&1 || fail "objdump is required for kernel ISA fixtures"

cat >"$WORK/safe-kernel.S" <<'ASM'
.text
.globl kernel_ident_mapping_init
.type kernel_ident_mapping_init,@function
kernel_ident_mapping_init:
    nop
    ret
.size kernel_ident_mapping_init, .-kernel_ident_mapping_init
ASM

cat >"$WORK/unsafe-kernel.S" <<'ASM'
.text
.globl kernel_ident_mapping_init
.type kernel_ident_mapping_init,@function
kernel_ident_mapping_init:
    # SHRX r64, r/m64, r64 (BMI2), encoded independently of host defaults.
    .byte 0xc4, 0xe2, 0xfb, 0xf7, 0xca
    ret
.size kernel_ident_mapping_init, .-kernel_ident_mapping_init
ASM

cat >"$WORK/safe-compressed.S" <<'ASM'
.text
.globl compressed_entry
.type compressed_entry,@function
compressed_entry:
    nop
    ret
.size compressed_entry, .-compressed_entry
ASM

cat >"$WORK/unsafe-compressed.S" <<'ASM'
.text
.globl compressed_entry
.type compressed_entry,@function
compressed_entry:
    .byte 0xc4, 0xe2, 0xfb, 0xf7, 0xca
    ret
.size compressed_entry, .-compressed_entry
ASM

cat >"$WORK/missing-symbol.S" <<'ASM'
.text
.globl unrelated_entry
unrelated_entry:
    nop
    ret
ASM

cc -c "$WORK/safe-kernel.S" -o "$WORK/safe-kernel.o"
cc -c "$WORK/unsafe-kernel.S" -o "$WORK/unsafe-kernel.o"
cc -c "$WORK/safe-compressed.S" -o "$WORK/safe-compressed.o"
cc -c "$WORK/unsafe-compressed.S" -o "$WORK/unsafe-compressed.o"
cc -c "$WORK/missing-symbol.S" -o "$WORK/missing-symbol.o"

bash "$CHECKER" "$WORK/safe-kernel.o" "$WORK/safe-compressed.o"

if bash "$CHECKER" "$WORK/unsafe-kernel.o" "$WORK/safe-compressed.o" >"$WORK/unsafe-kernel.out" 2>&1; then
    fail "kernel identity-map verifier accepted SHRX"
fi
grep -qi 'shrx' "$WORK/unsafe-kernel.out" || fail "kernel violation did not identify SHRX"

if bash "$CHECKER" "$WORK/safe-kernel.o" "$WORK/unsafe-compressed.o" >"$WORK/unsafe-compressed.out" 2>&1; then
    fail "compressed-kernel verifier accepted SHRX"
fi
grep -qi 'shrx' "$WORK/unsafe-compressed.out" || fail "compressed-kernel violation did not identify SHRX"

if bash "$CHECKER" "$WORK/missing-symbol.o" "$WORK/safe-compressed.o" >"$WORK/missing-symbol.out" 2>&1; then
    fail "verifier accepted a kernel ELF without kernel_ident_mapping_init"
fi
grep -q 'required early-boot symbol kernel_ident_mapping_init is missing' "$WORK/missing-symbol.out" \
    || fail "missing early-boot symbol did not fail closed"

printf 'not an ELF object\n' >"$WORK/invalid.elf"
if bash "$CHECKER" "$WORK/safe-kernel.o" "$WORK/invalid.elf" >"$WORK/invalid.out" 2>&1; then
    fail "verifier accepted a non-ELF compressed-kernel input"
fi
grep -q 'objdump could not disassemble compressed kernel' "$WORK/invalid.out" \
    || fail "invalid compressed-kernel input did not fail closed"

echo "PASS: early-kernel ISA verifier accepts baseline code, rejects BMI2 in both boot stages, and fails closed."
