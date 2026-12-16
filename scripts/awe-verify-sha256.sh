#!/bin/sh
# Real SHA-256 verification for AWEOS artifacts (ISO, AOSIN packages, ...).
#
# Usage:
#   awe-verify-sha256 FILE [EXPECTED_HEX]
#   awe-verify-sha256 --write FILE        # write FILE.sha256 sidecar
#
# Without EXPECTED_HEX, the digest is read from the FILE.sha256 sidecar
# ("<hex>  <name>" sha256sum format or bare hex). Verification is
# fail-closed: missing file, missing/malformed digest, missing hashing
# tool, or any mismatch exits nonzero. Structural checks alone are
# never reported as checksum verification.
set -u

mode="verify"; file=""; expected=""
while [ $# -gt 0 ]; do
    case "$1" in
        --write) mode="write"; shift ;;
        -h|--help) echo "Usage: awe-verify-sha256 [--write] FILE [EXPECTED_HEX]"; exit 0 ;;
        -*) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
        *) if [ -z "$file" ]; then file="$1"; elif [ -z "$expected" ]; then expected="$1";
           else echo "ERROR: too many arguments" >&2; exit 2; fi; shift ;;
    esac
done
[ -n "$file" ] || { echo "ERROR: FILE required" >&2; exit 2; }
[ -f "$file" ] && [ -s "$file" ] || { echo "ERROR: file missing or empty: $file" >&2; exit 1; }

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 -r "$1" 2>/dev/null | awk '{print $1}'
    else
        echo "ERROR: neither sha256sum nor openssl available; cannot verify (fail-closed)" >&2
        return 1
    fi
}
actual="$(sha256_of "$file")" || exit 1
case "$actual" in *[!0-9a-f]*|'') echo "ERROR: hashing tool returned malformed digest" >&2; exit 1 ;; esac
[ "${#actual}" -eq 64 ] || { echo "ERROR: hashing tool returned malformed digest" >&2; exit 1; }

if [ "$mode" = "write" ]; then
    printf '%s  %s\n' "$actual" "$(basename "$file")" > "${file}.sha256" \
        || { echo "ERROR: cannot write ${file}.sha256" >&2; exit 1; }
    echo "SHA-256 sidecar written: ${file}.sha256 (${actual})"
    exit 0
fi

if [ -z "$expected" ]; then
    { [ -f "${file}.sha256" ] && [ -s "${file}.sha256" ]; } || { echo "ERROR: no expected digest given and no sidecar ${file}.sha256 (fail-closed)" >&2; exit 1; }
    expected="$(awk '{print $1; exit}' "${file}.sha256")"
fi
expected="$(printf '%s' "$expected" | tr 'A-F' 'a-f')"
case "$expected" in *[!0-9a-f]*|'') echo "ERROR: expected digest is not hex" >&2; exit 1 ;; esac
[ "${#expected}" -eq 64 ] || { echo "ERROR: expected digest must be 64 hex chars" >&2; exit 1; }

if [ "$actual" = "$expected" ]; then
    echo "SHA-256 verified: $file (${actual})"
    exit 0
fi
echo "ERROR: SHA-256 mismatch for $file" >&2
echo "  expected: $expected" >&2
echo "  actual:   $actual" >&2
exit 1
