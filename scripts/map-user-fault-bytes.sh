#!/usr/bin/env bash
# Map a userspace fault signature from a kernel oops "Code:" line to the exact
# ELF binary and file offset inside a built rootfs tree. Read-only: it never
# modifies the serial log or the rootfs.
#
# Requires GNU grep with PCRE (-P) for the byte-signature search; CI runners
# provide it. Pass --print-signature to only extract and print the signature.
set -euo pipefail

print_only=0
args=()
for arg in "$@"; do
    if [ "$arg" = "--print-signature" ]; then
        print_only=1
    else
        args+=("$arg")
    fi
done

if [ "${#args[@]}" -lt 2 ]; then
    echo "usage: $0 [--print-signature] <serial-log> <elf-root-dir> [<elf-root-dir>...]" >&2
    exit 2
fi

serial_log="${args[0]}"
elf_roots=("${args[@]:1}")

[ -s "$serial_log" ] || { echo "ERROR: serial log is missing or empty: $serial_log" >&2; exit 2; }

code_line="$(grep -m1 -E '(^|[[:space:]])Code: ' "$serial_log" || true)"
if [ -z "$code_line" ]; then
    echo "ERROR: no kernel Code: line found in $serial_log" >&2
    exit 2
fi

# Kernel "Code:" lines list hex bytes separated by spaces; the byte at the
# faulting RIP is wrapped in angle brackets, e.g. "48 89 e5 <c5> f9 ef c0".
payload="${code_line#*Code: }"

hex_bytes=()
marked_index=-1
i=0
for token in $payload; do
    if [[ "$token" =~ ^\<?([0-9a-fA-F]{2})\>?$ ]]; then
        hex_bytes+=("$(printf '%s' "${BASH_REMATCH[1]}" | tr 'A-F' 'a-f')")
        if [[ "$token" == *'<'* ]]; then
            marked_index=$i
        fi
        i=$((i + 1))
    fi
done

if [ "$marked_index" -lt 0 ]; then
    echo "ERROR: Code: line has no marked faulting byte: ${code_line}" >&2
    exit 2
fi

count=${#hex_bytes[@]}

# When the faulting instruction follows the x86-64 "mov eax, imm32; syscall"
# prologue visible in the Code: window (b8 <imm32 LE> 0f 05), decode and report
# the syscall number. Many glibc faults land right after a raw syscall, and the
# syscall number is the fastest way to identify the failing libc call.
syscall_num=""
if [ "$marked_index" -ge 7 ]; then
    b8=$((marked_index - 7))
    imm0=$((b8 + 1))
    imm1=$((b8 + 2))
    imm2=$((b8 + 3))
    imm3=$((b8 + 4))
    off1=$((b8 + 5))
    off2=$((b8 + 6))
    if [ "${hex_bytes[$b8]}" = "b8" ] && [ "${hex_bytes[$off1]}" = "0f" ] && [ "${hex_bytes[$off2]}" = "05" ]; then
        imm="${hex_bytes[$imm3]}${hex_bytes[$imm2]}${hex_bytes[$imm1]}${hex_bytes[$imm0]}"
        syscall_num="$(printf '%d' "0x${imm}")"
    fi
fi

signature=""
fail=1
for span in 8 6 4 2; do
    if [ $((marked_index + span)) -gt "$count" ]; then
        continue
    fi
    sig=""
    pattern=""
    for ((j = marked_index; j < marked_index + span; j++)); do
        sig+="${hex_bytes[$j]} "
        pattern+="\\x${hex_bytes[$j]}"
    done
    sig="${sig% }"
    signature="$sig"

    if [ "$print_only" -eq 1 ]; then
        echo "signature=${sig}"
        exit 0
    fi

    if [ -n "$syscall_num" ]; then
        echo "AWEOS FAULT MAP: signature=${sig} (len=${span}) syscall=${syscall_num}"
    else
        echo "AWEOS FAULT MAP: signature=${sig} (len=${span})"
    fi

    while IFS= read -r -d '' file; do
        offset="$(LC_ALL=C grep -aobP -e "${pattern}" "$file" 2>/dev/null | head -n 1 | cut -d: -f1 || true)"
        if [ -n "$offset" ] && [ "$offset" -eq "$offset" ] 2>/dev/null; then
            if [ -n "$syscall_num" ]; then
                echo "::error::AWEOS FAULT MAP MATCH: ${file} offset=0x$(printf '%x' "$offset") signature=${sig} syscall=${syscall_num}"
            else
                echo "::error::AWEOS FAULT MAP MATCH: ${file} offset=0x$(printf '%x' "$offset") signature=${sig}"
            fi
            fail=0
        fi
    done < <(find "${elf_roots[@]}" -type f -size -20M -print0 2>/dev/null)

    if [ "$fail" -eq 0 ]; then
        break
    fi
done

if [ "$fail" -ne 0 ]; then
    echo "AWEOS FAULT MAP: no rootfs ELF matched the faulting byte signature ${signature}" >&2
    echo "::error::AWEOS FAULT MAP: no rootfs ELF matched the faulting byte signature ${signature}"
    exit 3
fi
