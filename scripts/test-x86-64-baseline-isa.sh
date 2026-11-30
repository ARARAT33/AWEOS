#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CHECKER="${SCRIPT_DIR}/check-x86-64-baseline-isa.sh"
command -v cc >/dev/null 2>&1 || { echo "ERROR: cc is required." >&2; exit 2; }
command -v objdump >/dev/null 2>&1 || { echo "ERROR: objdump is required." >&2; exit 2; }
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aweos-user-isa-test.XXXXXX")"
trap 'rm -rf -- "${WORK_DIR}"' EXIT

cat >"${WORK_DIR}/baseline.S" <<'ASM'
.text
.globl _start
_start:
    nop
    ret
ASM
cat >"${WORK_DIR}/avx.S" <<'ASM'
.text
.globl _start
_start:
    vmovdqa %xmm0, %xmm1
    ret
ASM
cat >"${WORK_DIR}/bmi.S" <<'ASM'
.text
.globl _start
_start:
    andn %eax, %ebx, %ecx
    ret
ASM
cat >"${WORK_DIR}/tzcnt.S" <<'ASM'
.text
.globl _start
_start:
    tzcnt %eax, %ecx
    ret
ASM
cat >"${WORK_DIR}/lzcnt.S" <<'ASM'
.text
.globl _start
_start:
    lzcnt %eax, %ecx
    ret
ASM
cat >"${WORK_DIR}/data-only.S" <<'ASM'
.section .rodata
.globl archive_data_only
archive_data_only:
    .quad 0x12345678
ASM

cc -nostdlib -no-pie -Wl,-e,_start "${WORK_DIR}/baseline.S" -o "${WORK_DIR}/baseline.elf"
cc -nostdlib -no-pie -mavx -Wl,-e,_start "${WORK_DIR}/avx.S" -o "${WORK_DIR}/avx.elf"
cc -nostdlib -no-pie -mbmi -Wl,-e,_start "${WORK_DIR}/bmi.S" -o "${WORK_DIR}/bmi.elf"
cc -nostdlib -no-pie -mbmi -Wl,-e,_start "${WORK_DIR}/tzcnt.S" -o "${WORK_DIR}/tzcnt.elf"
cc -nostdlib -no-pie -mlzcnt -Wl,-e,_start "${WORK_DIR}/lzcnt.S" -o "${WORK_DIR}/lzcnt.elf"
cc -c "${WORK_DIR}/data-only.S" -o "${WORK_DIR}/data-only.o"
cc -nostdlib -no-pie -Wl,-e,archive_data_only "${WORK_DIR}/data-only.S" -o "${WORK_DIR}/data-only-exec.elf"

cat >"$WORK_DIR/memchr-dispatch.S" <<'ASM'
.text
# Models the exact Rust-v0 memchr x86_64 runtime-dispatch thunk path.
.globl _RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2
_RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2:
    # VEX2 VMOVDQA and VEX3 VPERMQ; selected only after runtime CPU/OS checks.
    .byte 0xc5, 0xf9, 0x6f, 0xc0
    .byte 0xc4, 0xe3, 0xfd, 0x00, 0xc8, 0x00
    ret
ASM
cat >"$WORK_DIR/memchr-lookalike.S" <<'ASM'
.text
# Similar AVX2 code outside the exact memchr dispatcher module is rejected.
.globl _RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_644avx24memchr11memrchr_raw9find_avx2
_RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_644avx24memchr11memrchr_raw9find_avx2:
    .byte 0xc5, 0xf9, 0x6f, 0xc0
    ret
ASM
cat >"$WORK_DIR/memchr-suffix.S" <<'ASM'
.text
.globl _RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2_extra
_RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2_extra:
    .byte 0xc5, 0xf9, 0x6f, 0xc0
    ret
ASM
cat >"$WORK_DIR/memchr-evex.S" <<'ASM'
.text
.globl _RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2
_RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2:
    # EVEX/AVX-512 must remain rejected even inside the allowlisted symbol.
    .byte 0x62, 0xf1, 0x7d, 0x48, 0xef, 0xc0
    ret
ASM
cat >"$WORK_DIR/memchr-bmi2.S" <<'ASM'
.text
.globl _RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2
_RNvNvNtNtNtCsdUDvdapExkK_6memchr4arch6x86_646memchr11memrchr_raw9find_avx2:
    # BMI2 remains rejected even inside the allowlisted symbol.
    .byte 0xc4, 0xe2, 0xfb, 0xf7, 0xca
    ret
ASM

cc -c "$WORK_DIR/memchr-dispatch.S" -o "$WORK_DIR/memchr-dispatch.o"
cc -c "$WORK_DIR/memchr-lookalike.S" -o "$WORK_DIR/memchr-lookalike.o"
cc -c "$WORK_DIR/memchr-suffix.S" -o "$WORK_DIR/memchr-suffix.o"
cc -c "$WORK_DIR/memchr-evex.S" -o "$WORK_DIR/memchr-evex.o"
cc -c "$WORK_DIR/memchr-bmi2.S" -o "$WORK_DIR/memchr-bmi2.o"

printf 'not an ELF file\n' >"${WORK_DIR}/invalid.elf"

bash "${CHECKER}" "${WORK_DIR}/baseline.elf"
bash "${CHECKER}" "${WORK_DIR}/data-only.o"
bash "${CHECKER}" "${WORK_DIR}/tzcnt.elf"
bash "${CHECKER}" "${WORK_DIR}/lzcnt.elf"
if bash "${CHECKER}" "${WORK_DIR}/data-only-exec.elf" >"${WORK_DIR}/data-only-exec.out" 2>&1; then
    echo "ERROR: ISA checker accepted a non-relocatable data-only executable." >&2
    exit 1
fi
grep -q 'non-relocatable ELF type EXEC' "${WORK_DIR}/data-only-exec.out"
for unsafe in avx bmi invalid; do
    if bash "${CHECKER}" "${WORK_DIR}/${unsafe}.elf" >"${WORK_DIR}/${unsafe}.out" 2>&1; then
        echo "ERROR: ISA checker accepted ${unsafe} fixture." >&2
        exit 1
    fi
done
grep -q 'vmovdqa' "${WORK_DIR}/avx.out"
grep -q 'near symbol' "${WORK_DIR}/avx.out"
grep -q 'andn' "${WORK_DIR}/bmi.out"
grep -q 'near symbol <_start>' "$WORK_DIR/avx.out"

# Only VEX2/VEX3 in memchr's exact runtime-dispatch thunk are permitted.
bash "$CHECKER" "$WORK_DIR/memchr-dispatch.o" >"$WORK_DIR/memchr-dispatch.out" 2>&1
grep -q 'PASS' "$WORK_DIR/memchr-dispatch.out"
for unsafe in memchr-lookalike memchr-suffix memchr-evex memchr-bmi2; do
    if bash "$CHECKER" "$WORK_DIR/$unsafe.o" >"$WORK_DIR/$unsafe.out" 2>&1; then
        echo "ERROR: ISA checker accepted unsafe $unsafe fixture." >&2
        exit 1
    fi
done
grep -q 'find_avx2' "$WORK_DIR/memchr-lookalike.out"
grep -q 'find_avx2_extra' "$WORK_DIR/memchr-suffix.out"
grep -qi 'vpxord' "$WORK_DIR/memchr-evex.out"
grep -qi 'shrx' "$WORK_DIR/memchr-bmi2.out"

echo "PASS: ISA checker accepts baseline, data-only ET_REL, TZCNT/LZCNT and guarded memchr VEX2/VEX3 dispatch; rejects unguarded AVX, lookalike/suffixed symbols, EVEX, BMI, invalid ELF and code-less ET_EXEC."
 userland ISA checker accepts baseline and data-only ET_REL, and rejects AVX, non-fallback BMI, invalid ELF and code-less ET_EXEC fixtures while accepting backward-compatible TZCNT/LZCNT encodings."
