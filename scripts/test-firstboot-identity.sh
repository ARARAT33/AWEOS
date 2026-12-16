#!/usr/bin/env bash
# Fixture tests for awe-firstboot-identity: idempotent, fail-closed.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-firstboot-id.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT
export AWEOS_DEVICE_IDENTITY_BIN="$repo_root/scripts/awe-device-identity.sh"
hook="$repo_root/scripts/awe-firstboot-identity.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }

if ! command -v openssl >/dev/null 2>&1; then
    # Without openssl the hook must fail closed and create nothing.
    if sh "$hook" --root "$tmp_root/rootfs" >"$tmp_root/out" 2>&1; then
        fail "hook succeeded without openssl"
    fi
    grep -qi 'openssl' "$tmp_root/out" || fail "missing-openssl failure not explained"
    [ ! -e "$tmp_root/rootfs/var/lib/33id/device/device.key.pem" ] \
        || fail "key created despite missing openssl"
    echo "PASS: first-boot identity fails closed without openssl (positive cases deferred to CI)."
    exit 0
fi

# First run creates a local-unapproved identity.
sh "$hook" --root "$tmp_root/rootfs" >"$tmp_root/out1"
grep -q 'local-unapproved' "$tmp_root/out1" || fail "creation not reported local-unapproved"
record="$tmp_root/rootfs/var/lib/33id/device/device-identity.json"
key="$tmp_root/rootfs/var/lib/33id/device/device.key.pem"
[ -f "$record" ] && [ -f "$key" ] || fail "identity files missing after first run"
[ "$(stat -c '%a' "$key")" = "600" ] || fail "private key mode is not 600"
id1="$(sed -n 's/.*"identityId": *"\([^"]*\)".*/\1/p' "$record")"
[ -n "$id1" ] || fail "identityId missing"

# Second run is idempotent: same identity, verified, not recreated.
sh "$hook" --root "$tmp_root/rootfs" >"$tmp_root/out2"
grep -q 'existing local device identity verified' "$tmp_root/out2" \
    || fail "second run did not verify existing identity"
id2="$(sed -n 's/.*"identityId": *"\([^"]*\)".*/\1/p' "$record")"
[ "$id1" = "$id2" ] || fail "identity changed on second run ($id1 -> $id2)"

# Partial state (record without key) must fail and change nothing.
mkdir -p "$tmp_root/partial/var/lib/33id/device"
cp "$record" "$tmp_root/partial/var/lib/33id/device/device-identity.json"
if sh "$hook" --root "$tmp_root/partial" >"$tmp_root/out3" 2>&1; then
    fail "partial identity state was accepted"
fi
grep -q 'partial device identity state' "$tmp_root/out3" || fail "partial state not explained"
[ ! -e "$tmp_root/partial/var/lib/33id/device/device.key.pem" ] \
    || fail "hook created a key over partial state"

# Partial state (key without record) must also fail.
mkdir -p "$tmp_root/partial2/var/lib/33id/device"
cp "$key" "$tmp_root/partial2/var/lib/33id/device/device.key.pem"
chmod 600 "$tmp_root/partial2/var/lib/33id/device/device.key.pem"
if sh "$hook" --root "$tmp_root/partial2" >/dev/null 2>&1; then
    fail "key-only partial state was accepted"
fi
[ ! -e "$tmp_root/partial2/var/lib/33id/device/device-identity.json" ] \
    || fail "hook created a record over partial state"

# Loose key permissions on an existing identity must fail verification.
chmod 644 "$key"
if sh "$hook" --root "$tmp_root/rootfs" >/dev/null 2>&1; then
    fail "loose key permissions were accepted"
fi
chmod 600 "$key"

# Symlinked key/record/state-dir must fail closed and stay untouched:
# a planted symlink must not redirect the key write or verification.
mkdir -p "$tmp_root/symlink/var/lib/33id/device"
ln -s "$key" "$tmp_root/symlink/var/lib/33id/device/device.key.pem"
cp "$record" "$tmp_root/symlink/var/lib/33id/device/device-identity.json"
if sh "$hook" --root "$tmp_root/symlink" >"$tmp_root/out4" 2>&1; then
    fail "symlinked private key was accepted"
fi
grep -q 'is a symlink' "$tmp_root/out4" || fail "symlink rejection not explained"
# Dangling symlink key with no record: must not be replaced/completed.
mkdir -p "$tmp_root/dangling/var/lib/33id/device"
ln -s "$tmp_root/nowhere.key" "$tmp_root/dangling/var/lib/33id/device/device.key.pem"
if sh "$hook" --root "$tmp_root/dangling" >/dev/null 2>&1; then
    fail "dangling symlink key was accepted"
fi
[ -L "$tmp_root/dangling/var/lib/33id/device/device.key.pem" ] \
    || fail "dangling symlink was replaced"
[ ! -e "$tmp_root/dangling/var/lib/33id/device/device-identity.json" ] \
    || fail "record created over dangling symlink state"
# Symlinked state directory itself is refused.
mkdir -p "$tmp_root/real-state"
ln -s "$tmp_root/real-state" "$tmp_root/link-state"
if sh "$hook" --state-dir "$tmp_root/link-state" >/dev/null 2>&1; then
    fail "symlinked state directory was accepted"
fi
[ ! -e "$tmp_root/real-state/device.key.pem" ] \
    || fail "key written through symlinked state directory"

# openssl missing (empty PATH): creation reports not-available and
# creates nothing; an existing identity is reported not-available for
# verification (not "corrupt") and left byte-identical.
mkdir -p "$tmp_root/no-bin"
if PATH="$tmp_root/no-bin" /bin/sh "$hook" --root "$tmp_root/noopenssl" >"$tmp_root/out5" 2>&1; then
    fail "hook succeeded without openssl on PATH"
fi
grep -q 'not-available' "$tmp_root/out5" || fail "missing openssl not reported not-available"
[ ! -e "$tmp_root/noopenssl/var/lib/33id/device/device.key.pem" ] \
    || fail "key created without openssl"
cp "$key" "$tmp_root/key.before"; cp "$record" "$tmp_root/record.before"
if PATH="$tmp_root/no-bin" /bin/sh "$hook" --root "$tmp_root/rootfs" >"$tmp_root/out6" 2>&1; then
    fail "existing identity verified without openssl"
fi
grep -q 'not-available' "$tmp_root/out6" \
    || fail "unverifiable-without-openssl identity not reported not-available"
cmp "$tmp_root/key.before" "$key" || fail "key modified when openssl missing"
cmp "$tmp_root/record.before" "$record" || fail "record modified when openssl missing"

# Unknown argument is rejected.
if sh "$hook" --bogus >/dev/null 2>&1; then
    fail "unknown argument accepted"
fi

echo "PASS: first-boot identity hook is idempotent, local-unapproved, fail-closed on partial/corrupt/symlink state, and reports not-available without openssl."
