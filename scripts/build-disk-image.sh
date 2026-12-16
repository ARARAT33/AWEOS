#!/bin/bash
set -euo pipefail

BUILD_DIR="${1:-build}"
DISK_IMG="${BUILD_DIR}/AWEOS-x86_64-disk.img"
ROOTFS_IMG="${BUILD_DIR}/rootfs.img"
LIMINE_TOOL="${LIMINE_TOOL:-$(command -v limine || true)}"

# Presence predicates: bare [ -x ] is true for directories and bare
# [ -s ] is true for directories too, so a directory/zero-byte file
# staged where a binary/file belongs must not count. Symlinks are
# followed, so a symlinked real binary/file still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }

# Validate every input and tool BEFORE touching any existing artifact:
# a failed rebuild must never destroy a previously good image or leave
# a partial one that later size-only checks would accept.
regular_file "${ROOTFS_IMG}" || { echo "ERROR: ${ROOTFS_IMG} not found or empty" >&2; exit 1; }
test -n "${LIMINE_TOOL}" && executable_file "${LIMINE_TOOL}" || { echo "ERROR: limine host utility is required (executable) to make the disk image BIOS-bootable" >&2; exit 1; }
command -v sfdisk >/dev/null 2>&1 || { echo "ERROR: sfdisk is required to partition the disk image" >&2; exit 1; }
command -v dd >/dev/null 2>&1 || { echo "ERROR: dd is required to assemble the disk image" >&2; exit 1; }

ROOTFS_SIZE_BYTES=$(stat -c%s "${ROOTFS_IMG}")
case "${ROOTFS_SIZE_BYTES}" in
    ''|*[!0-9]*) echo "ERROR: could not determine size of ${ROOTFS_IMG}" >&2; exit 1 ;;
esac
# The partition starts at 1 MiB (sector 2048); size the image for
# 1 MiB + the whole rootfs rounded UP to whole MiB, plus the previous
# 64 MiB of growth slack. Floor rounding alone could undersize the
# partition relative to a non-MiB-aligned rootfs.
PARTITION_OFFSET_BYTES=$((1024 * 1024))
TOTAL_SIZE_MB=$(( (PARTITION_OFFSET_BYTES + ROOTFS_SIZE_BYTES + 1024 * 1024 - 1) / 1024 / 1024 + 64 ))

# Build into a unique temporary file in the same directory and publish
# with an atomic rename only after every step succeeds.
mkdir -p -- "${BUILD_DIR}"
DISK_IMG_TMP="$(mktemp "${BUILD_DIR}/.AWEOS-x86_64-disk.img.XXXXXX")"
trap 'rm -f -- "$DISK_IMG_TMP"' EXIT

dd if=/dev/zero of="${DISK_IMG_TMP}" bs=1M count="${TOTAL_SIZE_MB}" status=none

# One MBR partition starts at 1 MiB and contains the already-built ext4 root filesystem.
echo '2048,,L,*' | sfdisk "${DISK_IMG_TMP}" >/dev/null
dd if="${ROOTFS_IMG}" of="${DISK_IMG_TMP}" bs=512 seek=2048 conv=notrunc status=none

"${LIMINE_TOOL}" bios-install "${DISK_IMG_TMP}"

DISK_SIZE_BYTES=$(stat -c%s "${DISK_IMG_TMP}")
if [ "${DISK_SIZE_BYTES}" -lt $((PARTITION_OFFSET_BYTES + ROOTFS_SIZE_BYTES)) ]; then
    echo "ERROR: disk image (${DISK_SIZE_BYTES} bytes) is too small for the 1 MiB partition offset plus rootfs (${ROOTFS_SIZE_BYTES} bytes)" >&2
    exit 1
fi
regular_file "${DISK_IMG_TMP}"
mv -f -- "${DISK_IMG_TMP}" "${DISK_IMG}"
trap - EXIT
echo "Bootable AWEOS BIOS disk image created at ${DISK_IMG}"
