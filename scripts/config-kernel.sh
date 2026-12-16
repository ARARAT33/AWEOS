#!/bin/bash
set -euo pipefail

KERNEL_SRC="${1:-linux}"
KERNEL_BUILD_DIR="${2:-build/linux-x86_64}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

# Presence predicates: bare [ -x ] is true for directories and bare
# [ -s ] is true for directories too, so a directory/zero-byte file
# staged where a binary/file belongs must not count. Symlinks are
# followed, so a symlinked real binary/file still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }

regular_file "${KERNEL_SRC}/Makefile" || { echo "ERROR: kernel source Makefile not found: ${KERNEL_SRC}/Makefile" >&2; exit 1; }
executable_file "${KERNEL_SRC}/scripts/config" || { echo "ERROR: kernel config tool not executable: ${KERNEL_SRC}/scripts/config" >&2; exit 1; }
mkdir -p "${KERNEL_BUILD_DIR}"

if ! regular_file "${KERNEL_BUILD_DIR}/.config"; then
    echo "Generating the x86_64 base configuration in ${KERNEL_BUILD_DIR}..."
    make -C "${KERNEL_SRC}" O="${KERNEL_BUILD_DIR}" x86_64_defconfig
else
    echo "Reapplying required AWEOS kernel options to existing configuration ${KERNEL_BUILD_DIR}/.config..."
fi

echo "Configuring Linux kernel out-of-tree in ${KERNEL_BUILD_DIR}..."

# Array form: paths containing spaces/globs must not word-split.
CONFIG_TOOL=("${KERNEL_SRC}/scripts/config" --file "${KERNEL_BUILD_DIR}/.config")

# Disable heavy debug info
"${CONFIG_TOOL[@]}" --disable CONFIG_DEBUG_INFO
"${CONFIG_TOOL[@]}" --disable CONFIG_DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT
"${CONFIG_TOOL[@]}" --disable CONFIG_DEBUG_INFO_DWARF4
"${CONFIG_TOOL[@]}" --disable CONFIG_DEBUG_INFO_DWARF5
"${CONFIG_TOOL[@]}" --disable CONFIG_DEBUG_INFO_BTF

# Essential filesystems & devtmpfs
"${CONFIG_TOOL[@]}" --enable CONFIG_CGROUPS
"${CONFIG_TOOL[@]}" --enable CONFIG_CGROUP_SCHED
"${CONFIG_TOOL[@]}" --enable CONFIG_MEMCG
"${CONFIG_TOOL[@]}" --enable CONFIG_NAMESPACES
"${CONFIG_TOOL[@]}" --enable CONFIG_PID_NS
"${CONFIG_TOOL[@]}" --enable CONFIG_USER_NS
"${CONFIG_TOOL[@]}" --enable CONFIG_IPC_NS
"${CONFIG_TOOL[@]}" --enable CONFIG_UTS_NS
"${CONFIG_TOOL[@]}" --enable CONFIG_OVERLAY_FS
"${CONFIG_TOOL[@]}" --enable CONFIG_DEVTMPFS
"${CONFIG_TOOL[@]}" --enable CONFIG_DEVTMPFS_MOUNT
"${CONFIG_TOOL[@]}" --enable CONFIG_TMPFS
"${CONFIG_TOOL[@]}" --enable CONFIG_PROC_FS
"${CONFIG_TOOL[@]}" --enable CONFIG_SYSFS
"${CONFIG_TOOL[@]}" --enable CONFIG_EXT4_FS
"${CONFIG_TOOL[@]}" --enable CONFIG_ISO9660_FS
"${CONFIG_TOOL[@]}" --enable CONFIG_SQUASHFS
"${CONFIG_TOOL[@]}" --enable CONFIG_FAT_FS
"${CONFIG_TOOL[@]}" --enable CONFIG_VFAT_FS
"${CONFIG_TOOL[@]}" --enable CONFIG_NLS_CODEPAGE_437
"${CONFIG_TOOL[@]}" --enable CONFIG_NLS_ISO8859_1

# Block & VirtIO Drivers
"${CONFIG_TOOL[@]}" --enable CONFIG_BLK_DEV_INITRD
"${CONFIG_TOOL[@]}" --enable CONFIG_RD_GZIP
"${CONFIG_TOOL[@]}" --enable CONFIG_VIRTIO_MENU
"${CONFIG_TOOL[@]}" --enable CONFIG_VIRTIO
"${CONFIG_TOOL[@]}" --enable CONFIG_VIRTIO_PCI
"${CONFIG_TOOL[@]}" --enable CONFIG_VIRTIO_BLK
"${CONFIG_TOOL[@]}" --enable CONFIG_VIRTIO_NET
"${CONFIG_TOOL[@]}" --enable CONFIG_VIRTIO_CONSOLE
"${CONFIG_TOOL[@]}" --enable CONFIG_BLK_DEV_LOOP

# Physical Hardware Storage (AHCI, NVMe, SCSI, USB)
"${CONFIG_TOOL[@]}" --enable CONFIG_ATA
"${CONFIG_TOOL[@]}" --enable CONFIG_SATA_AHCI
"${CONFIG_TOOL[@]}" --enable CONFIG_ATA_PIIX
"${CONFIG_TOOL[@]}" --enable CONFIG_BLK_DEV_NVME
"${CONFIG_TOOL[@]}" --enable CONFIG_SCSI
"${CONFIG_TOOL[@]}" --enable CONFIG_BLK_DEV_SD
# The live ISO stores rootfs.img on optical media. The initramfs must have
# the CD-ROM block driver built in; modules are not available at this stage.
"${CONFIG_TOOL[@]}" --enable CONFIG_CDROM
"${CONFIG_TOOL[@]}" --enable CONFIG_BLK_DEV_SR

# USB & Input
"${CONFIG_TOOL[@]}" --enable CONFIG_USB_SUPPORT
"${CONFIG_TOOL[@]}" --enable CONFIG_USB
"${CONFIG_TOOL[@]}" --enable CONFIG_USB_XHCI_HCD
"${CONFIG_TOOL[@]}" --enable CONFIG_USB_EHCI_HCD
"${CONFIG_TOOL[@]}" --enable CONFIG_USB_STORAGE
"${CONFIG_TOOL[@]}" --enable CONFIG_INPUT
"${CONFIG_TOOL[@]}" --enable CONFIG_INPUT_EVDEV
"${CONFIG_TOOL[@]}" --enable CONFIG_INPUT_KEYBOARD
"${CONFIG_TOOL[@]}" --enable CONFIG_KEYBOARD_ATKBD
"${CONFIG_TOOL[@]}" --enable CONFIG_INPUT_MOUSE
"${CONFIG_TOOL[@]}" --enable CONFIG_MOUSE_PS2
"${CONFIG_TOOL[@]}" --enable CONFIG_INPUT_MOUSEDEV
"${CONFIG_TOOL[@]}" --enable CONFIG_HID
"${CONFIG_TOOL[@]}" --enable CONFIG_HID_GENERIC
"${CONFIG_TOOL[@]}" --enable CONFIG_USB_HID

# Console & Terminal PTY
"${CONFIG_TOOL[@]}" --enable CONFIG_TTY
"${CONFIG_TOOL[@]}" --enable CONFIG_VT
"${CONFIG_TOOL[@]}" --enable CONFIG_VT_CONSOLE
"${CONFIG_TOOL[@]}" --enable CONFIG_HW_CONSOLE
"${CONFIG_TOOL[@]}" --enable CONFIG_SERIAL_8250
"${CONFIG_TOOL[@]}" --enable CONFIG_SERIAL_8250_CONSOLE
"${CONFIG_TOOL[@]}" --enable CONFIG_UNIX98_PTYS
"${CONFIG_TOOL[@]}" --enable CONFIG_LEGACY_PTYS

# DRM / Framebuffer / Graphics
"${CONFIG_TOOL[@]}" --enable CONFIG_DRM
"${CONFIG_TOOL[@]}" --enable CONFIG_DRM_VIRTIO_GPU
"${CONFIG_TOOL[@]}" --enable CONFIG_DRM_FBDEV_EMULATION
"${CONFIG_TOOL[@]}" --enable CONFIG_FB
"${CONFIG_TOOL[@]}" --enable CONFIG_FB_VESA
"${CONFIG_TOOL[@]}" --enable CONFIG_FB_EFI
"${CONFIG_TOOL[@]}" --enable CONFIG_FRAMEBUFFER_CONSOLE

# System, PCI, ACPI, UEFI
"${CONFIG_TOOL[@]}" --enable CONFIG_PCI
"${CONFIG_TOOL[@]}" --enable CONFIG_ACPI
"${CONFIG_TOOL[@]}" --enable CONFIG_EFI
"${CONFIG_TOOL[@]}" --enable CONFIG_EFI_STUB

# Networking
"${CONFIG_TOOL[@]}" --enable CONFIG_NET
"${CONFIG_TOOL[@]}" --enable CONFIG_INET
"${CONFIG_TOOL[@]}" --enable CONFIG_NETDEVICES
"${CONFIG_TOOL[@]}" --enable CONFIG_ETHERNET
"${CONFIG_TOOL[@]}" --enable CONFIG_NET_VENDOR_INTEL
"${CONFIG_TOOL[@]}" --enable CONFIG_E1000
"${CONFIG_TOOL[@]}" --enable CONFIG_E1000E
"${CONFIG_TOOL[@]}" --enable CONFIG_NET_VENDOR_REALTEK
"${CONFIG_TOOL[@]}" --enable CONFIG_R8169
"${CONFIG_TOOL[@]}" --enable CONFIG_UNIX
"${CONFIG_TOOL[@]}" --enable CONFIG_PACKET

make -C "${KERNEL_SRC}" O="${KERNEL_BUILD_DIR}" olddefconfig
# Verify the full boot-critical set is built in, not just storage:
# olddefconfig can silently drop/demote options whose dependencies are
# unmet, and no modules are shipped, so =m/unset means the feature is
# absent at runtime despite this script claiming completion.
bash "${SCRIPT_DIR}/verify-kernel-config.sh" "${KERNEL_BUILD_DIR}/.config" \
    CGROUPS NAMESPACES OVERLAY_FS TMPFS PROC_FS SYSFS \
    VIRTIO VIRTIO_PCI VIRTIO_BLK USB USB_STORAGE INPUT_EVDEV \
    TTY VT VT_CONSOLE SERIAL_8250 SERIAL_8250_CONSOLE \
    PCI ACPI EFI EFI_STUB NET INET UNIX PACKET
echo "Kernel configuration complete in ${KERNEL_BUILD_DIR}/.config"
