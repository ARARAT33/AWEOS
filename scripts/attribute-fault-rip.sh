#!/bin/bash
set -euo pipefail

# Attribute a fatal QEMU guest RIP to a kernel symbol using the built
# kernel's System.map. Inputs:
#   $1 - QEMU -d int debug trace
#   $2 - kernel System.map (from build/linux-x86_64/System.map)
#   $3 - optional label used in the emitted GitHub annotations
# Behavior:
#   - pairs check_exception records with their following v= records so
#     hardware IRQs are never mistaken for CPU exceptions,
#   - selects the TERMINAL (last) exception record: early boot legitimately
#     takes many handled page faults, so the first record is usually benign
#     and the fatal fault is only visible at the end of the trace,
#   - finds the System.map symbol whose range contains that RIP and emits
#     the symbol name with the offset into it (exact digit-wise 64-bit hex
#     arithmetic, never floating-point or shell-arithmetic precision),
#   - fails closed (non-zero exit) when the trace has no exception records,
#     the RIP is missing, or the System.map is absent or unparsable.

TRACE="${1:-}"
SYMBOL_MAP="${2:-}"
LABEL="${3:-boot}"

[ -n "${TRACE}" ] || { echo "ERROR: usage: attribute-fault-rip.sh <debug-trace> <System.map> [label]" >&2; exit 1; }
[ -n "${SYMBOL_MAP}" ] || { echo "ERROR: usage: attribute-fault-rip.sh <debug-trace> <System.map> [label]" >&2; exit 1; }
{ [ -f "${TRACE}" ] && [ -s "${TRACE}" ]; } || { echo "ERROR: debug trace ${TRACE} is missing or empty." >&2; exit 1; }
{ [ -f "${SYMBOL_MAP}" ] && [ -s "${SYMBOL_MAP}" ]; } || { echo "ERROR: System.map ${SYMBOL_MAP} is missing or empty." >&2; exit 1; }

terminal_rip="$(awk '
    /check_exception old:/ { pending = $0; next }
    pending != "" && /v=[0-9a-fA-F]+/ {
        pending = ""
        last = $0
    }
    END { if (last != "") print last }
' "${TRACE}")"

[ -n "${terminal_rip}" ] || { echo "ERROR: no CPU exception records found in ${TRACE}; nothing to attribute." >&2; exit 1; }

rip="$(printf '%s\n' "${terminal_rip}" | grep -oE 'pc=[0-9a-fA-F]+' | tail -n 1 | cut -d= -f2 || true)"
[ -n "${rip}" ] || { echo "ERROR: terminal exception record carries no pc= field: ${terminal_rip}" >&2; exit 1; }

vector="$(printf '%s\n' "${terminal_rip}" | grep -oE 'v=[0-9a-fA-F]+' | tail -n 1 || true)"
error_code="$(printf '%s\n' "${terminal_rip}" | grep -oE 'e=[0-9a-fA-F]+' | tail -n 1 || true)"
cr2="$(printf '%s\n' "${terminal_rip}" | grep -oE 'cr2=0?[0-9a-fA-F]+' | tail -n 1 || true)"

ctx="${vector} ${error_code}${cr2:+ ${cr2}}"

verdict="$(awk -v rip="${rip}" '
    function hdec(h,    v, i) {
        v = 0
        for (i = 1; i <= length(h); i++)
            v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1
        return v
    }
    function hdiff(a, b,    i, hex, da, db, val, borrow, res) {
        res = ""; borrow = 0; hex = "0123456789abcdef"
        for (i = 16; i >= 1; i--) {
            da = index(hex, substr(a, i, 1)) - 1
            db = index(hex, substr(b, i, 1)) - 1
            val = da - db - borrow
            if (val < 0) { val += 16; borrow = 1 } else { borrow = 0 }
            res = substr(hex, val + 1, 1) res
        }
        return res
    }
    BEGIN {
        r = tolower(rip)
        gsub(/^0x/, "", r)
        while (length(r) < 16) r = "0" r
    }
    {
        a = tolower($1)
        gsub(/^0x/, "", a)
        if (a == "") next
        while (length(a) < 16) a = "0" a
        if (r >= a) {
            if (best_addr == "" || a > best_addr) {
                best_addr = a; best_type = $2; best_name = $3
            }
        } else {
            if (next_addr == "" || a < next_addr) next_addr = a
        }
    }
    END {
        if (best_name == "") { print "UNMAPPED"; exit }
        off = hdiff(r, best_addr)
        if (next_addr != "" && r >= next_addr) { print "PAST", best_type, best_name, best_addr; exit }
        d = hdec(off)
        if (d <= 1048576) print "INSIDE", best_type, best_name, best_addr, d
        else print "PAST", best_type, best_name, best_addr
    }
' "${SYMBOL_MAP}")"

vkind="$(printf '%s' "${verdict}" | cut -d' ' -f1)"
if [ "${vkind}" = "INSIDE" ]; then
    stype="$(printf '%s' "${verdict}" | cut -d' ' -f2)"
    sname="$(printf '%s' "${verdict}" | cut -d' ' -f3)"
    saddr="$(printf '%s' "${verdict}" | cut -d' ' -f4)"
    offset="$(printf '%s' "${verdict}" | cut -d' ' -f5)"
    echo "::error::AWEOS ${LABEL} fatal exception ${ctx}: RIP 0x${rip} is inside kernel symbol ${sname} (${stype}, +${offset} bytes from 0x${saddr})."
elif [ "${vkind}" = "PAST" ]; then
    stype="$(printf '%s' "${verdict}" | cut -d' ' -f2)"
    sname="$(printf '%s' "${verdict}" | cut -d' ' -f3)"
    saddr="$(printf '%s' "${verdict}" | cut -d' ' -f4)"
    echo "::error::AWEOS ${LABEL} fatal exception ${ctx}: RIP 0x${rip} is past the end of the nearest preceding symbol ${sname} (${stype}, 0x${saddr}); the symbol map may be stale or the kernel image is corrupted."
else
    echo "::error::AWEOS ${LABEL} fatal RIP 0x${rip} (${ctx}) could not be attributed: no System.map symbol at or below the RIP."
    exit 1
fi
