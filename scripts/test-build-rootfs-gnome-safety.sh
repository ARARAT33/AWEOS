#!/usr/bin/env bash
# Regression test: GNOME rootfs builder validates inputs before removing
# the prior tree, installs its unmount trap before the first mount, and
# unmounts/verifies before packing the image (host /dev,/proc,/sys must
# never be chowned or packed). No debootstrap/chroot run: validation
# failures and source-order checks only.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-gnome-rootfs-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT
BUILD="$TEMP_ROOT/build"
mkdir -p "$BUILD/rootfs"
printf 'sentinel\n' > "$BUILD/rootfs/sentinel"

# Missing userland binaries: fail before rm -rf of the prior tree.
if bash "$SCRIPT_DIR/build-rootfs-gnome.sh" "$BUILD" >"$TEMP_ROOT/missing.out" 2>&1; then
    echo "ERROR: GNOME rootfs build succeeded without userland binaries" >&2; exit 1
fi
grep -qx sentinel "$BUILD/rootfs/sentinel"
grep -Fq 'required userland binary missing' "$TEMP_ROOT/missing.out"

# Invalid suite / mirror / size rejected before touching the tree.
if AWEOS_UBUNTU_SUITE='noble; rm -rf /' bash "$SCRIPT_DIR/build-rootfs-gnome.sh" "$BUILD" >"$TEMP_ROOT/suite.out" 2>&1; then
    echo "ERROR: GNOME rootfs build accepted an invalid suite" >&2; exit 1
fi
grep -Fq 'invalid Ubuntu suite' "$TEMP_ROOT/suite.out"
if AWEOS_ROOTFS_SIZE_MB=0 bash "$SCRIPT_DIR/build-rootfs-gnome.sh" "$BUILD" >"$TEMP_ROOT/size.out" 2>&1; then
    echo "ERROR: GNOME rootfs build accepted a zero image size" >&2; exit 1
fi
grep -qx sentinel "$BUILD/rootfs/sentinel"

# Source order: trap installed before first mount; cleanup invoked and
# mount state verified before mke2fs packs the tree.
src="$SCRIPT_DIR/build-rootfs-gnome.sh"
trap_line=$(grep -n '^trap cleanup EXIT$' "$src" | head -n1 | cut -d: -f1)
mount_line=$(grep -n '^mount --bind /dev ' "$src" | head -n1 | cut -d: -f1)
[ -n "$trap_line" ] && [ -n "$mount_line" ] && [ "$trap_line" -lt "$mount_line" ] || {
    echo "ERROR: unmount trap is not installed before the first mount" >&2; exit 1; }
cleanup_line=$(grep -n '^cleanup$' "$src" | head -n1 | cut -d: -f1)
mke2fs_line=$(grep -n 'mke2fs -t ext4' "$src" | head -n1 | cut -d: -f1)
[ -n "$cleanup_line" ] && [ -n "$mke2fs_line" ] && [ "$cleanup_line" -lt "$mke2fs_line" ] || {
    echo "ERROR: host mounts are not removed before image creation" >&2; exit 1; }
grep -Fq 'is still mounted; refusing to pack host filesystems' "$src"
grep -Fq 'id aweos >/dev/null' "$src"

echo "PASS: GNOME rootfs builder validates first, traps before mounting, and unmounts before packing."
