#!/usr/bin/env bash
# Scan x86-64 ELF files for instructions outside the AWEOS baseline ISA.
#
# Baseline: x86-64 with SSE2 (the original AMD64/EM64T instruction set).
# Rejected here:
#   - every VEX/EVEX-encoded instruction (the whole AVX/AVX2/AVX-512 family,
#     plus XOP and FMA), detected by the leading "v" mnemonic;
#   - BMI/BMI2, POPCNT, LZCNT, TZCNT, CRC32, AES-NI, SHA-NI, PCLMULQDQ and
#     MOVBE mnemonics.
#
# Scope note: SSE3/SSSE3/SSE4/SSE4.2 mnemonics are NOT rejected yet. This
# gate covers the instruction families that repeatedly leaked into the AWEOS
# userland (AVX2/BMI from LLVM runtime dispatch and toolchain defaults).
# Widening it must come with its own fixtures and CI evidence.
#
# Fails closed: a missing file, a non-ELF input, or a missing objdump is an
# error, never a silent pass.
set -euo pipefail

if ! command -v objdump >/dev/null 2>&1; then
    echo "ERROR: objdump is required but was not found in PATH; failing closed." >&2
    exit 2
fi

if [ "$#" -eq 0 ]; then
    echo "ERROR: no input files given." >&2
    echo "Usage: check-x86-64-baseline.sh <elf-file>..." >&2
    exit 2
fi

BAD_RE='^(v[a-z0-9.]*|aes[a-z]*|pclmulqdq|sha1[a-z0-9]*|sha256[a-z0-9]*|crc32[a-z]*|popcnt[a-z]*|lzcnt[a-z]*|tzcnt[a-z]*|bzhi[a-z]*|pext[a-z]*|pdep[a-z]*|mulx[a-z]*|andn[a-z]*|sarx[a-z]*|shlx[a-z]*|shrx[a-z]*|rorx[a-z]*|movbe[a-z]*)$'

status=0
for f in "$@"; do
    if [ ! -f "$f" ]; then
        echo "ERROR: input file not found: $f" >&2
        status=2
        continue
    fi
    if ! head -c 4 "$f" | od -An -tx1 | grep -Fq ' 7f 45 4c 46'; then
        echo "ERROR: not an ELF file (failing closed): $f" >&2
        status=2
        continue
    fi
    disasm="$(objdump -d --no-show-raw-insn "$f" 2>/dev/null)" || {
        echo "ERROR: objdump failed for: $f" >&2
        status=2
        continue
    }
    bad="$(printf '%s\n' "$disasm" \
        | awk -F'\t' 'NF >= 2 { print $2 }' \
        | awk '{ print $1 }' \
        | grep -E "$BAD_RE" \
        | sort -u || true)"
    if [ -n "$bad" ]; then
        echo "ERROR: x86-64 baseline violations in $f:" >&2
        printf '%s\n' "$bad" | sed 's/^/  - /' >&2
        status=1
    fi
done

if [ "$status" -eq 0 ]; then
    echo "PASS: all scanned ELF files stay within the x86-64 baseline."
fi
exit "$status"
