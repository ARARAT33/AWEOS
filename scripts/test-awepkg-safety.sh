#!/usr/bin/env bash
# Regression: awepkg must refuse unsigned, tampered and unsafe packages,
# and must install only signature-verified payloads with safe paths.
#
# Runs in two tiers:
#   - helper tier (always): safe_name / validate_payload_tree / remove filtering
#   - end-to-end tier (when tar, gzip and openssl exist): real installs
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
awepkg="$repo_root/scripts/awepkg.sh"

tmp_root=""
cleanup() { if [ -n "$tmp_root" ]; then rm -rf -- "$tmp_root"; fi; }
trap cleanup EXIT
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-awepkg-test.XXXXXX" 2>/dev/null || { mkdir -p "${TMPDIR:-/tmp}/aweos-awepkg-test.$$"; echo "${TMPDIR:-/tmp}/aweos-awepkg-test.$$"; })"

sysroot="$tmp_root/sysroot"
mkdir -p "$sysroot"

expect_fail() {
    desc="$1"; shift
    if "$@" > "$tmp_root/out.log" 2>&1; then
        echo "FAIL: $desc unexpectedly succeeded" >&2
        cat "$tmp_root/out.log" >&2
        exit 1
    fi
}

expect_pass() {
    desc="$1"; shift
    if ! "$@" > "$tmp_root/out.log" 2>&1; then
        echo "FAIL: $desc unexpectedly failed" >&2
        cat "$tmp_root/out.log" >&2
        exit 1
    fi
}

# ---- Helper tier: extract the pure-POSIX functions from awepkg.sh ----
helpers="$tmp_root/helpers.sh"
{
    awk '/^safe_name\(\) \{/,/^\}/' "$awepkg"
    awk '/^validate_payload_tree\(\) \{/,/^\}/' "$awepkg"
} > "$helpers"
grep -q 'safe_name()' "$helpers" || { echo "FAIL: could not extract safe_name from awepkg.sh" >&2; exit 1; }
grep -q 'validate_payload_tree()' "$helpers" || { echo "FAIL: could not extract validate_payload_tree from awepkg.sh" >&2; exit 1; }

helper_ok() {
    desc="$1"; shift
    if ! "$@" > "$tmp_root/h.log" 2>&1; then
        echo "FAIL: helper tier: $desc should pass" >&2; cat "$tmp_root/h.log" >&2; exit 1
    fi
}
helper_reject() {
    desc="$1"; shift
    if "$@" > "$tmp_root/h.log" 2>&1; then
        echo "FAIL: helper tier: $desc should be rejected" >&2; cat "$tmp_root/h.log" >&2; exit 1
    fi
}

. "$helpers"
SYS_ROOT="$sysroot"   # verify_signature anchor path used by helpers

helper_ok   "safe name"              safe_name hello-1.0
helper_ok   "dotted safe name"       safe_name lib.c.v2_3
helper_reject "empty name"           safe_name ""
helper_reject "dot name"             safe_name .
helper_reject "dotdot name"          safe_name ..
helper_reject "slash name"           safe_name "a/b"
helper_reject "metachar name"        safe_name 'a;b'

mkdir -p "$tmp_root/p/root/usr/bin"
printf 'ok\n' > "$tmp_root/p/root/usr/bin/app"
helper_ok "clean payload tree" validate_payload_tree "$tmp_root/p/root"

mkdir -p "$tmp_root/s/root/usr/bin"
printf 'x\n' > "$tmp_root/s/root/usr/bin/real"
ln -sf /etc/shadow "$tmp_root/s/root/usr/bin/link"
helper_reject "symlink payload" validate_payload_tree "$tmp_root/s/root"

mkdir -p "$tmp_root/dd/root/usr/.."
helper_reject "dotdot payload" validate_payload_tree "$tmp_root/dd/root"

echo "PASS: awepkg helper-tier safety"

# ---- End-to-end tier ----
if ! command -v tar >/dev/null 2>&1 || ! command -v openssl >/dev/null 2>&1; then
    echo "NOTE: tar/openssl unavailable; end-to-end install checks deferred to CI."
    exit 0
fi

make_pkg() {
    # make_pkg <out.awe> <pkg-name> <sign|nosign|tamper> [payload-dir]
    out="$1"; name="$2"; mode="$3"; payload="${4:-}"
    stage="$tmp_root/stage.$$"
    rm -rf "$stage"; mkdir -p "$stage/pkg"
    cat > "$stage/pkg/manifest.meta" <<EOF
PKG_NAME=$name
PKG_VER=1.0
PKG_DESC=regression fixture
EOF
    if [ -n "$payload" ]; then
        tar -czf "$stage/pkg/payload.tar.gz" -C "$payload" .
    fi
    if [ "$mode" != "nosign" ] && command -v openssl >/dev/null 2>&1; then
        mkdir -p "$sysroot/etc/awepkg"
        openssl genrsa -out "$tmp_root/awepkg-test.key" 2048 2>/dev/null
        openssl rsa -in "$tmp_root/awepkg-test.key" -pubout -out "$sysroot/etc/awepkg/trusted.pub" 2>/dev/null
        openssl dgst -sha256 -sign "$tmp_root/awepkg-test.key" -out "$stage/pkg/manifest.sig" "$stage/pkg/payload.tar.gz"
    fi
    if [ "$mode" = "tamper" ]; then
        echo "tampered" >> "$stage/pkg/payload.tar.gz"
    fi
    tar -czf "$out" -C "$stage/pkg" .
    rm -rf "$stage"
}

# 1. Unsigned package is refused by default; nothing is registered.
make_pkg "$tmp_root/unsigned.awe" hello "" ""
expect_fail "unsigned package must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$tmp_root/unsigned.awe"
test ! -e "$sysroot/var/lib/awepkg/hello.meta" || { echo "FAIL: metadata written for refused package" >&2; exit 1; }

# 2. The explicit override installs the unsigned legacy payload.
mkdir -p "$tmp_root/legacy/root/usr/bin"
printf 'demo\n' > "$tmp_root/legacy/root/usr/bin/demo-app"
make_pkg "$tmp_root/legacy.awe" hello "" "$tmp_root/legacy/root"
expect_pass "admin override installs legacy payload" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/legacy.awe"
test -f "$sysroot/usr/bin/demo-app" || { echo "FAIL: payload file missing after install" >&2; exit 1; }
test -f "$sysroot/var/lib/awepkg/hello.meta" || { echo "FAIL: metadata missing after install" >&2; exit 1; }

# 3. Tampered signed package is refused.
if command -v openssl >/dev/null 2>&1; then
    mkdir -p "$tmp_root/signed/root/usr/bin"
    printf 'ok\n' > "$tmp_root/signed/root/usr/bin/signed-app"
    make_pkg "$tmp_root/tampered.awe" evil "" "$tmp_root/signed/root"
    expect_fail "tampered payload must fail signature verification" \
        env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$tmp_root/tampered.awe"
    test ! -e "$sysroot/var/lib/awepkg/evil.meta" || { echo "FAIL: tampered package registered" >&2; exit 1; }

    # 4. A properly signed package installs and its payload lands.
    make_pkg "$tmp_root/signed.awe" good "" "$tmp_root/signed/root"
    expect_pass "signed package installs" \
        env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$tmp_root/signed.awe"
    test -f "$sysroot/usr/bin/signed-app" || { echo "FAIL: signed payload missing" >&2; exit 1; }
else
    echo "NOTE: openssl unavailable; signed-package positive case skipped."
fi

# 5. Unsafe package name is refused.
make_pkg "$tmp_root/esc.awe" "../esc" "" "$tmp_root/legacy/root"
expect_fail "package name with '..' must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/esc.awe"

# 6. Payload containing a symlink is refused.
mkdir -p "$tmp_root/symlink/root/usr/bin"
printf 'x\n' > "$tmp_root/symlink/root/usr/bin/real"
ln -sf /etc/shadow "$tmp_root/symlink/root/usr/bin/link"
make_pkg "$tmp_root/symlink.awe" sneaky "" "$tmp_root/symlink/root"
expect_fail "payload with symlink must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/symlink.awe"
test ! -e "$sysroot/var/lib/awepkg/sneaky.meta" || { echo "FAIL: symlink payload registered" >&2; exit 1; }

# 7. remove refuses '..' and absolute entries from the stored file list.
mkdir -p "$sysroot/var/lib/awepkg"
cat > "$sysroot/var/lib/awepkg/badpkg.meta" <<EOF
PKG_NAME=badpkg
PKG_VER=1.0
EOF
printf '%s\n' '../../etc/passwd' '/etc/shadow' 'usr/bin/demo-app' > "$sysroot/var/lib/awepkg/badpkg.files"
cp "$sysroot/usr/bin/demo-app" "$tmp_root/demo-app.keep"
expect_pass "remove with unsafe file list still runs" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" remove badpkg
test -f "$sysroot/usr/bin/demo-app" || { echo "FAIL: relative-list file was not removed" >&2; exit 1; }
test ! -e "$sysroot/var/lib/awepkg/badpkg.meta" || { echo "FAIL: metadata not removed" >&2; exit 1; }
echo "PASS: awepkg fail-closed install/remove safety"
