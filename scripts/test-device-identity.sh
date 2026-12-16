#!/bin/bash
# Regression tests for scripts/awe-device-identity.sh (local-only 33ID
# device identity) and its diagnostics reporting. Pins the honest
# contract: local-unapproved, never authenticated/approved, private key
# 0600 and never in the public record, no overwrite, fail-closed
# verification on tampering or loose permissions.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="${ROOT}/scripts/awe-device-identity.sh"
DIAG="${ROOT}/scripts/aweos-diagnostics.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

bash -n "${TOOL}" || fail "device identity script has a bash syntax error"
sh -n "${TOOL}" || fail "device identity script has a POSIX sh syntax error"
command -v openssl >/dev/null 2>&1 || { echo "SKIP: openssl unavailable"; exit 0; }

STATE="${TMP}/state"

# 1. show/verify before init fail closed.
sh "${TOOL}" show --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "show before init must fail"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "verify before init must fail"

# 2. init creates key (0600) + public record (local-unapproved, no secret).
out="$(sh "${TOOL}" init --state-dir "${STATE}")" || fail "init failed: ${out}"
grep -q 'local-unapproved' <<<"${out}" || fail "init must state local-unapproved"
grep -q 'NOT authenticated or approved' <<<"${out}" \
    || fail "init must not claim authentication/approval"
[ -f "${STATE}/device.key.pem" ] || fail "private key not created"
[ "$(stat -c '%a' "${STATE}/device.key.pem")" = "600" ] \
    || fail "private key must be 0600"
[ -f "${STATE}/device-identity.json" ] || fail "identity record not created"
grep -q '"status": "local-unapproved"' "${STATE}/device-identity.json" \
    || fail "record status must be local-unapproved"
grep -qi 'PRIVATE KEY' "${STATE}/device-identity.json" \
    && fail "public record must never contain private key material"

# 3. identityId/publicKey follow the 33ID standard shapes, and the id is
#    really base64url(SHA-256(raw public key)) — recomputed independently.
if command -v python3 >/dev/null 2>&1; then
    python3 - "${STATE}" <<'PY' || fail "identity record failed independent validation"
import base64, hashlib, json, re, subprocess, sys
state = sys.argv[1]
rec = json.load(open(f"{state}/device-identity.json"))
assert rec["version"] == 1 and rec["algorithm"] == "Ed25519"
assert rec["status"] == "local-unapproved" and rec["approval"] == "not-approved"
assert re.fullmatch(r"33id:ed25519:[A-Za-z0-9_-]{43}", rec["identityId"]), rec["identityId"]
assert re.fullmatch(r"[A-Za-z0-9_-]{43}", rec["publicKey"])
der = subprocess.run(["openssl", "pkey", "-in", f"{state}/device.key.pem",
                      "-pubout", "-outform", "DER"], capture_output=True, check=True).stdout
raw = der[-32:]
b64 = lambda b: base64.urlsafe_b64encode(b).decode().rstrip("=")
assert rec["publicKey"] == b64(raw), "publicKey must be raw key, base64url"
assert rec["identityId"] == "33id:ed25519:" + b64(hashlib.sha256(raw).digest())
PY
fi

# 4. verify passes; show prints the public record only.
out="$(sh "${TOOL}" verify --state-dir "${STATE}")" || fail "verify failed: ${out}"
grep -q 'NOT authentication and NOT device approval' <<<"${out}" \
    || fail "verify must not claim authentication/approval"
sh "${TOOL}" show --state-dir "${STATE}" | grep -q 'identityId' \
    || fail "show must print the public record"

# 5. Re-init refuses to overwrite; identity unchanged.
before="$(cat "${STATE}/device-identity.json")"
sh "${TOOL}" init --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "second init must refuse to overwrite"
[ "$(cat "${STATE}/device-identity.json")" = "${before}" ] \
    || fail "refused overwrite must leave identity unchanged"

# 6. Tampered record and loose key permissions fail verification.
cp "${STATE}/device-identity.json" "${TMP}/record.bak"
sed -i 's/"status": "local-unapproved"/"status": "approved"/' \
    "${STATE}/device-identity.json"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "forged approved status must fail verification"
cp "${TMP}/record.bak" "${STATE}/device-identity.json"
chmod 0644 "${STATE}/device.key.pem"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "world-readable private key must fail verification"
chmod 0600 "${STATE}/device.key.pem"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null \
    || fail "restored identity must verify again"

# 7. --root maps to <root>/var/lib/33id/device; diagnostics report the
#    identity honestly (present = local-unapproved, auth still
#    NOT-IMPLEMENTED; absent = WARN, never a pass claim).
FIX="${TMP}/rootfs"
mkdir -p "${FIX}/etc/33id" "${FIX}/boot" "${FIX}/proc" "${FIX}/sys" \
         "${FIX}/dev" "${FIX}/run" "${FIX}/var/lib/awepkg"
printf 'PRETTY_NAME="AWEOS fixture"\n' > "${FIX}/etc/os-release"
cp "${ROOT}/limine.conf" "${FIX}/boot/limine.conf"
printf 'fixture-kernel' > "${FIX}/boot/bzImage"
printf 'fixture-initramfs' > "${FIX}/boot/aweos-initramfs.cpio.gz"
cp "${ROOT}/33id.json" "${FIX}/etc/33id/33id.json"

out="$(sh "${DIAG}" --root "${FIX}")" || fail "fixture diagnostics must exit 0"
grep -q '^WARN .*device-identity.*absent' <<<"${out}" \
    || fail "absent device identity must be WARN"
grep -q '^NOT-IMPLEMENTED .*33id-auth' <<<"${out}" \
    || fail "33ID auth must remain NOT-IMPLEMENTED"

sh "${TOOL}" init --root "${FIX}" >/dev/null || fail "init --root failed"
[ -f "${FIX}/var/lib/33id/device/device-identity.json" ] \
    || fail "--root must place identity under var/lib/33id/device"
out="$(sh "${DIAG}" --root "${FIX}")" || fail "diagnostics with identity must exit 0"
grep -q '^PASS .*device-identity.*local-unapproved' <<<"${out}" \
    || fail "present identity must report local-unapproved"
grep -q 'not authentication or approval' <<<"${out}" \
    || fail "diagnostics must not claim authentication/approval"
grep -q '^NOT-IMPLEMENTED .*33id-auth' <<<"${out}" \
    || fail "device identity must not turn 33ID auth into implemented"

# 8. World-readable key in a rootfs is a diagnostics FAIL.
chmod 0644 "${FIX}/var/lib/33id/device/device.key.pem"
if out="$(sh "${DIAG}" --root "${FIX}")"; then
    fail "loose private key permissions must fail diagnostics"
fi
grep -q '^FAIL .*device-identity' <<<"${out}" \
    || fail "loose key permissions must report FAIL device-identity"

# 9. Unknown command/arguments rejected.
sh "${TOOL}" login --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "there must be no login command"
sh "${TOOL}" init --bogus >/dev/null 2>&1 \
    && fail "unknown argument must fail"

# 10. A pre-planted dangling symlink at the key path must not be
#     followed or replaced: init refuses and creates nothing.
LINKSTATE="${TMP}/link-state"
mkdir -p "${LINKSTATE}"
ln -s "${TMP}/outside-key.pem" "${LINKSTATE}/device.key.pem"
sh "${TOOL}" init --state-dir "${LINKSTATE}" >/dev/null 2>&1 \
    && fail "init must refuse a symlinked key path"
[ ! -e "${TMP}/outside-key.pem" ] \
    || fail "init must not write a private key through a symlink"
[ ! -e "${LINKSTATE}/device-identity.json" ] \
    || fail "refused init must not create an identity record"

# 11. A pre-existing loose state directory is tightened to 0700, and
#     no mktemp staging files are left behind after init.
LOOSE="${TMP}/loose-state"
mkdir -p "${LOOSE}"; chmod 0755 "${LOOSE}"
sh "${TOOL}" init --state-dir "${LOOSE}" >/dev/null \
    || fail "init in pre-existing state dir failed"
[ "$(stat -c '%a' "${LOOSE}")" = "700" ] \
    || fail "state directory must be tightened to 0700"
leftover="$(ls -A "${LOOSE}" | grep -v -e '^device.key.pem$' -e '^device-identity.json$' || true)"
[ -z "${leftover}" ] || fail "staging files left behind: ${leftover}"

echo "PASS: local device identity is local-unapproved, fail-closed, honestly reported."
