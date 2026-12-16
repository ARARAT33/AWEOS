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

# 12. A non-Ed25519 key with a record crafted from its DER tail must
#     not verify as a 33id:ed25519: identity (EC and X25519; the
#     latter's SPKI is also 44 bytes, so length alone cannot tell).
for algo in EC X25519; do
    FAKE="${TMP}/fake-${algo}"
    mkdir -p "${FAKE}"; chmod 0700 "${FAKE}"
    if [ "${algo}" = EC ]; then
        openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
            -out "${FAKE}/device.key.pem" 2>/dev/null
    else
        openssl genpkey -algorithm X25519 -out "${FAKE}/device.key.pem" 2>/dev/null
    fi
    chmod 0600 "${FAKE}/device.key.pem"
    fake_pub="$(openssl pkey -in "${FAKE}/device.key.pem" -pubout -outform DER 2>/dev/null \
        | tail -c 32 | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
    fake_id="33id:ed25519:$(openssl pkey -in "${FAKE}/device.key.pem" -pubout -outform DER 2>/dev/null \
        | tail -c 32 | openssl dgst -sha256 -binary | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
    printf '{\n  "version": 1,\n  "kind": "aweos-device-identity",\n  "algorithm": "Ed25519",\n  "identityId": "%s",\n  "publicKey": "%s",\n  "status": "local-unapproved",\n  "approval": "not-approved"\n}\n' \
        "${fake_id}" "${fake_pub}" > "${FAKE}/device-identity.json"
    sh "${TOOL}" verify --state-dir "${FAKE}" >/dev/null 2>&1 \
        && fail "${algo} key must not verify as an Ed25519 device identity"
done

# 13. Forged claim-bearing record fields fail verification even when
#     identityId/publicKey still match the key.
for forge in 's/"approval": "not-approved"/"approval": "approved"/' \
             's/"algorithm": "Ed25519"/"algorithm": "RSA"/' \
             's/"kind": "aweos-device-identity"/"kind": "forged"/' \
             's/"version": 1/"version": 2/'; do
    cp "${TMP}/record.bak" "${STATE}/device-identity.json"
    sed -i "${forge}" "${STATE}/device-identity.json"
    sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null 2>&1 \
        && fail "forged record field must fail verification: ${forge}"
done
cp "${TMP}/record.bak" "${STATE}/device-identity.json"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null \
    || fail "restored record must verify again"

# 14. Symlinked state directory: init refuses and leaves the target
#     untouched (no chmod, no key written outside); verify refuses.
OUTSIDE="${TMP}/outside"; mkdir -p "${OUTSIDE}"; chmod 0755 "${OUTSIDE}"
ln -s "${OUTSIDE}" "${TMP}/link-state-dir"
sh "${TOOL}" init --state-dir "${TMP}/link-state-dir" >/dev/null 2>&1 \
    && fail "init must refuse a symlinked state directory"
[ "$(stat -c '%a' "${OUTSIDE}")" = "755" ] \
    || fail "refused init must not chmod the symlink target"
[ ! -e "${OUTSIDE}/device.key.pem" ] \
    || fail "refused init must not write a key through a symlinked state directory"
ln -s "${STATE}" "${TMP}/link-to-real-state"
sh "${TOOL}" verify --state-dir "${TMP}/link-to-real-state" >/dev/null 2>&1 \
    && fail "verify must refuse a symlinked state directory"

# 15. Symlinked record: show and verify refuse (key itself is real).
LINKREC="${TMP}/link-record"; mkdir -p "${LINKREC}"; chmod 0700 "${LINKREC}"
cp "${STATE}/device.key.pem" "${LINKREC}/device.key.pem"
chmod 0600 "${LINKREC}/device.key.pem"
ln -s "${STATE}/device-identity.json" "${LINKREC}/device-identity.json"
sh "${TOOL}" show --state-dir "${LINKREC}" >/dev/null 2>&1 \
    && fail "show must refuse a symlinked identity record"
sh "${TOOL}" verify --state-dir "${LINKREC}" >/dev/null 2>&1 \
    && fail "verify must refuse a symlinked identity record"

# 16. Loosened state directory fails verification; 0700 restores it.
chmod 0755 "${STATE}"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "world-traversable state directory must fail verification"
chmod 0700 "${STATE}"
sh "${TOOL}" verify --state-dir "${STATE}" >/dev/null \
    || fail "state directory restored to 0700 must verify again"

# 17. Diagnostics: a symlinked identity record is FAIL, never PASS.
chmod 0600 "${FIX}/var/lib/33id/device/device.key.pem"
mv "${FIX}/var/lib/33id/device/device-identity.json" "${TMP}/fix-record.json"
ln -s "${TMP}/fix-record.json" "${FIX}/var/lib/33id/device/device-identity.json"
if out="$(sh "${DIAG}" --root "${FIX}")"; then
    fail "symlinked identity record must fail diagnostics"
fi
grep -q '^FAIL .*device-identity.*symlink' <<<"${out}" \
    || fail "symlinked identity record must report FAIL device-identity symlink"

# 18. announce: self-signed 33ID announcement, local-unapproved only.
ann="$(sh "${TOOL}" announce --state-dir "${STATE}")" \
    || fail "announce must succeed for a consistent identity"
grep -q '"kind": "33id-peer-identity-announcement"' <<<"${ann}" \
    || fail "announcement kind missing"
grep -q '"project": "AWEOS"' <<<"${ann}" || fail "announcement project must be AWEOS"
grep -q '"subjectKind": "aweos-device"' <<<"${ann}" \
    || fail "announcement subjectKind must be aweos-device"
grep -q '"status": "local-unapproved"' <<<"${ann}" \
    || fail "announcement status must be local-unapproved"
grep -Eq '"signature": "[A-Za-z0-9_-]{86}"' <<<"${ann}" \
    || fail "announcement signature must be 86-char base64url"
grep -Eq '"nonce": "[A-Za-z0-9_-]{43}"' <<<"${ann}" \
    || fail "announcement nonce must be 43-char base64url"
# A loosened key must not announce (same fail-closed gate as verify).
chmod 0644 "${STATE}/device.key.pem"
sh "${TOOL}" announce --state-dir "${STATE}" >/dev/null 2>&1 \
    && fail "announce must refuse a loosened private key"
chmod 0600 "${STATE}/device.key.pem"
# No identity, no announcement.
sh "${TOOL}" announce --state-dir "${TMP}/no-such-state" >/dev/null 2>&1 \
    && fail "announce must fail without an identity"


# 19. verify-announcement: consuming side verifies our own announce
# output and rejects forged/tampered announcements fail-closed.
printf '%s\n' "${ann}" > "${TMP}/announcement.json"
out="$(sh "${TOOL}" verify-announcement "${TMP}/announcement.json")" \
    || fail "verify-announcement must accept a valid announcement"
grep -q 'local-unapproved' <<<"${out}" \
    || fail "verify-announcement must report local-unapproved"
sed 's/local-unapproved/approved/' "${TMP}/announcement.json" > "${TMP}/forged.json"
sh "${TOOL}" verify-announcement "${TMP}/forged.json" >/dev/null 2>&1 \
    && fail "verify-announcement must reject an approved-status forgery"
sed 's/"aweos-device"\]/"aweos-device","admin"]/' "${TMP}/announcement.json" > "${TMP}/tampered.json"
sh "${TOOL}" verify-announcement "${TMP}/tampered.json" >/dev/null 2>&1 \
    && fail "verify-announcement must reject tampered capabilities"
sh "${TOOL}" verify-announcement "${TMP}/no-such.json" >/dev/null 2>&1 \
    && fail "verify-announcement must fail on a missing file"

echo "PASS: local device identity is local-unapproved, fail-closed, honestly reported."
