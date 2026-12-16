#!/bin/bash
set -euo pipefail

BUILD_DIR="${1:-build}"
INITRAMFS_DIR="${BUILD_DIR}/initramfs"
OUTPUT_CPIO="${BUILD_DIR}/aweos-initramfs.cpio.gz"

# Refuse build dirs whose recursive removal could hit unrelated trees,
# and validate tools/inputs BEFORE removing any previous staging tree.
case "${BUILD_DIR}" in
    ''|/|.|..) echo "ERROR: refusing unsafe BUILD_DIR '${BUILD_DIR}'" >&2; exit 1 ;;
esac
# Presence predicates: bare [ -x ] is true for directories and bare
# [ -s ] is true for directories too, so a directory/zero-byte file
# staged where a binary/file belongs must not count. Symlinks are
# followed, so a symlinked real binary/file still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }
BUSYBOX_BIN="$(command -v busybox || true)"
test -n "${BUSYBOX_BIN}" && executable_file "${BUSYBOX_BIN}" || { echo "ERROR: busybox binary not found" >&2; exit 1; }
for tool in cpio gzip ldd; do
    command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: $tool is required to build a verifiable initramfs" >&2; exit 1; }
done

echo "Building AWEOS bootstrap initramfs in ${INITRAMFS_DIR}..."

rm -rf "${INITRAMFS_DIR}"
mkdir -p "${INITRAMFS_DIR}"/{bin,sbin,usr/bin,usr/sbin,dev,proc,sys,run,tmp,etc,mnt/rootfs,mnt/boot}

cp "$BUSYBOX_BIN" "${INITRAMFS_DIR}/bin/busybox"
chmod 0755 "${INITRAMFS_DIR}/bin/busybox"

# Copy the dynamic interpreter and every shared library busybox actually
# needs, as reported by ldd. The previous hardcoded library list silently
# produced an unbootable initramfs (while claiming success) when the host
# busybox needed anything else or a library was missing on the host.
ldd_output="$(ldd "${BUSYBOX_BIN}" 2>&1 || true)"
case "${ldd_output}" in
    *"not a dynamic executable"*|*"statically linked"*) ;;
    *"not found"*)
        echo "ERROR: busybox has unresolved shared libraries; refusing to build a broken initramfs:" >&2
        echo "${ldd_output}" >&2
        exit 1 ;;
    *)
        libs="$(printf '%s\n' "${ldd_output}" | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^\//) print $i }')"
        if [ -z "${libs}" ]; then
            echo "ERROR: could not determine busybox runtime libraries from ldd output; refusing to guess" >&2
            echo "${ldd_output}" >&2
            exit 1
        fi
        while IFS= read -r lib; do
            [ -n "${lib}" ] || continue
            regular_file "${lib}" || { echo "ERROR: busybox runtime library missing or empty: ${lib}" >&2; exit 1; }
            install -D -m 0644 "${lib}" "${INITRAMFS_DIR}${lib}"
        done <<< "${libs}"
        ;;
esac

(
    cd "${INITRAMFS_DIR}"
    for applet in $(./bin/busybox --list); do
        # Applet names become paths; never let one escape bin/.
        case "${applet}" in
            ''|.|..|*/*|*[!A-Za-z0-9._+-]*)
                echo "ERROR: unsafe busybox applet name: '${applet}'" >&2; exit 1 ;;
        esac
        if [ ! -e "bin/$applet" ] && [ ! -e "sbin/$applet" ] && [ ! -e "usr/bin/$applet" ] && [ ! -e "usr/sbin/$applet" ]; then
            ln -s /bin/busybox "bin/$applet"
        fi
    done
)

# Create initramfs /init bootstrap script
cat > "${INITRAMFS_DIR}/init" <<'INITEOF'
#!/bin/sh
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mount -t tmpfs tmpfs /run 2>/dev/null || true
mount -t tmpfs tmpfs /tmp 2>/dev/null || true

# Fallback device nodes
[ -e /dev/console ] || mknod /dev/console c 5 1 2>/dev/null || true
[ -e /dev/null ] || mknod /dev/null c 1 3 2>/dev/null || true
[ -e /dev/ttyS0 ] || mknod /dev/ttyS0 c 4 64 2>/dev/null || true
[ -e /dev/tty ] || mknod /dev/tty c 5 0 2>/dev/null || true

cat << 'LOGO'
    █████╗ ██╗    ██╗███████╗ ██████╗ ███████╗
   ██╔══██╗██║    ██║██╔════╝██╔═══██╗██╔════╝
   ███████║██║ █╗ ██║█████╗  ██║   ██║███████╗
   ██╔══██║██║███╗██║██╔══╝  ██║   ██║╚════██║
   ██║  ██║╚███╔███╔╝███████╗╚██████╔╝███████║
   ╚═╝  ╚═╝ ╚══╝╚══╝ ╚══════╝ ╚═════╝ ╚══════╝

AWEOS Bootstrap Initramfs Initializing...
LOGO

ROOTFS_MOUNTED=0
ROOTFS_LIVE=0
NEW_ROOT="/mnt/rootfs"

echo "Locating AWEOS root filesystem..."
echo "Waiting for block-device discovery (up to 15 seconds)..."
attempt=0
while [ "$ROOTFS_MOUNTED" -eq 0 ] && [ "$attempt" -lt 15 ]; do
    attempt=$((attempt + 1))

    # 1. Check direct ext4 rootfs devices (disk/USB/virtio/NVMe).
    for dev in /dev/vda /dev/vda1 /dev/vda2 /dev/sda /dev/sda1 /dev/sda2 /dev/sdb /dev/sdb1 /dev/sdc /dev/sdc1 /dev/nvme0n1p1 /dev/nvme0n1p2; do
        if [ -b "$dev" ]; then
            echo "Attempting to mount rootfs from $dev..."
            if mount -t ext4 -o rw "$dev" "$NEW_ROOT" 2>/dev/null; then
                if { { [ -f "$NEW_ROOT/sbin/init" ] && [ -s "$NEW_ROOT/sbin/init" ] && [ -x "$NEW_ROOT/sbin/init" ]; } || [ -L "$NEW_ROOT/sbin/init" ]; }; then
                    echo "Found valid AWEOS rootfs on $dev!"
                    ROOTFS_MOUNTED=1
                    break
                fi
                umount "$NEW_ROOT" 2>/dev/null || true
            fi
        fi
    done

    # 2. Search optical/boot media for the rootfs image embedded in the ISO.
    if [ "$ROOTFS_MOUNTED" -eq 0 ]; then
        mkdir -p /mnt/boot
        for dev in /dev/sr0 /dev/sr1 /dev/cdrom /dev/vda /dev/sda /dev/sda1 /dev/sdb /dev/sdb1 /dev/sdc; do
            if [ -b "$dev" ]; then
                umount /mnt/boot 2>/dev/null || true
                if mount -t iso9660 -o ro "$dev" /mnt/boot 2>/dev/null || mount -t vfat -o ro "$dev" /mnt/boot 2>/dev/null || mount -t ext4 -o ro "$dev" /mnt/boot 2>/dev/null; then
                    if { [ -f "/mnt/boot/rootfs.img" ] && [ -s "/mnt/boot/rootfs.img" ]; } || { [ -f "/mnt/boot/boot/rootfs.img" ] && [ -s "/mnt/boot/boot/rootfs.img" ]; }; then
                        IMG="/mnt/boot/rootfs.img"
                        { [ -f "$IMG" ] && [ -s "$IMG" ]; } || IMG="/mnt/boot/boot/rootfs.img"
                        echo "Found rootfs image at $IMG! Mounting read-only loopback..."
                        if mount -t ext4 -o loop,ro "$IMG" "$NEW_ROOT" 2>/dev/null; then
                            if { { [ -f "$NEW_ROOT/sbin/init" ] && [ -s "$NEW_ROOT/sbin/init" ] && [ -x "$NEW_ROOT/sbin/init" ]; } || [ -L "$NEW_ROOT/sbin/init" ]; }; then
                                echo "Successfully mounted loopback rootfs from boot media!"
                                ROOTFS_MOUNTED=1
                                ROOTFS_LIVE=1
                                break
                            fi
                            umount "$NEW_ROOT" 2>/dev/null || true
                        fi
                    fi
                    umount /mnt/boot 2>/dev/null || true
                fi
            fi
        done
    fi

    if [ "$ROOTFS_MOUNTED" -eq 0 ] && [ "$attempt" -lt 15 ]; then
        echo "Rootfs not visible yet; retrying device discovery (${attempt}/15)..."
        sleep 1
    fi
done

if [ "$ROOTFS_MOUNTED" -eq 1 ] && { { [ -f "$NEW_ROOT/sbin/init" ] && [ -s "$NEW_ROOT/sbin/init" ] && [ -x "$NEW_ROOT/sbin/init" ]; } || [ -L "$NEW_ROOT/sbin/init" ]; }; then
    echo "Transitioning to AWEOS persistent root filesystem via switch_root..."
    mount --move /dev "$NEW_ROOT/dev" 2>/dev/null || true
    mount --move /proc "$NEW_ROOT/proc" 2>/dev/null || true
    mount --move /sys "$NEW_ROOT/sys" 2>/dev/null || true
    if [ "$ROOTFS_LIVE" -eq 1 ]; then
        mkdir -p /run/overlay/upper /run/overlay/work /mnt/newroot
        mount -t overlay overlay -o "lowerdir=$NEW_ROOT,upperdir=/run/overlay/upper,workdir=/run/overlay/work" /mnt/newroot 2>/dev/null && NEW_ROOT=/mnt/newroot || true
    fi

    mount --move /run "$NEW_ROOT/run" 2>/dev/null || true
    exec switch_root "$NEW_ROOT" /sbin/init
fi

echo "WARNING: Could not mount persistent rootfs. Falling back to initramfs recovery shell."
cat << 'MARKERS'
AWEOS BOOT RECOVERY: persistent rootfs unavailable
AWEOS RECOVERY SHELL READY
MARKERS

exec cttyhack /bin/sh
INITEOF

chmod 0755 "${INITRAMFS_DIR}/init"
executable_file "${INITRAMFS_DIR}/bin/busybox" || { echo "ERROR: staged busybox is not an executable regular file" >&2; exit 1; }
executable_file "${INITRAMFS_DIR}/init" || { echo "ERROR: staged /init is not an executable regular file" >&2; exit 1; }

# Pack to a temporary file and publish atomically: a failed pack must
# not truncate a previously good initramfs into an empty artifact.
mkdir -p -- "${BUILD_DIR}"
OUTPUT_TMP="$(mktemp "${BUILD_DIR}/.aweos-initramfs.cpio.gz.XXXXXX")"
trap 'rm -f -- "$OUTPUT_TMP"' EXIT
(
    cd "${INITRAMFS_DIR}"
    find . -print0 | cpio --null -o --format=newc | gzip -9
) > "${OUTPUT_TMP}"
regular_file "${OUTPUT_TMP}" || { echo "ERROR: packed initramfs is empty" >&2; exit 1; }
mv -f -- "${OUTPUT_TMP}" "${OUTPUT_CPIO}"
trap - EXIT

echo "Bootstrap initramfs created successfully at ${OUTPUT_CPIO}"
