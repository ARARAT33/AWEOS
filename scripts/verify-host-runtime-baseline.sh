#!/usr/bin/env bash
# AWEOS copies host-linked runtime libraries into its rootfs. Reject a build
# host whose installed runtime requires an ISA newer than baseline x86-64.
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

# Only installed package records count: removed amd64v3 packages may remain
# in dpkg's status file and must not cause a false positive.
if awk '
    BEGIN { RS = ""; FS = "\n" }
    {
        installed = 0
        variant = 0
        for (i = 1; i <= NF; i++) {
            if ($i == "Status: install ok installed") installed = 1
            if ($i ~ /^Architecture-Variant: amd64v[234]$/) variant = 1
        }
        if (installed && variant) found = 1
    }
    END { exit found ? 0 : 1 }
' "$STATUS_FILE"; then
    echo "ERROR: host contains installed amd64v2/v3/v4 packages; build AWEOS rootfs with an x86-64-baseline host (Ubuntu 24.04 CI)." >&2
    exit 1
fi

for elf in "$HOST_LOADER" "$HOST_LIBC"; do
    [ -r "$elf" ] || {
        echo "ERROR: required host runtime ELF is missing: $elf" >&2
        exit 1
    }
    notes=""
    if ! notes="$(LC_ALL=C "$READELF" -n "$elf" 2>&1)"; then
        printf '%s\n' "$notes" >&2
        echo "ERROR: readelf could not inspect host runtime ELF: $elf" >&2
        exit 1
    fi
    if grep -Eiq 'x86 ISA needed:.*x86-64-v[234]' <<< "$notes"; then
        echo "ERROR: host runtime ELF requires an x86-64 ISA level above baseline: $elf" >&2
        printf '%s\n' "$notes" | grep -Ei 'x86 ISA needed:' >&2 || true
        exit 1
    fi
done

echo "PASS: host dynamic loader and libc are compatible with baseline x86-64."
