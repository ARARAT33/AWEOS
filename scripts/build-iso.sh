#!/usr/bin/env bash
set -euo pipefail

BUILD_DIR="${1:-build}"
case "${BUILD_DIR}" in
    /*) ;;
    *) BUILD_DIR="${PWD}/${BUILD_DIR}" ;;
esac

ISO_OUTPUT="${BUILD_DIR}/AWEOS-x86_64.iso"
LIMINE_ASSET_DIR="${AWEOS_LIMINE_ASSET_DIR:-Bootloader/x86_64}"
LIMINE_CONFIG="${AWEOS_LIMINE_CONFIG:-Bootloader/x86_64/limine.conf}"
LIMINE_TOOL="${LIMINE_TOOL:-${LIMINE_ASSET_DIR}/limine}"

# Presence predicates: bare [ -x ] is true for directories and bare
# [ -s ] is true for directories too, so a directory/zero-byte file
# staged where a binary/file belongs must not count. Symlinks are
# followed, so a symlinked real binary/file still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }
if ! executable_file "${LIMINE_TOOL}"; then
    LIMINE_TOOL="$(command -v limine || true)"
fi

echo "Assembling AWEOS x86_64 hybrid ISO..."

executable_file "${LIMINE_TOOL}" || {
    echo "ERROR: limine host utility is required to create a bootable hybrid ISO" >&2
    exit 1
}
regular_file "${LIMINE_CONFIG}" || {
    echo "ERROR: Limine configuration is missing or empty: ${LIMINE_CONFIG}" >&2
    exit 1
}
for asset in limine-bios.sys limine-bios-cd.bin limine-uefi-cd.bin BOOTX64.EFI; do
    regular_file "${LIMINE_ASSET_DIR}/${asset}" || {
        echo "ERROR: required Limine asset missing or empty: ${LIMINE_ASSET_DIR}/${asset}" >&2
        exit 1
    }
done
regular_file "${BUILD_DIR}/linux-x86_64/arch/x86/boot/bzImage" || {
    echo "ERROR: bzImage missing" >&2
    exit 1
}
regular_file "${BUILD_DIR}/aweos-initramfs.cpio.gz" || {
    echo "ERROR: initramfs missing" >&2
    exit 1
}
regular_file "${BUILD_DIR}/rootfs.img" || {
    echo "ERROR: rootfs.img missing" >&2
    exit 1
}

# Use a unique workspace owned by this invocation. Never remove a predictable
# build/iso path, which may contain unrelated user data.
mkdir -p -- "${BUILD_DIR}"
TEMP_ROOT="$(mktemp -d "${BUILD_DIR}/.aweos-iso-work.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT
ISO_DIR="${TEMP_ROOT}/iso"
ISO_OUTPUT_TMP="${TEMP_ROOT}/AWEOS-x86_64.iso"
mkdir -p -- "${ISO_DIR}/boot" "${ISO_DIR}/EFI/BOOT"

cp "${BUILD_DIR}/linux-x86_64/arch/x86/boot/bzImage" "${ISO_DIR}/boot/bzImage"
cp "${BUILD_DIR}/aweos-initramfs.cpio.gz" "${ISO_DIR}/boot/aweos-initramfs.cpio.gz"
cp "${BUILD_DIR}/rootfs.img" "${ISO_DIR}/boot/rootfs.img"
cp "${LIMINE_ASSET_DIR}/limine-bios.sys" "${ISO_DIR}/boot/limine-bios.sys"
cp "${LIMINE_ASSET_DIR}/limine-bios-cd.bin" "${ISO_DIR}/limine-bios-cd.bin"
cp "${LIMINE_ASSET_DIR}/limine-uefi-cd.bin" "${ISO_DIR}/limine-uefi-cd.bin"
cp "${LIMINE_ASSET_DIR}/BOOTX64.EFI" "${ISO_DIR}/EFI/BOOT/BOOTX64.EFI"
cp "${LIMINE_CONFIG}" "${ISO_DIR}/limine.conf"

for boot_file in \
    "${ISO_DIR}/boot/limine-bios.sys" \
    "${ISO_DIR}/limine-bios-cd.bin" \
    "${ISO_DIR}/limine-uefi-cd.bin" \
    "${ISO_DIR}/EFI/BOOT/BOOTX64.EFI" \
    "${ISO_DIR}/limine.conf"; do
    regular_file "${boot_file}" || {
        echo "ERROR: required Limine boot file missing or empty: ${boot_file}" >&2
        exit 1
    }
done

# xorrisofs requires the literal --efi-boot-image token as the argument to
# -efi-boot-part. A single-dash -efi-boot-image is treated as a disk path and
# causes libisofs "Cannot open data file for appended partition".
# Build to a temporary image and publish only after xorriso and Limine succeed.
(
    cd "${ISO_DIR}"
    xorriso -as mkisofs \
        -R -r -J \
        -b limine-bios-cd.bin \
        -no-emul-boot -boot-load-size 4 -boot-info-table \
        -hfsplus -apm-block-size 2048 \
        --efi-boot limine-uefi-cd.bin \
        -efi-boot-part --efi-boot-image \
        --protective-msdos-label \
        . -o "${ISO_OUTPUT_TMP}"
)

"${LIMINE_TOOL}" bios-install "${ISO_OUTPUT_TMP}"
regular_file "${ISO_OUTPUT_TMP}"
mv -f -- "${ISO_OUTPUT_TMP}" "${ISO_OUTPUT}"
VERIFY_SHA256="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/awe-verify-sha256.sh"
sh "${VERIFY_SHA256}" --write "${ISO_OUTPUT}"
sh "${VERIFY_SHA256}" "${ISO_OUTPUT}"
echo "Bootable AWEOS BIOS/UEFI hybrid ISO created at ${ISO_OUTPUT}"
