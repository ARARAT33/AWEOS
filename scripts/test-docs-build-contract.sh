#!/bin/bash
# Docs/build-contract consistency regression.
# Fails closed when README.md documents build behavior that does not exist
# in the actual Makefile or scripts/build-rootfs.sh.
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
README="${ROOT}/README.md"
MAKEFILE="${ROOT}/Makefile"
ROOTFS_SH="${ROOT}/scripts/build-rootfs.sh"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

[ -r "${README}" ] || fail "README.md not readable at ${README}"
[ -r "${MAKEFILE}" ] || fail "Makefile not readable at ${MAKEFILE}"
[ -r "${ROOTFS_SH}" ] || fail "scripts/build-rootfs.sh not readable at ${ROOTFS_SH}"

# Download receipts are transport metadata, never valid repository source.
for checked_file in "${README}" "${MAKEFILE}" "${ROOT}/docs/AI-DEVELOPMENT-LOG.md"; do
    [ -f "${checked_file}" ] || continue
    if grep -q '^successfully downloaded text file (SHA: ' "${checked_file}"; then
        fail "download receipt metadata found in source file: ${checked_file}"
    fi
done

# 1. Every build target referenced in README must exist in the Makefile.
# Make permits several aliases on one rule, for example:
#   verify-linux verify-linux-readonly:
# Parse every explicit target on the left-hand side instead of assuming
# exactly one target name per rule. Ignore special dot-targets and patterns.
make_targets="$(awk '
    /^[[:space:]]*#/ { next }
    /^[A-Za-z0-9_.%\/-]+([[:space:]]+[A-Za-z0-9_.%\/-]+)*:/ {
        lhs = $0
        sub(/:.*/, "", lhs)
        count = split(lhs, names, /[[:space:]]+/)
        for (i = 1; i <= count; i++) {
            if (names[i] != "" && names[i] !~ /^\./ && names[i] !~ /%/) {
                print names[i]
            }
        }
    }
' "${MAKEFILE}" | sort -u)"

missing=""
for target in $(grep -oE 'make [A-Za-z][A-Za-z0-9_-]*' "${README}" | awk '{print $2}' | sort -u); do
    if ! grep -Fxq -- "${target}" <<< "${make_targets}"; then
        missing="${missing} ${target}"
    fi
done
[ -z "${missing}" ] || fail "README documents make targets missing from the Makefile:${missing}"

# 2. The `make test` documentation must not claim QEMU runs. QEMU boot tests are
#    the separate `make test-qemu` target; `make test` runs read-only, shell and
#    Rust checks only.
if grep -E '`make test`[^`]*QEMU' "${README}" >/dev/null; then
    fail "README claims 'make test' runs QEMU tests; they are 'make test-qemu' only"
fi
grep -q '`make test-qemu`' "${README}" || fail "README no longer documents the real QEMU target 'make test-qemu'"

# 3. README must state the actual rootfs image default from build-rootfs.sh.
default_mb="$(sed -n 's/^IMG_SIZE_MB="${2:-\([0-9]\+\)}"$/\1/p' "${ROOTFS_SH}" | head -n 1)"
[ -n "${default_mb}" ] || fail "could not parse IMG_SIZE_MB default from scripts/build-rootfs.sh"
if ! grep -q "${default_mb} MiB" "${README}"; then
    fail "README does not document the real ${default_mb} MiB rootfs default"
fi
if grep -q 'AWEOS_ROOTFS_SIZE_MB' "${README}"; then
    fail "README documents the nonexistent AWEOS_ROOTFS_SIZE_MB override"
fi

echo "PASS: README build contract matches the Makefile and build-rootfs.sh."
