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
    awk '/^validate_payload_archive\(\) \{/,/^\}/' "$awepkg"
    awk '/^validate_payload_tree\(\) \{/,/^\}/' "$awepkg"
} > "$helpers"
grep -q 'safe_name()' "$helpers" || { echo "FAIL: could not extract safe_name from awepkg.sh" >&2; exit 1; }
grep -q 'validate_payload_archive()' "$helpers" || { echo "FAIL: could not extract validate_payload_archive from awepkg.sh" >&2; exit 1; }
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

if command -v mkfifo >/dev/null 2>&1; then
    mkdir -p "$tmp_root/f/root/usr/bin"
    printf 'x\n' > "$tmp_root/f/root/usr/bin/real"
    mkfifo "$tmp_root/f/root/usr/bin/pipe"
    helper_reject "fifo payload" validate_payload_tree "$tmp_root/f/root"
fi

# A literal '..' directory cannot exist on a real filesystem ('usr/..'
# resolves to the parent), so the '..' guarantee must be tested at the
# archive member-list level, which is where traversal actually enters.
# The fixture needs GNU tar's --transform; skip with a note elsewhere.
if tar --version 2>/dev/null | grep -qi 'gnu'; then
    mkdir -p "$tmp_root/arc/work"
    printf 'evil\n' > "$tmp_root/arc/work/evil.txt"
    tar -czf "$tmp_root/arc/dotdot.tar.gz" -C "$tmp_root/arc/work" \
        --transform 's|^|usr/../../|' evil.txt 2>/dev/null \
        || { echo "FAIL: could not build dotdot fixture archive" >&2; exit 1; }
    tar -tzf "$tmp_root/arc/dotdot.tar.gz" 2>/dev/null | grep -q '\.\.' \
        || { echo "FAIL: dotdot fixture archive was not constructed" >&2; exit 1; }
    helper_reject "dotdot payload archive" validate_payload_archive "$tmp_root/arc/dotdot.tar.gz"

    tar -czf "$tmp_root/arc/abs.tar.gz" -C "$tmp_root/arc/work" \
        --transform 's|^|/etc/|' evil.txt
    helper_reject "absolute-path payload archive" validate_payload_archive "$tmp_root/arc/abs.tar.gz"

    tar -czf "$tmp_root/arc/clean.tar.gz" -C "$tmp_root/arc/work" evil.txt
    helper_ok "clean payload archive" validate_payload_archive "$tmp_root/arc/clean.tar.gz"

    helper_reject "unreadable payload archive" validate_payload_archive "$tmp_root/arc/work/evil.txt"
else
    echo "NOTE: GNU tar unavailable; archive member-list helper checks skipped."
fi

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
    if [ "$mode" != "nosign" ] && [ -f "$stage/pkg/payload.tar.gz" ] && command -v openssl >/dev/null 2>&1; then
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

# 2. The explicit override installs the unsigned legacy layout
# (manifest.meta + root/ tree directly in the package, no payload.tar.gz).
mkdir -p "$tmp_root/legacy/root/usr/bin" "$tmp_root/legacypkg"
printf 'demo\n' > "$tmp_root/legacy/root/usr/bin/demo-app"
cat > "$tmp_root/legacypkg/manifest.meta" <<EOF
PKG_NAME=hello
PKG_VER=1.0
PKG_DESC=legacy fixture
EOF
cp -a "$tmp_root/legacy/root" "$tmp_root/legacypkg/root"
tar -czf "$tmp_root/legacy.awe" -C "$tmp_root/legacypkg" .
expect_pass "admin override installs legacy payload" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/legacy.awe"
test -f "$sysroot/usr/bin/demo-app" || { echo "FAIL: payload file missing after install" >&2; exit 1; }
test -f "$sysroot/var/lib/awepkg/hello.meta" || { echo "FAIL: metadata missing after install" >&2; exit 1; }

# 3. Tampered signed package is refused.
if command -v openssl >/dev/null 2>&1; then
    mkdir -p "$tmp_root/signed/root/usr/bin"
    printf 'ok\n' > "$tmp_root/signed/root/usr/bin/signed-app"
    make_pkg "$tmp_root/tampered.awe" evil tamper "$tmp_root/signed"
    expect_fail "tampered payload must fail signature verification" \
        env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$tmp_root/tampered.awe"
    test ! -e "$sysroot/var/lib/awepkg/evil.meta" || { echo "FAIL: tampered package registered" >&2; exit 1; }

    # 4. A properly signed package installs and its payload lands.
    make_pkg "$tmp_root/signed.awe" good "" "$tmp_root/signed"
    expect_pass "signed package installs" \
        env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$tmp_root/signed.awe"
    test -f "$sysroot/usr/bin/signed-app" || { echo "FAIL: signed payload missing" >&2; exit 1; }
else
    echo "NOTE: openssl unavailable; signed-package positive case skipped."
fi

# 5. Unsafe package name is refused.
make_pkg "$tmp_root/esc.awe" "../esc" "" "$tmp_root/legacy"
expect_fail "package name with '..' must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/esc.awe"

# 6. Payload containing a symlink is refused.
mkdir -p "$tmp_root/symlink/root/usr/bin"
printf 'x\n' > "$tmp_root/symlink/root/usr/bin/real"
ln -sf /etc/shadow "$tmp_root/symlink/root/usr/bin/link"
make_pkg "$tmp_root/symlink.awe" sneaky "" "$tmp_root/symlink"
expect_fail "payload with symlink must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/symlink.awe"
test ! -e "$sysroot/var/lib/awepkg/sneaky.meta" || { echo "FAIL: symlink payload registered" >&2; exit 1; }

# 7. Payload archive with '..' members is refused even in override mode:
# AWEOS_AWEPKG_ALLOW_UNSIGNED skips only the signature check, never path
# safety. Requires GNU tar --transform to build the malicious fixture.
if tar --version 2>/dev/null | grep -qi 'gnu'; then
    mkdir -p "$tmp_root/trav/work" "$tmp_root/trav/pkg"
    printf 'evil\n' > "$tmp_root/trav/work/evil.txt"
    tar -czf "$tmp_root/trav/pkg/payload.tar.gz" -C "$tmp_root/trav/work" \
        --transform 's|^|usr/../../|' evil.txt 2>/dev/null \
        || { echo "FAIL: could not build traversal fixture archive" >&2; exit 1; }
    cat > "$tmp_root/trav/pkg/manifest.meta" <<EOF
PKG_NAME=trav
PKG_VER=1.0
PKG_DESC=traversal fixture
EOF
    tar -czf "$tmp_root/trav.awe" -C "$tmp_root/trav/pkg" .
    expect_fail "payload archive with '..' members must be refused" \
        env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/trav.awe"
    test ! -e "$sysroot/var/lib/awepkg/trav.meta" || { echo "FAIL: traversal payload registered" >&2; exit 1; }
    test ! -e "$tmp_root/evil.txt" || { echo "FAIL: traversal payload escaped the sysroot" >&2; exit 1; }
fi

# 8. remove refuses '..' and absolute entries from the stored file list.
mkdir -p "$sysroot/var/lib/awepkg"
cat > "$sysroot/var/lib/awepkg/badpkg.meta" <<EOF
PKG_NAME=badpkg
PKG_VER=1.0
EOF
printf '%s\n' '../../etc/passwd' '/etc/shadow' 'usr/bin/demo-app' > "$sysroot/var/lib/awepkg/badpkg.files"
cp "$sysroot/usr/bin/demo-app" "$tmp_root/demo-app.keep"
expect_pass "remove with unsafe file list still runs" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" remove badpkg
test ! -e "$sysroot/usr/bin/demo-app" || { echo "FAIL: relative-list file was not removed" >&2; exit 1; }
test ! -e "$sysroot/var/lib/awepkg/badpkg.meta" || { echo "FAIL: metadata not removed" >&2; exit 1; }

# 9. A payload.tar.gz without a root/ tree installs nothing: it must
#    be refused, not registered as a successful install.
mkdir -p "$tmp_root/noroot/usr/bin"
printf 'x\n' > "$tmp_root/noroot/usr/bin/app"
make_pkg "$tmp_root/noroot.awe" noroot "" "$tmp_root/noroot"
expect_fail "payload without root/ tree must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/noroot.awe"
test ! -e "$sysroot/var/lib/awepkg/noroot.meta" || { echo "FAIL: rootless payload registered as installed" >&2; exit 1; }

# 10. An empty root/ tree is likewise refused.
mkdir -p "$tmp_root/emptyroot/root"
make_pkg "$tmp_root/emptyroot.awe" emptyroot "" "$tmp_root/emptyroot"
expect_fail "empty root/ tree must be refused" \
    env AWEOS_AWEPKG_ROOT="$sysroot" AWEOS_AWEPKG_ALLOW_UNSIGNED=1 sh "$awepkg" install "$tmp_root/emptyroot.awe"
test ! -e "$sysroot/var/lib/awepkg/emptyroot.meta" || { echo "FAIL: empty payload registered as installed" >&2; exit 1; }

# 11. Unknown commands and extra arguments are usage errors, not
#     help-with-exit-0 fake success.
expect_fail "unknown command must fail" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" frobnicate
expect_fail "extra install argument must fail" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$tmp_root/noroot.awe" extra
expect_pass "explicit help succeeds" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" help

# 12. remove must not follow a symlinked parent directory out of the
#     sysroot, and a legitimate 'foo..bar' filename is removable.
mkdir -p "$tmp_root/outside" "$sysroot/usr/bin"
printf 'keep\n' > "$tmp_root/outside/keep.txt"
ln -sfn "$tmp_root/outside" "$sysroot/linkdir"
printf 'x\n' > "$sysroot/usr/bin/foo..bar"
cat > "$sysroot/var/lib/awepkg/linkpkg.meta" <<EOF
PKG_NAME=linkpkg
PKG_VER=1.0
EOF
printf '%s\n' 'linkdir/keep.txt' 'usr/bin/foo..bar' > "$sysroot/var/lib/awepkg/linkpkg.files"
expect_pass "remove with symlinked parent entry runs" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" remove linkpkg
test -f "$tmp_root/outside/keep.txt" || { echo "FAIL: remove followed symlink out of sysroot" >&2; exit 1; }
test ! -e "$sysroot/usr/bin/foo..bar" || { echo "FAIL: foo..bar file was not removed" >&2; exit 1; }

# 13. A removal that actually fails (entry is a directory) is
#     reported as failure and keeps metadata for retry.
mkdir -p "$sysroot/usr/bin/adir"
cat > "$sysroot/var/lib/awepkg/dirpkg.meta" <<EOF
PKG_NAME=dirpkg
PKG_VER=1.0
EOF
printf '%s\n' 'usr/bin/adir' > "$sysroot/var/lib/awepkg/dirpkg.files"
expect_fail "remove of a directory entry must fail honestly" \
    env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" remove dirpkg
test -f "$sysroot/var/lib/awepkg/dirpkg.meta" || { echo "FAIL: metadata dropped after failed removal" >&2; exit 1; }

echo "PASS: awepkg fail-closed install/remove safety"
