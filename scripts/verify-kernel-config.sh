#!/bin/bash
set -euo pipefail
CONFIG_FILE="${1:-build/linux-x86_64/.config}"
shift || true
# Additional required built-in symbols may be passed by the caller
# (config-kernel.sh passes the full boot-critical set). No kernel
# modules are installed into the rootfs, so =m means unavailable.
fail() { echo "ERROR: $*" >&2; exit 1; }
{ [ -f "$CONFIG_FILE" ] && [ -s "$CONFIG_FILE" ]; } || fail "kernel configuration file is missing or empty: $CONFIG_FILE"
for symbol in "$@"; do
    case "${symbol}" in
        ''|*[!A-Z0-9_]*) fail "invalid kernel config symbol name: '${symbol}'" ;;
    esac
done
require_builtin() {
    local symbol="$1"
    local actual count
    case "${symbol}" in
        ''|*[!A-Z0-9_]*) fail "invalid kernel config symbol name: '${symbol}'" ;;
    esac
    count="$(grep -cE "^(CONFIG_${symbol}=|# CONFIG_${symbol} is not set$)" "$CONFIG_FILE" || true)"
    if [ "${count}" -gt 1 ]; then
        fail "CONFIG_${symbol} appears ${count} times in $CONFIG_FILE; ambiguous configuration"
    fi
    if grep -qx "CONFIG_${symbol}=y" "$CONFIG_FILE"; then return 0; fi
    actual="$(grep -E "^(CONFIG_${symbol}=|# CONFIG_${symbol} is not set$)" "$CONFIG_FILE" || true)"
    [ -n "$actual" ] || actual="unset"
    fail "CONFIG_${symbol} must be built into the kernel (=y), found: $actual"
}
for symbol in BLK_DEV_INITRD DEVTMPFS DEVTMPFS_MOUNT EXT4_FS ISO9660_FS BLK_DEV_LOOP SCSI CDROM BLK_DEV_SR BLK_DEV_SD ATA SATA_AHCI "$@"; do
    require_builtin "$symbol"
done
echo "AWEOS kernel boot-storage configuration verified: $CONFIG_FILE"
