#!/usr/bin/env bash
# Regression test: disk image assembly validates inputs/tools before
# touching an existing image, publishes atomically, and sizes the image
# for the 1 MiB partition offset plus a non-MiB-aligned rootfs.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-disk-image-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT
BUILD="$TEMP_ROOT/build"
BIN="$TEMP_ROOT/bin"
mkdir -p "$BUILD" "$BIN"

# Non-MiB-aligned rootfs with a recognizable tail byte.
dd if=/dev/zero of="$BUILD/rootfs.img" bs=1 count=1048577 status=none
printf 'Z' | dd of="$BUILD/rootfs.img" bs=1 seek=1048576 conv=notrunc status=none
printf 'previous good image\n' > "$BUILD/AWEOS-x86_64-disk.img"

cat > "$BIN/sfdisk" <<'EOF'
#!/bin/sh
cat >/dev/null
[ -n "${SFDISK_FAIL:-}" ] && exit 1
exit 0
EOF
cat > "$BIN/limine" <<'EOF'
#!/bin/sh
[ -n "${LIMINE_FAIL:-}" ] && exit 1
[ "$1" = "bios-install" ] && [ -s "$2" ]
EOF
chmod +x "$BIN/sfdisk" "$BIN/limine"

run() { PATH="$BIN:$PATH" LIMINE_TOOL="$BIN/limine" bash "$SCRIPT_DIR/build-disk-image.sh" "$BUILD"; }

# Failing limine must preserve the previous image and leave no temp file.
if LIMINE_FAIL=1 run >"$TEMP_ROOT/fail.out" 2>&1; then
    echo "ERROR: build-disk-image accepted a failing limine" >&2; exit 1
fi
grep -qx 'previous good image' "$BUILD/AWEOS-x86_64-disk.img"
if compgen -G "$BUILD/.AWEOS-x86_64-disk.img.*" >/dev/null; then
    echo "ERROR: failed build left a temporary disk image behind" >&2; exit 1
fi

# Non-executable/missing limine must fail before touching the image.
if PATH="$BIN:$PATH" LIMINE_TOOL="$TEMP_ROOT/no-such-limine" \
    bash "$SCRIPT_DIR/build-disk-image.sh" "$BUILD" >"$TEMP_ROOT/nolimine.out" 2>&1; then
    echo "ERROR: build-disk-image accepted a missing limine tool" >&2; exit 1
fi
grep -qx 'previous good image' "$BUILD/AWEOS-x86_64-disk.img"

# Empty rootfs must fail closed.
: > "$BUILD/rootfs.img"
if run >"$TEMP_ROOT/empty.out" 2>&1; then
    echo "ERROR: build-disk-image accepted an empty rootfs" >&2; exit 1
fi
grep -qx 'previous good image' "$BUILD/AWEOS-x86_64-disk.img"

# Success: image holds offset + full rootfs (tail byte intact at
# 1 MiB offset + 1048576) plus slack, and is published in place.
dd if=/dev/zero of="$BUILD/rootfs.img" bs=1 count=1048577 status=none
printf 'Z' | dd of="$BUILD/rootfs.img" bs=1 seek=1048576 conv=notrunc status=none
run >/dev/null
size=$(stat -c%s "$BUILD/AWEOS-x86_64-disk.img")
[ "$size" -ge $((1048576 + 1048577)) ] || { echo "ERROR: disk image too small: $size" >&2; exit 1; }
tail_byte=$(dd if="$BUILD/AWEOS-x86_64-disk.img" bs=1 skip=$((1048576 + 1048576)) count=1 status=none)
[ "$tail_byte" = "Z" ] || { echo "ERROR: rootfs tail byte missing/truncated in disk image" >&2; exit 1; }

echo "PASS: disk image build validates first, publishes atomically, preserves prior image on failure, and fits a non-aligned rootfs."
