#!/usr/bin/env bash
set -euo pipefail

# Return a CPU exception's PC and a bounded QEMU -dfilter range.
# Hardware IRQ records are deliberately ignored: only a v= record paired
# with the immediately preceding check_exception record is considered.
#
# Selection (third argument, default "first"):
#   first  - the first CPU exception in the trace. Correct when the boot
#            dies immediately (for example an early #UD).
#   last   - the final CPU exception in the trace. Early boot legitimately
#            takes many handled page faults (demand mapping/KASLR probing),
#            so when a trace carries many exception records the terminal
#            record is the fatal one and the first record is benign.

fail() {
    echo "ERROR: $1" >&2
    exit 1
}

[ "$#" -ge 1 ] || fail "usage: qemu-fault-window.sh DEBUG_LOG [WINDOW_BYTES] [first|last]"
debug_log="$1"
window_bytes="${2:-0x100}"
selection="${3:-first}"

case "${selection}" in
    first|last) ;;
    *) fail "selection must be 'first' or 'last': ${selection}" ;;
esac

[ -f "$debug_log" ] && [ -r "$debug_log" ] && [ ! -L "$debug_log" ] \
    || fail "debug log must be a readable regular file: $debug_log"

if [ "${selection}" = "first" ]; then
    exception_line="$(awk '
        /check_exception old:/ { pending = 1; next }
        pending && /v=[0-9a-fA-F]+/ { print; exit }
    ' "$debug_log")"
else
    exception_line="$(awk '
        /check_exception old:/ { pending_check = $0; next }
        pending_check != "" && /v=[0-9a-fA-F]+/ {
            last_check = pending_check
            last_record = $0
            pending_check = ""
        }
        END {
            if (last_record != "") print last_record
        }
    ' "$debug_log")"
fi
[ -n "$exception_line" ] || fail "no CPU exception record found in $debug_log"

pc_hex="$(sed -nE 's/.*pc=([[:xdigit:]]+).*/\1/p' <<< "$exception_line" | head -n 1)"
[[ "$pc_hex" =~ ^[[:xdigit:]]{1,16}$ ]] || fail "selected CPU exception has no valid 64-bit pc= field"

command -v python3 >/dev/null 2>&1 \
    || fail "python3 is required for the bounded fault-window computation"

python3 - "$pc_hex" "$window_bytes" <<'PY'
import re
import sys

pc_text, window_text = sys.argv[1:3]
if not re.fullmatch(r"[0-9a-fA-F]{1,16}", pc_text):
    raise SystemExit("ERROR: malformed exception PC")
try:
    pc = int(pc_text, 16)
    window = int(window_text, 0)
except ValueError:
    raise SystemExit("ERROR: PC or window is not a valid integer")
if window < 1 or window > 0x100000:
    raise SystemExit("ERROR: window must be between 1 and 0x100000 bytes")
limit = (1 << 64) - 1
start = max(0, pc - window)
end = min(limit, pc + window)
print(f"0x{pc:016x} 0x{start:016x}..0x{end:016x}")
PY
