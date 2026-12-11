#!/usr/bin/env bash
set -euo pipefail

# Return the first CPU exception's PC and a bounded QEMU -dfilter range.
# Hardware IRQ records are deliberately ignored: only a v= record paired
# with the immediately preceding check_exception record is considered.

fail() {
    echo "ERROR: $1" >&2
    exit 1
}

[ "$#" -ge 1 ] || fail "usage: qemu-fault-window.sh DEBUG_LOG [WINDOW_BYTES]"
debug_log="$1"
window_bytes="${2:-0x100}"

[ -f "$debug_log" ] && [ -r "$debug_log" ] && [ ! -L "$debug_log" ] \
    || fail "debug log must be a readable regular file: $debug_log"

exception_line="$(awk '
    /check_exception old:/ { pending = 1; next }
    pending && /v=[0-9a-fA-F]+/ { print; exit }
' "$debug_log")"
[ -n "$exception_line" ] || fail "no CPU exception record found in $debug_log"

pc_hex="$(sed -nE 's/.*pc=([[:xdigit:]]+).*/\1/p' <<< "$exception_line" | head -n 1)"
[[ "$pc_hex" =~ ^[[:xdigit:]]{1,16}$ ]] || fail "first CPU exception has no valid 64-bit pc= field"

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
