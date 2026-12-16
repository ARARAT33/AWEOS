#!/usr/bin/env bash
# Fixture tests for awe-system-status: the aggregator must delegate to
# the real subsystem tools, embed only cross-checked JSON, and never
# claim OK while identity is local-unapproved / AWENET not connected.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-sysstatus.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT
agg="$repo_root/scripts/awe-system-status.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { # script root [extra args...] -> sets rc, out
    local script="$1" root="$2"; shift 2
    set +e; out="$(sh "$script" --root "$root" "$@" 2>&1)"; rc=$?; set -e
}

sh -n "$agg" || fail "aggregator has a POSIX sh syntax error"

# Usage errors fail closed with exit 2.
set +e; out="$(sh "$agg" --bogus 2>&1)"; rc=$?; set -e
[ "$rc" -eq 2 ] || fail "unknown-arg exit $rc != 2"

# Bare root: packages NO-DATABASE, diagnostics FAIL (no boot artifacts),
# identity ABSENT, AWENET NOT-CONNECTED -> overall FAIL, never OK.
mkdir -p "$tmp_root/bare"
run "$agg" "$tmp_root/bare"
[ "$rc" -eq 1 ] || fail "bare exit $rc != 1: $out"
case "$out" in *"packages:    NO-DATABASE"*) ;; *) fail "bare packages line: $out" ;; esac
case "$out" in *"diagnostics: FAIL"*) ;; *) fail "bare diagnostics line: $out" ;; esac
case "$out" in *"identity:    ABSENT"*) ;; *) fail "bare identity line: $out" ;; esac
case "$out" in *"awenet:      NOT-CONNECTED"*) ;; *) fail "bare awenet line: $out" ;; esac
case "$out" in *"Overall: FAIL"*) ;; *) fail "bare overall: $out" ;; esac
case "$out" in *"Overall: OK"*) fail "bare root must never report OK" ;; *) ;; esac

run "$agg" "$tmp_root/bare" --json
[ "$rc" -eq 1 ] || fail "bare --json exit $rc != 1"
if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$out" > "$tmp_root/bare.json"
    python3 - "$tmp_root/bare.json" <<'PY' || fail "bare --json content wrong"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "awe-system-status" and d["status"] == "FAIL"
s = d["surfaces"]
assert s["packages"]["tool"] == "awe-packages-status"
assert s["packages"]["status"] == "NO-DATABASE" and s["packages"]["count"] is None
assert s["diagnostics"]["tool"] == "aweos-diagnostics"
assert s["diagnostics"]["result"] == "FAIL" and s["diagnostics"]["summary"]["fail"] > 0
assert s["identity"]["status"] == "ABSENT"
assert s["awenet"]["status"] == "NOT-CONNECTED"
PY
fi

# Provisioned fixture root: real package DB, boot artifacts present,
# real local identity (via awe-device-identity init), AWENET disabled.
# Everything checkable passes, yet overall must stay INCOMPLETE (exit
# 3): identity is local-unapproved and AWENET is not connected.
root="$tmp_root/provisioned"
mkdir -p "$root"/{etc/aweos,boot,var/lib/awepkg,proc,sys,dev,run}
printf 'PRETTY_NAME="AWEOS"\nID=aweos\n' > "$root/etc/os-release"
printf 'kernel_path: boot():/boot/bzImage\nmodule_path: boot():/boot/aweos-initramfs.cpio.gz\n' \
    > "$root/boot/limine.conf"
printf 'kernel-bytes' > "$root/boot/bzImage"
printf 'initramfs-bytes' > "$root/boot/aweos-initramfs.cpio.gz"
printf 'PKG_NAME=base-system\nPKG_VER=0.1.0\nPKG_DESC=AWEOS Base Userspace\nARCH=x86_64\n' \
    > "$root/var/lib/awepkg/base-system.meta"
printf 'AWENET_ENABLED=false\nAWENET_CLIENT=none\n' > "$root/etc/aweos/awenet.conf"
if command -v openssl >/dev/null 2>&1; then
    sh "$repo_root/scripts/awe-device-identity.sh" init --root "$root" >/dev/null \
        || fail "fixture identity init failed"
    want_identity="LOCAL-UNAPPROVED-VERIFIED"
else
    want_identity="ABSENT"
fi
run "$agg" "$root"
[ "$rc" -eq 3 ] || fail "provisioned exit $rc != 3 (INCOMPLETE): $out"
case "$out" in *"packages:    OK (1 package(s)"*) ;; *) fail "provisioned packages: $out" ;; esac
case "$out" in *"diagnostics: NO-FAILING-CHECKS"*) ;; *) fail "provisioned diagnostics: $out" ;; esac
case "$out" in *"identity:    $want_identity"*) ;; *) fail "provisioned identity: $out" ;; esac
case "$out" in *"awenet:      NOT-CONNECTED"*) ;; *) fail "provisioned awenet: $out" ;; esac
case "$out" in *"Overall: INCOMPLETE"*) ;; *) fail "provisioned overall: $out" ;; esac
case "$out" in *"Overall: OK"*) fail "local-unapproved + not-connected must never aggregate to OK" ;; *) ;; esac

run "$agg" "$root" --json
[ "$rc" -eq 3 ] || fail "provisioned --json exit $rc != 3"
if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$out" > "$tmp_root/provisioned.json"
    WANT_IDENTITY="$want_identity" python3 - "$tmp_root/provisioned.json" <<'PY' || fail "provisioned --json content wrong"
import json, os, sys
d = json.load(open(sys.argv[1]))
assert d["status"] == "INCOMPLETE", d["status"]
s = d["surfaces"]
assert s["packages"]["status"] == "OK" and s["packages"]["count"] == 1
assert s["packages"]["packages"][0]["name"] == "base-system"
assert s["diagnostics"]["result"] == "NO-FAILING-CHECKS"
assert s["diagnostics"]["summary"]["fail"] == 0
assert s["identity"]["status"] == os.environ["WANT_IDENTITY"]
if s["identity"]["status"] == "LOCAL-UNAPPROVED-VERIFIED":
    assert "NOT authentication" in s["identity"]["detail"]
    assert "33id:ed25519:" in s["identity"]["detail"]
assert s["awenet"]["status"] == "NOT-CONNECTED"
PY
fi

# Corrupt package database: hard FAIL, corrupt state embedded as-is.
printf 'PKG_NAME=broken\n' > "$root/var/lib/awepkg/broken.meta"
run "$agg" "$root" --json
[ "$rc" -eq 1 ] || fail "corrupt-db exit $rc != 1: $out"
case "$out" in *'"status":"FAIL"'*'"status":"CORRUPT"'*) ;; *) fail "corrupt-db json: $out" ;; esac
rm "$root/var/lib/awepkg/broken.meta"

# AWENET misconfiguration (enabled, no client): hard FAIL.
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=none\n' > "$root/etc/aweos/awenet.conf"
run "$agg" "$root"
[ "$rc" -eq 1 ] || fail "awenet-misconfigured exit $rc != 1: $out"
case "$out" in *"awenet:      MISCONFIGURED"*"Overall: FAIL"*) ;; *) fail "awenet-misconfigured output: $out" ;; esac
printf 'AWENET_ENABLED=false\nAWENET_CLIENT=none\n' > "$root/etc/aweos/awenet.conf"

# Half-present identity (record without key, or key without record):
# hard FAIL, never ABSENT/UNVERIFIED.
half="$tmp_root/half-identity"
mkdir -p "$half/var/lib/33id/device"
printf '{"identityId":"33id:ed25519:fake","status":"local-unapproved"}\n' \
    > "$half/var/lib/33id/device/device-identity.json"
run "$agg" "$half"
[ "$rc" -eq 1 ] || fail "half-identity exit $rc != 1: $out"
case "$out" in *"identity:    FAILED"*) ;; *) fail "half-identity output: $out" ;; esac

# Missing helpers: surfaces UNAVAILABLE/ABSENT, overall INCOMPLETE —
# an aggregator with nothing to delegate to must not invent state.
lonely="$tmp_root/lonely"; mkdir -p "$lonely" "$tmp_root/empty-root"
cp "$agg" "$lonely/awe-system-status.sh"
run "$lonely/awe-system-status.sh" "$tmp_root/empty-root"
[ "$rc" -eq 3 ] || fail "missing-helpers exit $rc != 3: $out"
case "$out" in *"packages:    UNAVAILABLE"*"diagnostics: UNAVAILABLE"*"awenet:      UNAVAILABLE"*"Overall: INCOMPLETE"*) ;; *) fail "missing-helpers output: $out" ;; esac

# Lying helper: packages helper prints an OK JSON but exits 4. The
# contradiction must be caught and its JSON must not be embedded.
stub="$tmp_root/stub"; mkdir -p "$stub"
cp "$agg" "$stub/awe-system-status.sh"
cat > "$stub/awe-packages-status.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"awe-packages-status","root":"/","status":"OK","database":"/var/lib/awepkg","count":99,"packages":[],"problems":[]}'
exit 4
EOF
cat > "$stub/aweos-diagnostics.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"aweos-diagnostics","root":"/","result":"NO-FAILING-CHECKS","summary":{"pass":1,"warn":0,"fail":0,"notImplemented":0},"checks":[]}'
exit 0
EOF
cat > "$stub/awe-awenet-status.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"awe-awenet-status","status":"NOT-CONNECTED","enabled":false,"client":"none","clientInstalled":false,"connectivityProven":false,"detail":"stub"}'
exit 3
EOF
run "$stub/awe-system-status.sh" "$tmp_root/empty-root" --json
[ "$rc" -eq 1 ] || fail "lying-helper exit $rc != 1: $out"
case "$out" in *'"packages":{"status":"FAILED"'*) ;; *) fail "lying-helper packages not FAILED: $out" ;; esac
case "$out" in *'"count":99'*) fail "lying-helper JSON was embedded as authoritative" ;; *) ;; esac

# Lying AWENET helper: claims connectivityProven / mismatched status.
cat > "$stub/awe-awenet-status.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"awe-awenet-status","status":"CONNECTED-UNVERIFIED","enabled":true,"client":"x","clientInstalled":true,"connectivityProven":true,"detail":"trust me"}'
exit 0
EOF
run "$stub/awe-system-status.sh" "$tmp_root/empty-root" --json
[ "$rc" -eq 1 ] || fail "lying-awenet exit $rc != 1: $out"
case "$out" in *'"awenet":{"status":"FAILED"'*) ;; *) fail "lying-awenet not FAILED: $out" ;; esac
case "$out" in *'"connectivityProven":true'*) fail "lying-awenet JSON embedded" ;; *) ;; esac

# Nested-field lying helper: top-level status CORRUPT but a later
# nested "status":"OK" (and count) must not override it; exit 0 then
# contradicts CORRUPT, so packages must be FAILED, JSON not embedded.
cat > "$stub/awe-packages-status.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"awe-packages-status","root":"/","status":"CORRUPT","database":"/var/lib/awepkg","count":0,"packages":[],"problems":[],"x":{"status":"OK","count":99}}'
exit 0
EOF
cat > "$stub/awe-awenet-status.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"awe-awenet-status","status":"NOT-CONNECTED","enabled":false,"client":"none","clientInstalled":false,"connectivityProven":false,"detail":"stub"}'
exit 3
EOF
run "$stub/awe-system-status.sh" "$tmp_root/empty-root" --json
[ "$rc" -eq 1 ] || fail "nested-status exit $rc != 1: $out"
case "$out" in *'"packages":{"status":"FAILED"'*) ;; *) fail "nested-status packages not FAILED: $out" ;; esac
case "$out" in *'"count":99'*) fail "nested-status JSON embedded" ;; *) ;; esac

# Multi-line helper output: valid JSON plus a second line is not the
# one-line contract and must not be trusted/embedded.
cat > "$stub/awe-packages-status.sh" <<'EOF'
#!/bin/sh
echo '{"tool":"awe-packages-status","root":"/","status":"OK","database":"/var/lib/awepkg","count":7,"packages":[],"problems":[]}'
echo 'trailing noise'
exit 0
EOF
run "$stub/awe-system-status.sh" "$tmp_root/empty-root" --json
[ "$rc" -eq 1 ] || fail "multi-line exit $rc != 1: $out"
case "$out" in *'"packages":{"status":"FAILED"'*) ;; *) fail "multi-line packages not FAILED: $out" ;; esac
case "$out" in *'"count":7'*) fail "multi-line JSON embedded" ;; *) ;; esac

echo "PASS: awe-system-status aggregator (delegation, fail-closed, honest INCOMPLETE)"
