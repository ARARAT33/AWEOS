#!/bin/bash
# Fixture test: local device approval request/grant/verify, fail-closed.
set -u
cd "$(dirname "$0")/.." || exit 1
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
state="$tmp/state"
fail() { echo "FAIL: $*" >&2; exit 1; }

# No identity -> request fails closed.
sh scripts/awe-device-approval.sh request --state-dir "$state" 2>/dev/null \
    && fail "request without identity must fail"

sh scripts/awe-device-identity.sh init --state-dir "$state" >/dev/null \
    || fail "identity init"

# Verify before grant -> fails (local-unapproved).
sh scripts/awe-device-approval.sh verify --state-dir "$state" 2>/dev/null \
    && fail "verify without grant must fail"

sh scripts/awe-device-approval.sh request --state-dir "$state" --scope local-device-use >/dev/null \
    || fail "request"
python3 - "$state/approval-request.json" <<'PY' || fail "request shape"
import json, sys
r = json.load(open(sys.argv[1]))
assert r["status"] == "pending-local" and r["algorithm"] == "Ed25519"
assert r["audience"].startswith("https://") and len(r["signature"]) == 86
assert r["identityId"].startswith("33id:ed25519:")
PY

sh scripts/awe-device-approval.sh grant --state-dir "$state" >/dev/null || fail "grant"
sh scripts/awe-device-approval.sh verify --state-dir "$state" >/dev/null || fail "verify valid grant"

# Second grant refuses overwrite.
sh scripts/awe-device-approval.sh grant --state-dir "$state" 2>/dev/null \
    && fail "second grant must refuse overwrite"

# Tampered scope breaks signature.
cp "$state/approval-grant.json" "$tmp/grant.bak"
sed -i 's/local-device-use/admin-everything/' "$state/approval-grant.json"
sh scripts/awe-device-approval.sh verify --state-dir "$state" 2>/dev/null \
    && fail "tampered grant must fail verification"
cp "$tmp/grant.bak" "$state/approval-grant.json"

# Expired grant (clock override) fails.
future=$(( $(date -u +%s) + 200000 ))
AWEOS_NOW_EPOCH=$future sh scripts/awe-device-approval.sh verify --state-dir "$state" 2>/dev/null \
    && fail "expired grant must fail verification"

# Invalid scope rejected.
sh scripts/awe-device-approval.sh request --state-dir "$state" --scope 'bad scope!' 2>/dev/null \
    && fail "invalid scope must be rejected"

# Tampered publicKey field fails verification even though the
# signature itself is untouched.
python3 - "$state/approval-grant.json" <<'PY' || fail "pubkey tamper fixture"
import json, sys
p = sys.argv[1]
g = json.load(open(p))
g["publicKey"] = "A" * 43
json.dump(g, open(p, "w"), indent=2)
PY
sh scripts/awe-device-approval.sh verify --state-dir "$state" 2>/dev/null \
    && fail "grant with mismatched publicKey must fail verification"
cp "$tmp/grant.bak" "$state/approval-grant.json"
sh scripts/awe-device-approval.sh verify --state-dir "$state" >/dev/null \
    || fail "restored grant must verify again"

# A request issued in the future is not grantable now.
state2="$tmp/state2"
sh scripts/awe-device-identity.sh init --state-dir "$state2" >/dev/null \
    || fail "identity init (state2)"
future=$(( $(date -u +%s) + 100000 ))
AWEOS_NOW_EPOCH=$future sh scripts/awe-device-approval.sh request \
    --state-dir "$state2" >/dev/null || fail "future request creation"
sh scripts/awe-device-approval.sh grant --state-dir "$state2" 2>/dev/null \
    && fail "future-issued request must not be grantable"

# A grant created in the future does not verify now, but does
# verify at its own (future) clock: window discipline, not expiry.
AWEOS_NOW_EPOCH=$future sh scripts/awe-device-approval.sh grant \
    --state-dir "$state2" >/dev/null || fail "grant at future clock"
sh scripts/awe-device-approval.sh verify --state-dir "$state2" 2>/dev/null \
    && fail "future-dated grant must not verify now"
AWEOS_NOW_EPOCH=$future sh scripts/awe-device-approval.sh verify \
    --state-dir "$state2" >/dev/null || fail "grant must verify inside its window"

# Malformed clock override fails closed.
AWEOS_NOW_EPOCH=not-a-number sh scripts/awe-device-approval.sh verify \
    --state-dir "$state" 2>/dev/null \
    && fail "malformed AWEOS_NOW_EPOCH must fail closed"

# A swapped private key (another identity's key beside this record)
# must fail before anything is signed: record must bind to the key.
state3="$tmp/state3"
sh scripts/awe-device-identity.sh init --state-dir "$state3" >/dev/null \
    || fail "identity init (state3)"
cp "$state3/device.key.pem" "$tmp/state3-key.bak"
cp "$state/device.key.pem" "$state3/device.key.pem"
chmod 600 "$state3/device.key.pem"
sh scripts/awe-device-approval.sh request --state-dir "$state3" 2>/dev/null \
    && fail "request with a key that does not match the record must fail"
[ ! -e "$state3/approval-request.json" ] \
    || fail "refused request must not create a request file"
cp "$tmp/state3-key.bak" "$state3/device.key.pem"
chmod 600 "$state3/device.key.pem"

# A forged approval claim in the identity record fails closed.
cp "$state3/device-identity.json" "$tmp/state3-record.bak"
sed -i 's/"approval": "not-approved"/"approval": "approved"/' \
    "$state3/device-identity.json"
sh scripts/awe-device-approval.sh request --state-dir "$state3" 2>/dev/null \
    && fail "request with forged approval field must fail"
cp "$tmp/state3-record.bak" "$state3/device-identity.json"

# Symlinked record/grant are never trusted.
mv "$state3/device-identity.json" "$tmp/state3-record.json"
ln -s "$tmp/state3-record.json" "$state3/device-identity.json"
sh scripts/awe-device-approval.sh request --state-dir "$state3" 2>/dev/null \
    && fail "request with symlinked identity record must fail"
rm "$state3/device-identity.json"
cp "$tmp/state3-record.json" "$state3/device-identity.json"
sh scripts/awe-device-approval.sh request --state-dir "$state3" >/dev/null \
    || fail "request after restoring a real record"
sh scripts/awe-device-approval.sh grant --state-dir "$state3" >/dev/null \
    || fail "grant (state3)"
mv "$state3/approval-grant.json" "$tmp/state3-grant.json"
ln -s "$tmp/state3-grant.json" "$state3/approval-grant.json"
sh scripts/awe-device-approval.sh verify --state-dir "$state3" 2>/dev/null \
    && fail "verify with symlinked grant must fail"
sh scripts/awe-device-approval.sh show --state-dir "$state3" 2>/dev/null \
    && fail "show with symlinked grant must fail"

echo "PASS: local device approval request/grant/verify is signed, expiring, fail-closed (local-only)."
