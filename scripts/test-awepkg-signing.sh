#!/usr/bin/env bash
# Regression: awepkg keygen/sign produce a verifiable keypair and
# signature, refuse overwrite and missing inputs, and a package signed
# with the generated key installs against the provisioned trust anchor.
# Part of the AWEOS package-signing flow (docs/AOSIN-PACKAGE-SIGNING.md).
#
# NOTE: awepkg.sh is invoked as `sh "$awepkg"` everywhere. The file is not
# guaranteed to carry the executable bit in a fresh checkout (the QEMU
# runner has the same property and is invoked through Bash per the
# Makefile), so a direct "$awepkg" call would fail with "Permission
# denied" in CI.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
awepkg="$repo_root/scripts/awepkg.sh"

if ! command -v openssl >/dev/null 2>&1; then
    echo "SKIP: awepkg signing regression requires openssl (not available here)"
    exit 0
fi

tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-awepkg-signing.XXXXXX" 2>/dev/null || { mkdir -p "${TMPDIR:-/tmp}/aweos-awepkg-signing.$$"; echo "${TMPDIR:-/tmp}/aweos-awepkg-signing.$$"; })"
cleanup() { [ -n "$tmp_root" ] && rm -rf -- "$tmp_root"; }
trap cleanup EXIT

expect_fail() { desc="$1"; shift; if "$@" > "$tmp_root/out.log" 2>&1; then echo "FAIL: $desc unexpectedly succeeded" >&2; cat "$tmp_root/out.log" >&2; exit 1; fi; }
expect_pass() { desc="$1"; shift; if ! "$@" > "$tmp_root/out.log" 2>&1; then echo "FAIL: $desc unexpectedly failed" >&2; cat "$tmp_root/out.log" >&2; exit 1; fi; }

# ---- Tier 1: keygen ----
keys="$tmp_root/keys"
expect_pass "keygen creates a keypair" sh "$awepkg" keygen "$keys"
test -s "$keys/awepkg-signing-private.pem" || { echo "FAIL: private key missing" >&2; exit 1; }
test -s "$keys/awepkg-signing-public.pem" || { echo "FAIL: public key missing" >&2; exit 1; }
if command -v stat >/dev/null 2>&1; then
    mode="$(stat -c %a "$keys/awepkg-signing-private.pem" 2>/dev/null)"
    [ "$mode" = "600" ] || { echo "FAIL: private key must be mode 0600 (got: $mode)" >&2; exit 1; }
fi
openssl pkey -pubin -in "$keys/awepkg-signing-public.pem" -noout || { echo "FAIL: public key is not a valid public key" >&2; exit 1; }
expect_fail "keygen refuses to overwrite" sh "$awepkg" keygen "$keys"
expect_fail "keygen with no argument fails" sh "$awepkg" keygen

# ---- Tier 2: sign + verify round-trip ----
payload="$tmp_root/payload.tar.gz"
mkdir -p "$tmp_root/p/root/usr/bin"
printf '#!/bin/sh\necho hi\n' > "$tmp_root/p/root/usr/bin/app"
(cd "$tmp_root/p" && tar -czf "$payload" root) || { echo "FAIL: could not build payload fixture" >&2; exit 1; }
sig="$tmp_root/manifest.sig"
expect_pass "sign produces a signature" sh "$awepkg" sign "$payload" "$keys/awepkg-signing-private.pem" "$sig"
test -s "$sig" || { echo "FAIL: signature missing" >&2; exit 1; }
expect_pass "signature verifies against public key" openssl dgst -sha256 -verify "$keys/awepkg-signing-public.pem" -signature "$sig" "$payload"
expect_fail "sign with missing key fails" sh "$awepkg" sign "$payload" "$tmp_root/no-such-key.pem" "$tmp_root/x.sig"
expect_fail "sign with missing payload fails" sh "$awepkg" sign "$tmp_root/no-such.tar.gz" "$keys/awepkg-signing-private.pem" "$tmp_root/x.sig"

# ---- Tier 3 (tar + gzip): signed package installs; tampered refused ----
if command -v gzip >/dev/null 2>&1 && tar -tzf "$payload" >/dev/null 2>&1; then
    meta="$tmp_root/manifest.meta"
    printf 'PKG_NAME=hello\nPKG_VER=1.0\nPKG_DESC=Signing roundtrip fixture\nARCH=x86_64\n' > "$meta"
    pkg="$tmp_root/hello-1.0.awe"
    (cd "$tmp_root" && tar -czf "$pkg" manifest.meta payload.tar.gz manifest.sig) || { echo "FAIL: could not pack .awe fixture" >&2; exit 1; }
    sysroot="$tmp_root/sysroot"
    mkdir -p "$sysroot/etc/awepkg"
    cp "$keys/awepkg-signing-public.pem" "$sysroot/etc/awepkg/trusted.pub"
    expect_pass "signed package installs" env AWEOS_AWEPKG_ROOT="$sysroot" sh "$awepkg" install "$pkg"
    test -f "$sysroot/usr/bin/app" || { echo "FAIL: payload file missing after install" >&2; exit 1; }
    test -f "$sysroot/var/lib/awepkg/hello.meta" || { echo "FAIL: metadata missing after install" >&2; exit 1; }

    # Tampered payload with the ORIGINAL signature must be refused.
    mkdir -p "$tmp_root/t/root/usr/bin" "$tmp_root/tam"
    printf 'evil\n' > "$tmp_root/t/root/usr/bin/app"
    (cd "$tmp_root/t" && tar -czf "$tmp_root/tam/payload.tar.gz" root) || { echo "FAIL: tamper fixture" >&2; exit 1; }
    cp "$meta" "$tmp_root/tam/manifest.meta"
    cp "$sig" "$tmp_root/tam/manifest.sig"
    tampered="$tmp_root/tampered.awe"
    (cd "$tmp_root/tam" && tar -czf "$tampered" manifest.meta payload.tar.gz manifest.sig) || { echo "FAIL: tamper pack" >&2; exit 1; }
    sysroot2="$tmp_root/sysroot2"
    mkdir -p "$sysroot2/etc/awepkg"
    cp "$keys/awepkg-signing-public.pem" "$sysroot2/etc/awepkg/trusted.pub"
    expect_fail "tampered payload refused" env AWEOS_AWEPKG_ROOT="$sysroot2" sh "$awepkg" install "$tampered"
    test ! -e "$sysroot2/var/lib/awepkg/hello.meta" || { echo "FAIL: tampered package wrote metadata" >&2; exit 1; }

    # ---- Tier 4: multiple trust anchors and rotation ----
    keys2="$tmp_root/keys2"
    expect_pass "second keygen creates another keypair" sh "$awepkg" keygen "$keys2"
    sig2="$tmp_root/manifest2.sig"
    expect_pass "sign with the second key" sh "$awepkg" sign "$payload" "$keys2/awepkg-signing-private.pem" "$sig2"
    # Stage the second package in its own directory so the .awe archive
    # contains exactly the member names "awepkg install" requires
    # (manifest.meta, payload.tar.gz, manifest.sig). Packing arbitrary
    # member names here would make install die on "missing manifest.meta"
    # and the unprovisioned-key case would be refused for the wrong reason.
    stage2="$tmp_root/pkg2-stage"
    mkdir -p "$stage2"
    printf 'PKG_NAME=hello2\nPKG_VER=1.0\nPKG_DESC=Second anchor fixture\nARCH=x86_64\n' > "$stage2/manifest.meta"
    cp "$payload" "$stage2/payload.tar.gz"
    cp "$sig2" "$stage2/manifest.sig"
    pkg2="$tmp_root/hello2-1.0.awe"
    (cd "$stage2" && tar -czf "$pkg2" manifest.meta payload.tar.gz manifest.sig) || { echo "FAIL: could not pack second .awe fixture" >&2; exit 1; }

    sysroot3="$tmp_root/sysroot3"
    mkdir -p "$sysroot3/etc/awepkg"
    cp "$keys/awepkg-signing-public.pem" "$sysroot3/etc/awepkg/trusted.pub"
    expect_fail "package signed by an unprovisioned key is refused" env AWEOS_AWEPKG_ROOT="$sysroot3" sh "$awepkg" install "$pkg2"
    test ! -e "$sysroot3/var/lib/awepkg/hello2.meta" || { echo "FAIL: unprovisioned-key package wrote metadata" >&2; exit 1; }

    # Provision the second key under trusted.d; the same package installs.
    mkdir -p "$sysroot3/etc/awepkg/trusted.d"
    cp "$keys2/awepkg-signing-public.pem" "$sysroot3/etc/awepkg/trusted.d/10-second.pub"
    expect_pass "package installs against a trusted.d anchor" env AWEOS_AWEPKG_ROOT="$sysroot3" sh "$awepkg" install "$pkg2"
    test -f "$sysroot3/var/lib/awepkg/hello2.meta" || { echo "FAIL: trusted.d install did not write metadata" >&2; exit 1; }

    # Removing the anchor revokes trust (rotation/revocation semantics).
    rm -f "$sysroot3/etc/awepkg/trusted.d/10-second.pub"
    expect_fail "removed trusted.d anchor revokes trust" env AWEOS_AWEPKG_ROOT="$sysroot3" sh "$awepkg" install "$pkg2"

    # A garbage extra anchor must not break verification against the
    # valid primary anchor (it only fails its own attempt).
    sysroot4="$tmp_root/sysroot4"
    mkdir -p "$sysroot4/etc/awepkg/trusted.d"
    cp "$keys/awepkg-signing-public.pem" "$sysroot4/etc/awepkg/trusted.pub"
    printf 'not-a-key\n' > "$sysroot4/etc/awepkg/trusted.d/00-garbage.pub"
    expect_pass "garbage extra anchor does not break the primary anchor" env AWEOS_AWEPKG_ROOT="$sysroot4" sh "$awepkg" install "$pkg"
fi

echo "PASS: awepkg keygen/sign round-trip and fail-closed signing checks."
