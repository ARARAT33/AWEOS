#!/bin/bash
# Fixture test: real SHA-256 verification, fail-closed.
set -u
cd "$(dirname "$0")/.." || exit 1
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# Fake ISO with a real PVD so structural + digest checks both apply.
python3 - "$tmp/AWEOS.iso" <<'PY'
import sys
data = bytearray(40000)
data[32768:32775] = b"\x01CD001\x01"
open(sys.argv[1], "wb").write(data)
PY
printf 'fake-aosin-payload' > "$tmp/pkg.aosin"

# No sidecar and no digest -> fail closed.
sh scripts/awe-verify-sha256.sh "$tmp/AWEOS.iso" 2>/dev/null \
    && fail "missing digest must fail closed"

sh scripts/awe-verify-sha256.sh --write "$tmp/AWEOS.iso" >/dev/null || fail "write sidecar"
sh scripts/awe-verify-sha256.sh "$tmp/AWEOS.iso" >/dev/null || fail "verify via sidecar"

digest="$(awk '{print $1}' "$tmp/AWEOS.iso.sha256")"
sh scripts/awe-verify-sha256.sh "$tmp/AWEOS.iso" "$digest" >/dev/null || fail "verify explicit digest"
sh scripts/awe-verify-sha256.sh "$tmp/pkg.aosin" "$digest" 2>/dev/null \
    && fail "wrong digest for AOSIN file must fail"

# Tamper after sidecar -> mismatch.
printf 'x' >> "$tmp/AWEOS.iso"
sh scripts/awe-verify-sha256.sh "$tmp/AWEOS.iso" 2>/dev/null \
    && fail "tampered ISO must fail digest verification"

# Malformed digest rejected.
sh scripts/awe-verify-sha256.sh "$tmp/pkg.aosin" "not-hex" 2>/dev/null \
    && fail "malformed digest must be rejected"

echo "PASS: SHA-256 verification is real and fail-closed (sidecar, explicit, tamper, malformed)."
