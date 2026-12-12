#!/usr/bin/env bash
# Verify the early x86-64 boot path does not execute BMI1/BMI2 instructions.
# The full kernel is checked specifically at kernel_ident_mapping_init, the
# early identity-map routine identified in the qemu64 #UD investigation.
# The compressed kernel is scanned in full because all of it runs before the
# normal kernel feature-alternative machinery is initialized.
set -euo pipefail

kernel_vmlinux="${1:-}"
compressed_vmlinux="${2:-}"
if [ "$#" -ne 2 ] || [ -z "$kernel_vmlinux" ] || [ -z "$compressed_vmlinux" ]; then
    echo "usage: $0 <kernel-vmlinux> <compressed-vmlinux>" >&2
    exit 2
fi
for image in "$kernel_vmlinux" "$compressed_vmlinux"; do
    [ -s "$image" ] || {
        echo "ERROR: kernel ISA input is missing or empty: $image" >&2
        exit 2
    }
done
command -v objdump >/dev/null 2>&1 || {
    echo "ERROR: objdump is required to verify the early kernel ISA." >&2
    exit 2
}

unsupported='andn|bextr|blsi|blsmsk|blsr|shlx|shrx|sarx|bzhi|mulx|rorx|pdep|pext'

scan_disassembly() {
    local image="$1" label="$2" symbol="${3:-}"
    local disassembly violations
    disassembly="$(mktemp "${TMPDIR:-/tmp}/aweos-kernel-disassembly.XXXXXX")"
    violations="$(mktemp "${TMPDIR:-/tmp}/aweos-kernel-isa.XXXXXX")"
    if [ -n "$symbol" ]; then
        if ! objdump -d -Mintel --disassemble="$symbol" -- "$image" >"$disassembly"; then
            echo "ERROR: objdump could not inspect $symbol in $image" >&2
            rm -f -- "$disassembly" "$violations"
            return 2
        fi
        if ! grep -Fq "<$symbol>:" "$disassembly"; then
            echo "ERROR: required early-boot symbol $symbol is missing from $image" >&2
            rm -f -- "$disassembly" "$violations"
            return 2
        fi
    else
        if ! objdump -d -Mintel -- "$image" >"$disassembly"; then
            echo "ERROR: objdump could not disassemble $label: $image" >&2
            rm -f -- "$disassembly" "$violations"
            return 2
        fi
    fi
    if ! grep -Eq '^[[:space:]]*[[:xdigit:]]+:' "$disassembly"; then
        echo "ERROR: no disassemblable instructions found in $label: $image" >&2
        rm -f -- "$disassembly" "$violations"
        return 2
    fi

    set +e
    grep -Ei "^[[:space:]]*[[:xdigit:]]+:[[:space:]]+([[:xdigit:]]{2}[[:space:]]+)+($unsupported)[[:space:]]" \
        "$disassembly" >"$violations"
    local grep_status=$?
    set -e

    case "$grep_status" in
        0)
            echo "ERROR: $label contains BMI1/BMI2 instructions unsupported by baseline x86-64:" >&2
            sed -n '1,20p' "$violations" >&2
            rm -f -- "$disassembly" "$violations"
            return 1
            ;;
        1)
            ;;
        *)
            echo "ERROR: failed to scan $label disassembly." >&2
            rm -f -- "$disassembly" "$violations"
            return 2
            ;;
    esac
    rm -f -- "$disassembly" "$violations"
    echo "PASS: $label contains no detected BMI1/BMI2 instructions."
}

scan_disassembly "$kernel_vmlinux" "kernel_ident_mapping_init" "kernel_ident_mapping_init"
scan_disassembly "$compressed_vmlinux" "compressed kernel"
echo "PASS: early kernel boot path is compatible with the x86-64 baseline."
