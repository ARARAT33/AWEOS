#!/usr/bin/env bash
# Finalize the AWEOS rootfs image: stage boot files into the rootfs tree
# and pack it into rootfs.img.
#
# Atomicity contract (fail closed): every input and tool is validated
# BEFORE anything is touched, the image is built into a unique temporary
# file in the build directory, and it is published over rootfs.img with
# a rename only after dd and mke2fs both succeed. A failed finalize
# therefore never destroys a previously good rootfs.img and never leaves
# a partial image looking fresh. (The previous Makefile recipe removed
# rootfs.img first and wrote the new image in place.)
set -euo pipefail

BUILD_DIR="${1:-}"
BZIMAGE="${2:-}"
INITRAMFS="${3:-}"
BOOTLOADER_DIR="${4:-Bootloader/x86_64}"
LIMINE_TOOL="${5:-${LIMINE_TOOL:-}}"
IMG_SIZE_MB="${AWEOS_FINALIZE_ROOTFS_SIZE_MB:-128}"

ROOTFS_DIR="${BUILD_DIR}/rootfs"
ROOTFS_IMG="${BUILD_DIR}/rootfs.img"

die() { echo "ERROR: $*" >&2; exit 1; }

# Presence predicates: bare [ -x ] is true for directories and bare
# [ -s ] is true for directories too, so a directory/zero-byte file
# staged where a binary/file belongs must not count. Symlinks are
# followed, so a symlinked real binary/file still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }

case "${BUILD_DIR}" in
    ''|/|.|..) die "refusing unsafe BUILD_DIR '${BUILD_DIR}'" ;;
esac
case "${IMG_SIZE_MB}" in
    ''|*[!0-9]*|0) die "finalized rootfs image size must be a positive integer (MiB), got '${IMG_SIZE_MB}'" ;;
esac

# Validate everything before modifying the staging tree or the image.
test -d "${ROOTFS_DIR}" || die "rootfs staging tree missing: ${ROOTFS_DIR}"
regular_file "${BZIMAGE}" || die "kernel bzImage missing or empty: ${BZIMAGE}"
regular_file "${INITRAMFS}" || die "initramfs missing or empty: ${INITRAMFS}"
for asset in limine-bios.sys BOOTX64.EFI; do
    regular_file "${BOOTLOADER_DIR}/${asset}" \
        || die "required Limine asset missing or empty: ${BOOTLOADER_DIR}/${asset}"
done
test -n "${LIMINE_TOOL}" \
    || die "limine host utility is required; set LIMINE_TOOL=/path/to/limine or install it in PATH"
LIMINE_RESOLVED="$(readlink -f -- "${LIMINE_TOOL}" 2>/dev/null || true)"
test -n "${LIMINE_RESOLVED}" && executable_file "${LIMINE_RESOLVED}" \
    || die "limine host utility is not an executable file: ${LIMINE_TOOL}"
for tool in dd mke2fs mktemp; do
    command -v "${tool}" >/dev/null 2>&1 || die "${tool} is required to finalize the rootfs image"
done

# Stage boot files under temporary names first, then rename them into
# place, so a copy failure cannot leave a half-updated boot directory.
mkdir -p -- "${ROOTFS_DIR}/boot" "${ROOTFS_DIR}/usr/bin"
stage_tmp_files=()
cleanup_stage() {
    local f
    for f in "${stage_tmp_files[@]:-}"; do
        [ -n "${f}" ] && rm -f -- "${f}"
    done
}
trap cleanup_stage EXIT

stage_pairs=()
stage_file() {
    # stage_file <source> <destination> [mode]
    # Copies to a temporary name only; nothing is published until every
    # staged copy has succeeded (see the publish loop below).
    local src="$1" dest="$2" mode="${3:-}"
    local tmp="${dest}.aweos-tmp.$$"
    stage_tmp_files+=("${tmp}")
    stage_pairs+=("${tmp}"$'\t'"${dest}")
    cp -- "${src}" "${tmp}"
    [ -z "${mode}" ] || chmod "${mode}" "${tmp}"
    regular_file "${tmp}" || die "staged file is empty: ${dest}"
}

stage_file "${BZIMAGE}" "${ROOTFS_DIR}/boot/bzImage"
stage_file "${INITRAMFS}" "${ROOTFS_DIR}/boot/aweos-initramfs.cpio.gz"
stage_file "${BOOTLOADER_DIR}/limine-bios.sys" "${ROOTFS_DIR}/boot/limine-bios.sys"
stage_file "${BOOTLOADER_DIR}/BOOTX64.EFI" "${ROOTFS_DIR}/boot/BOOTX64.EFI"
stage_file "${LIMINE_RESOLVED}" "${ROOTFS_DIR}/usr/bin/limine" 0755
for pair in "${stage_pairs[@]}"; do
    mv -f -- "${pair%%$'\t'*}" "${pair#*$'\t'}"
done
trap - EXIT

# Build the image to a unique temp file in the same directory (same
# filesystem, so the publish rename is atomic) and only replace the
# previous rootfs.img once the new image is complete and non-empty.
ROOTFS_IMG_TMP="$(mktemp "${BUILD_DIR}/.rootfs.img.finalize.XXXXXX")"
trap 'rm -f -- "${ROOTFS_IMG_TMP}"' EXIT
dd if=/dev/zero of="${ROOTFS_IMG_TMP}" bs=1M count="${IMG_SIZE_MB}" status=none
mke2fs -t ext4 -F -d "${ROOTFS_DIR}" "${ROOTFS_IMG_TMP}" >/dev/null
regular_file "${ROOTFS_IMG_TMP}" || die "finalized rootfs image is empty; previous image left untouched"
mv -f -- "${ROOTFS_IMG_TMP}" "${ROOTFS_IMG}"
trap - EXIT

echo "Finalized rootfs image created at ${ROOTFS_IMG} (${IMG_SIZE_MB} MiB)."
