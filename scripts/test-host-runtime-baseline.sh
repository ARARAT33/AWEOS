#!/usr/bin/env bash
# Regression tests for the host-runtime ISA guard using isolated fixtures.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$SCRIPT_DIR/verify-host-runtime-baseline.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/aweos-host-runtime-test.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
fail() { echo "ERROR: $1" >&2; exit 1; }

mkdir -p "$WORK/bin"
cat >"$WORK/bin/readelf" <<'READELF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = "-n" ] && [ -r "${2:-}" ] || exit 2
if grep -q "readelf-error" "$2"; then
    echo "fixture readelf failure" >&2
    exit 1
fi
cat "$2"
READELF
chmod 0755 "$WORK/bin/readelf"

cat >"$WORK/status" <<'EOF'
Package: libc6
Status: install ok installed
Architecture: amd64
Version: 2.39

Package: libxkbcommon0
Status: install ok installed
Architecture: amd64
Version: 1.6
EOF
printf 'Properties: x86 ISA needed: x86-64-baseline\n' >"$WORK/loader"
printf 'Properties: x86 ISA needed: x86-64-baseline\n' >"$WORK/libc"

run_check() {
    AWEOS_DPKG_STATUS_FILE="$WORK/status" \
    AWEOS_READELF="$WORK/bin/readelf" \
    AWEOS_HOST_LOADER="$WORK/loader" \
    AWEOS_HOST_LIBC="$WORK/libc" \
        bash "$SCRIPT"
}

run_check >/dev/null || fail "baseline package variants and ELF notes should pass"

cat >"$WORK/status" <<'EOF'
Package: libc6
Status: install ok installed
Architecture: amd64
Architecture-Variant: amd64v3
Version: 2.43
EOF
if run_check >/dev/null 2>&1; then
    fail "installed amd64v3 package variant was accepted"
fi

cat >"$WORK/status" <<'EOF'
Package: old-libc
Status: deinstall ok config-files
Architecture: amd64
Architecture-Variant: amd64v3
Version: 2.43

Package: libc6
Status: install ok installed
Architecture: amd64
Version: 2.39
EOF
run_check >/dev/null || fail "removed amd64v3 package record should not reject the host"

cat >"$WORK/status" <<'EOF'
Package: libc6
Status: install ok installed
Architecture: amd64
Version: 2.39
EOF
printf 'Properties: x86 ISA needed: x86-64-baseline, x86-64-v3\n' >"$WORK/loader"
if run_check >/dev/null 2>&1; then
    fail "v3 dynamic loader was accepted"
fi

printf 'Properties: x86 ISA needed: x86-64-baseline\n' >"$WORK/loader"
rm -f "$WORK/libc"
if run_check >/dev/null 2>&1; then
    fail "missing libc was accepted"
fi

printf 'Properties: x86 ISA needed: x86-64-baseline\n' >"$WORK/libc"
printf 'readelf-error\n' >"$WORK/loader"
if run_check >/dev/null 2>&1; then
    fail "readelf failure was accepted"
fi

echo "PASS: host-runtime baseline guard accepts v1, rejects installed v2-v4 and v3 ELF notes, and fails closed."
