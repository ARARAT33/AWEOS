#!/bin/bash
# Regression tests for scripts/aweos-diagnostics.sh.
# The old script always printed "All Systems Normal" and exited 0.
# These tests pin the honest contract: FAIL + nonzero exit when boot
# artifacts are missing, NOT-IMPLEMENTED for 33ID auth / AWENET, and
# exit 0 only when no check fails.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIAG="${ROOT}/scripts/aweos-diagnostics.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

bash -n "${DIAG}" || fail "diagnostics script has a bash syntax error"
sh -n "${DIAG}" || fail "diagnostics script has a POSIX sh syntax error"
grep -q 'All Systems Normal' "${DIAG}" && fail "unconditional healthy claim is back"

# 1. Complete fixture rootfs: exit 0, boot checks PASS, integration
#    honestly NOT-IMPLEMENTED (manifest present, no auth client).
FIX="${TMP}/rootfs"
mkdir -p "${FIX}/etc/33id" "${FIX}/boot" "${FIX}/proc" "${FIX}/sys" \
         "${FIX}/dev" "${FIX}/run" "${FIX}/var/lib/awepkg"
printf 'PRETTY_NAME="AWEOS fixture"\n' > "${FIX}/etc/os-release"
cp "${ROOT}/limine.conf" "${FIX}/boot/limine.conf"
printf 'fixture-kernel' > "${FIX}/boot/bzImage"
printf 'fixture-initramfs' > "${FIX}/boot/aweos-initramfs.cpio.gz"
cp "${ROOT}/33id.json" "${FIX}/etc/33id/33id.json"

out="$(sh "${DIAG}" --root "${FIX}")" || fail "complete fixture must exit 0: ${out}"
grep -q '^PASS .*boot-config' <<<"${out}" || fail "boot-config must PASS on fixture"
grep -q '^PASS .*kernel-image' <<<"${out}" || fail "kernel-image must PASS on fixture"
grep -q '^NOT-IMPLEMENTED .*33id-auth.*not implemented' <<<"${out}" \
    || fail "33ID auth must be NOT-IMPLEMENTED (manifest is not authentication)"
grep -q '^NOT-IMPLEMENTED .*awenet' <<<"${out}" \
    || fail "AWENET must be NOT-IMPLEMENTED without a client"

# 2. Missing kernel image: FAIL and nonzero exit (fail-closed).
rm "${FIX}/boot/bzImage"
if out="$(sh "${DIAG}" --root "${FIX}")"; then
    fail "missing bzImage must exit nonzero"
fi
grep -q '^FAIL .*kernel-image' <<<"${out}" || fail "missing bzImage must report FAIL"
grep -q 'NOT verified bootable' <<<"${out}" || fail "failure summary must not claim health"

# 3. Empty kernel image is also a failure, not a pass.
: > "${FIX}/boot/bzImage"
if sh "${DIAG}" --root "${FIX}" >/dev/null; then
    fail "empty bzImage must exit nonzero"
fi

# 4. Unknown arguments are rejected, not ignored.
if sh "${DIAG}" --bogus >/dev/null 2>&1; then
    fail "unknown argument must exit nonzero"
fi

# 5. The 33id.json manifest is valid JSON with honest identity status.
if command -v python3 >/dev/null 2>&1; then
    python3 - "${ROOT}/33id.json" <<'PY' || fail "33id.json failed validation"
import json, sys
m = json.load(open(sys.argv[1]))
assert m["schemaVersion"] == 1
assert m["project"] == "AWEOS"
assert m["repository"] == "https://github.com/ARARAT33/AWEOS"
assert m["identity"] == {**m["identity"], "standard": "33ID", "status": "not-implemented"}
assert m["conformance"]["score"] is None
assert m["conformance"]["grade"] == "Not graded"
assert len(m["auditedCommit"]) == 40
PY
fi

# 6. --json emits one parseable summary object; exit status unchanged.
json_out="$(sh "${DIAG}" --root "${ROOT}" --json)" && fail "--json on incomplete root must exit nonzero"
printf '%s' "$json_out" > "${TMP}/diag.json"
python3 - "${TMP}/diag.json" <<'PYEOF' || fail "--json output invalid"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "aweos-diagnostics" and d["result"] == "FAIL"
assert d["summary"]["fail"] >= 1 and len(d["checks"]) >= 10
assert all(set(c) == {"status", "check", "detail"} for c in d["checks"])
PYEOF

# 7. AWENET config validation matches awe-awenet-status: a traversal
#    client name, a non-boolean AWENET_ENABLED, or an unknown key is a
#    FAIL (misconfigured), never a satisfied client check or a silent
#    "disabled".
AWFIX="${TMP}/awenet-root"
mkdir -p "${AWFIX}/etc/aweos" "${AWFIX}/usr/bin" "${AWFIX}/bin"
printf '#!/bin/sh\n' > "${AWFIX}/bin/sh"; chmod +x "${AWFIX}/bin/sh"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=../../bin/sh\n' \
    > "${AWFIX}/etc/aweos/awenet.conf"
if out="$(sh "${DIAG}" --root "${AWFIX}")"; then
    fail "traversal AWENET_CLIENT must exit nonzero"
fi
grep -q '^FAIL .*awenet.*misconfigured' <<<"${out}" \
    || fail "traversal AWENET_CLIENT must FAIL as misconfigured: ${out}"
printf 'AWENET_ENABLED=yes\nAWENET_CLIENT=none\n' \
    > "${AWFIX}/etc/aweos/awenet.conf"
if out="$(sh "${DIAG}" --root "${AWFIX}")"; then
    fail "AWENET_ENABLED=yes must exit nonzero"
fi
grep -q '^FAIL .*awenet.*AWENET_ENABLED must be true or false' <<<"${out}" \
    || fail "non-boolean AWENET_ENABLED must FAIL, not read as disabled"
printf 'AWENET_ENABLED=false\nAWENET_CLIENT=none\nAWENET_PEER=example\n' \
    > "${AWFIX}/etc/aweos/awenet.conf"
if out="$(sh "${DIAG}" --root "${AWFIX}")"; then
    fail "unknown awenet.conf key must exit nonzero"
fi
grep -q '^FAIL .*awenet.*unknown line' <<<"${out}" \
    || fail "unknown awenet.conf key must FAIL as misconfigured"
# The shipped default config stays honestly NOT-IMPLEMENTED.
printf '# AWENET is not integrated in AWEOS yet: no client ships in this image.\nAWENET_ENABLED=false\nAWENET_CLIENT=none\n' \
    > "${AWFIX}/etc/aweos/awenet.conf"
out="$(sh "${DIAG}" --root "${AWFIX}" || true)"
grep -q '^NOT-IMPLEMENTED .*awenet' <<<"${out}" \
    || fail "shipped default awenet.conf must stay NOT-IMPLEMENTED"
# A directory at the client path is not an installed client (bare
# [ -x ] is true for directories): enabled + directory must FAIL as
# not installed, and a directory /usr/bin/openssl must not PASS.
mkdir -p "${AWFIX}/usr/bin/awenetd" "${AWFIX}/usr/bin/openssl"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=awenetd\n' \
    > "${AWFIX}/etc/aweos/awenet.conf"
if out="$(sh "${DIAG}" --root "${AWFIX}")"; then
    fail "directory AWENET client must exit nonzero"
fi
grep -q '^FAIL .*awenet.*not installed' <<<"${out}" \
    || fail "directory AWENET client must FAIL as not installed: ${out}"
if grep -q '^PASS .*openssl' <<<"${out}"; then
    fail "directory /usr/bin/openssl must not PASS as present"
fi
rmdir "${AWFIX}/usr/bin/awenetd" "${AWFIX}/usr/bin/openssl"

# 8. --json stays parseable when the root path contains characters
#    that must be escaped (tab, quote, backslash) or sanitized
#    (newline); tab/quote/backslash round-trip exactly.
weird="${TMP}/ro$(printf '\t')ot\"q\\b"
mkdir -p "${weird}"
json_out="$(sh "${DIAG}" --root "${weird}" --json || true)"
printf '%s' "${json_out}" > "${TMP}/weird.json"
python3 - "${TMP}/weird.json" "${weird}" <<'PYEOF' || fail "--json escaping broken for special-char root"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["root"] == sys.argv[2], (d["root"], sys.argv[2])
PYEOF
nl_root="${TMP}/line1
line2"
mkdir -p "${nl_root}"
json_out="$(sh "${DIAG}" --root "${nl_root}" --json || true)"
printf '%s' "${json_out}" > "${TMP}/nl.json"
python3 - "${TMP}/nl.json" <<'PYEOF' || fail "--json must stay parseable for newline in root path"
import json, sys
d = json.load(open(sys.argv[1]))
assert "\n" not in d["root"]
PYEOF

# 9. Package database is validated via awe-packages-status: the empty
#    fixture DB passes, a corrupt entry FAILs (never a file-count PASS).
out="$(sh "${DIAG}" --root "${FIX}" || true)"
grep -q '^PASS .*package-db.*OK: 0 packages installed' <<<"${out}" \
    || fail "empty package DB must PASS via awe-packages-status: ${out}"
printf 'PKG_NAME=broken\n' > "${FIX}/var/lib/awepkg/broken.meta"
if out="$(sh "${DIAG}" --root "${FIX}")"; then
    fail "corrupt package DB must exit nonzero"
fi
grep -q '^FAIL .*package-db.*CORRUPT' <<<"${out}" \
    || fail "corrupt package DB must report FAIL package-db: ${out}"
rm -f "${FIX}/var/lib/awepkg/broken.meta"

echo "PASS: aweos-diagnostics fails closed, reports 33ID/AWENET not-implemented, 33id.json honest."
