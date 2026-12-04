#!/usr/bin/env bash
# Reject build hosts whose installed runtime requires instructions above the
# original x86-64 baseline. AWEOS copies host ELF dependencies into its rootfs.
set -euo pipefail

STATUS_FILE="${AWEOS_DPKG_STATUS_FILE:-/var/lib/dpkg/status}"
READELF="${AWEOS_READELF:-readelf}"
HOST_LOADER="${AWEOS_HOST_LOADER:-/lib64/ld-linux-x86-64.so.2}"
HOST_LIBC="${AWEOS_HOST_LIBC:-/lib/x86_64-linux-gnu/libc.so.6}"

for tool in awk grep; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "ERROR: required host-runtime verification tool is missing: $tool" >&2
        exit 2
    }
done
command -v "$READELF" >/dev/null 2>&1 || {
    echo "ERROR: readelf is required to inspect the host runtime." >&2
    exit 2
}
[ -s "$STATUS_FILE" ] || {
    echo "ERROR: dpkg status database is missing or empty: $STATUS_FILE" >&2
    exit 2
}

# Ubuntu 26.04 GitHub runners install amd64v3 variants by default. These
# libraries can contain AVX/AVX2 code even when AWEOS Rust flags target v1.
if awk '
    BEGIN { RS = ""; FS = "\n" }
    {
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^Architecture-Variant: amd64v[234]$/) found = 1
        }
    }
    END { exit found ? 0 : 1 }
' "$STATUS_FILE"; then
    echo "ERROR: host contains amd64v2/v3/v4 packages; AWEOS rootfs must be built with an x86-64-baseline runtime (pin ubuntu-24.04)." >&2
    exit 1
fi

for elf in "$HOST_LOADER" "$HOST_LIBC"; do
    [ -r "$elf" ] || {
        echo "ERROR: required host runtime ELF is missing: $elf" >&2
        exit 1
    }
    notes=""
    if ! notes="$(LC_ALL=C "$READELF" -n "$elf" 2>&1)"; then
        printf '%s\\n' "$notes" >&2
        echo "ERROR: readelf could not inspect host runtime ELF: $elf" >&2
        exit 1
    fi
    if grep -Eiq 'x86 ISA needed:.*x86-64-v[234]' <<< "$notes"; then
        echo "ERROR: host runtime ELF requires an x86-64 ISA level above baseline: $elf" >&2
        printf '%s\n' "$notes" | grep -Ei 'x86 ISA needed:' >&2 || true
        exit 1
    fi
done

echo "PASS: host dynamic loader and libc are compatible with the x86-64 baseline."
