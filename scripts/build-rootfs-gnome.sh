#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
BUILD_DIR="${1:-build}"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
ROOTFS_IMG="${BUILD_DIR}/rootfs.img"
IMG_SIZE_MB="${AWEOS_ROOTFS_SIZE_MB:-4096}"
UBUNTU_SUITE="${AWEOS_UBUNTU_SUITE:-noble}"
UBUNTU_MIRROR="${AWEOS_UBUNTU_MIRROR:-http://archive.ubuntu.com/ubuntu}"

# Validate everything BEFORE removing the previous tree or mounting
# anything: debootstrap+apt is the long pole, and discovering a missing
# userland binary only afterwards wastes it and destroys prior staging.
case "${BUILD_DIR}" in
    ''|/|.|..) echo "ERROR: refusing unsafe BUILD_DIR '${BUILD_DIR}'" >&2; exit 1 ;;
esac
# Presence predicates: bare [ -x ] is true for directories and bare
# [ -s ] is true for directories too, so a directory/zero-byte file
# staged where a binary/file belongs must not count. Symlinks are
# followed, so a symlinked real binary/file still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }
case "${IMG_SIZE_MB}" in
    ''|*[!0-9]*|0) echo "ERROR: rootfs image size must be a positive integer (MiB), got '${IMG_SIZE_MB}'" >&2; exit 1 ;;
esac
case "${UBUNTU_SUITE}" in
    ''|*[!a-z0-9-]*|[!a-z]*) echo "ERROR: invalid Ubuntu suite '${UBUNTU_SUITE}'" >&2; exit 1 ;;
esac
case "${UBUNTU_MIRROR}" in
    ''|*[[:space:]]*) echo "ERROR: invalid Ubuntu mirror '${UBUNTU_MIRROR}'" >&2; exit 1 ;;
esac
for tool in debootstrap chroot mke2fs; do
    command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: $tool is required to build the GNOME rootfs" >&2; exit 1; }
done
for binary in aweui aweui-installer aweui-settings aweui-control-center aweui-file-manager aweui-terminal aweui-system-monitor aweui-diagnostics aweui-text-editor aweui-calculator aweui-firstboot-setup aweui-user-app-template; do
    executable_file "${BUILD_DIR}/${binary}" || { echo "ERROR: required userland binary missing or not an executable regular file: ${BUILD_DIR}/${binary}" >&2; exit 1; }
done
for helper in aweos-info.sh aweos-diagnostics.sh awepkg.sh awe-device-identity.sh awe-device-approval.sh awe-firstboot-identity.sh awe-awenet-status.sh awe-packages-status.sh awe-system-status.sh awe-verify-sha256.sh; do
    regular_file "${SCRIPT_DIR}/${helper}" || { echo "ERROR: missing or empty helper ${SCRIPT_DIR}/${helper}" >&2; exit 1; }
done
regular_file "${REPO_ROOT}/33id.json" || { echo "ERROR: missing or empty 33id.json manifest" >&2; exit 1; }

# Install the unmount trap BEFORE the first mount. Previously the trap
# was set after mounting, so a failed mount left host /dev bind-mounted
# into the staging tree -- and a later rm -rf of that tree could then
# delete host device nodes.
cleanup() {
    set +e
    umount -lf "${ROOTFS_DIR}/run" 2>/dev/null
    umount -lf "${ROOTFS_DIR}/sys" 2>/dev/null
    umount -lf "${ROOTFS_DIR}/proc" 2>/dev/null
    umount -lf "${ROOTFS_DIR}/dev/pts" 2>/dev/null
    umount -lf "${ROOTFS_DIR}/dev" 2>/dev/null
}
trap cleanup EXIT

rm -rf "${ROOTFS_DIR}"
mkdir -p "${ROOTFS_DIR}"

debootstrap --arch=amd64 --components=main,restricted,universe,multiverse "${UBUNTU_SUITE}" "${ROOTFS_DIR}" "${UBUNTU_MIRROR}"

cat > "${ROOTFS_DIR}/etc/apt/sources.list" <<EOF
deb ${UBUNTU_MIRROR} ${UBUNTU_SUITE} main restricted universe multiverse
deb ${UBUNTU_MIRROR} ${UBUNTU_SUITE}-updates main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu ${UBUNTU_SUITE}-security main restricted universe multiverse
EOF

cp -L /etc/resolv.conf "${ROOTFS_DIR}/etc/resolv.conf" 2>/dev/null || true
mount --bind /dev "${ROOTFS_DIR}/dev"
mount --bind /dev/pts "${ROOTFS_DIR}/dev/pts" 2>/dev/null || true
mount -t proc proc "${ROOTFS_DIR}/proc"
mount -t sysfs sysfs "${ROOTFS_DIR}/sys"
mount -t tmpfs tmpfs "${ROOTFS_DIR}/run"

cat > "${ROOTFS_DIR}/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod 0755 "${ROOTFS_DIR}/usr/sbin/policy-rc.d"

chroot "${ROOTFS_DIR}" /bin/bash -euxo pipefail <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

apt-get update
apt-get -y full-upgrade
apt-get install -y --no-install-recommends \
    ubuntu-desktop-minimal linux-firmware network-manager \
    openssh-client openssl curl wget ca-certificates sudo bash-completion \
    git nano vim-tiny pciutils usbutils mesa-utils xdg-utils \
    plymouth plymouth-theme-ubuntu-text

systemctl enable gdm3
systemctl set-default graphical.target

useradd -m -s /bin/bash -G adm,audio,cdrom,dialout,floppy,video,plugdev,netdev,sudo,render,input aweos || true
# GDM autologin targets this user; a silently failed useradd must not
# produce an image that claims success but cannot log in.
id aweos >/dev/null
test -d /home/aweos
passwd -l aweos
passwd -l root

install -d -m 0755 /etc/gdm3
cat > /etc/gdm3/custom.conf <<'EOF'
[daemon]
WaylandEnable=true
AutomaticLoginEnable=true
AutomaticLogin=aweos
EOF

cat > /etc/os-release <<'EOF'
NAME="AWEOS"
ID=aweos
ID_LIKE="ubuntu debian"
PRETTY_NAME="AWEOS GNOME"
VERSION="1.0"
VERSION_ID="1.0"
BUILD_ID="x86_64"
HOME_URL="https://github.com/ARARAT33/AWEOS"
UBUNTU_CODENAME=noble
EOF

cat > /etc/aweos-release <<'EOF'
AWEOS 1.0 — Ubuntu GNOME userspace
EOF

install -d -m 0755 /etc/aweos /usr/share/backgrounds
cat > /etc/aweos/config <<'EOF'
DESKTOP=GNOME
DISPLAY_MANAGER=gdm3
SESSION=ubuntu
NETWORK_MANAGER=true
PACKAGE_MANAGER=apt
EOF

cat > /etc/systemd/system/aweos-boot-marker.service <<'EOF'
[Unit]
Description=AWEOS boot verification marker
After=multi-user.target
Before=gdm3.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo "AWEOS GNOME SERVICE STARTED" > /dev/ttyS0 || true'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable aweos-boot-marker.service

# First-boot local device identity: idempotent, local-unapproved, fail-closed.
# openssl is installed explicitly above so generation can actually run.
cat > /etc/systemd/system/aweos-firstboot-identity.service <<'EOF'
[Unit]
Description=AWEOS first-boot local device identity (local-unapproved)
After=local-fs.target
Before=gdm3.service

[Service]
Type=oneshot
ExecStart=/usr/bin/awe-firstboot-identity
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable aweos-firstboot-identity.service

apt-get clean
rm -rf /var/lib/apt/lists/* /var/cache/apt/* /tmp/*
rm -f /usr/sbin/policy-rc.d
CHROOT

RUST_BINS="
aweui
aweui-installer
aweui-settings
aweui-control-center
aweui-file-manager
aweui-terminal
aweui-system-monitor
aweui-diagnostics
aweui-text-editor
aweui-calculator
aweui-firstboot-setup
aweui-user-app-template
"

for binary in ${RUST_BINS}; do
    source="${BUILD_DIR}/${binary}"
    executable_file "${source}" || { echo "ERROR: required userland binary missing or not an executable regular file: ${source}" >&2; exit 1; }
    install -D -m 0755 "${source}" "${ROOTFS_DIR}/usr/bin/${binary}"
done

for helper in aweos-info.sh aweos-diagnostics.sh awepkg.sh awe-device-identity.sh awe-device-approval.sh awe-firstboot-identity.sh awe-awenet-status.sh awe-packages-status.sh awe-system-status.sh awe-verify-sha256.sh; do
    source="${SCRIPT_DIR}/${helper}"
    regular_file "${source}" || { echo "ERROR: missing or empty helper ${source}" >&2; exit 1; }
    install -D -m 0755 "${source}" "${ROOTFS_DIR}/usr/bin/${helper%.sh}"
done

ln -sf /usr/bin/aweos-info "${ROOTFS_DIR}/usr/bin/aweos"
ln -sf /usr/bin/aweos-info "${ROOTFS_DIR}/usr/bin/aweos-status"
# 33ID project manifest (documentation only; local device identity
# via awe-device-identity is local-unapproved, not an auth client).
regular_file "${REPO_ROOT}/33id.json" || { echo "ERROR: missing or empty 33id.json manifest" >&2; exit 1; }
install -D -m 0644 "${REPO_ROOT}/33id.json" "${ROOTFS_DIR}/etc/33id/33id.json"
# First-boot identity state directory: shipped EMPTY with 0700 so the
# per-device key is generated on the device at first boot by
# awe-firstboot-identity, never baked into the image (a shipped key
# would clone one identity onto every device). The rootfs validator
# rejects a non-empty or loose-permission state directory.
install -d -m 0700 "${ROOTFS_DIR}/var/lib/33id/device"
# AWENET integration surface: disabled, no client. A future real client
# flips AWENET_ENABLED/AWENET_CLIENT; until then awe-awenet-status and
# diagnostics honestly report NOT-CONNECTED (nothing is simulated).
install -d -m 0755 "${ROOTFS_DIR}/etc/aweos"
cat > "${ROOTFS_DIR}/etc/aweos/awenet.conf" <<'EOF'
# AWENET is not integrated in AWEOS yet: no client ships in this image.
AWENET_ENABLED=false
AWENET_CLIENT=none
EOF
chmod 0644 "${ROOTFS_DIR}/etc/aweos/awenet.conf"

cat > "${ROOTFS_DIR}/usr/share/applications/awe-terminal.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=AWE Terminal
Comment=AWEOS native terminal
Exec=/usr/bin/aweui-terminal
Icon=utilities-terminal
Categories=System;TerminalEmulator;
Terminal=false
EOF

cat > "${ROOTFS_DIR}/usr/share/applications/awe-settings.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=AWEOS Settings
Comment=AWEOS native settings
Exec=/usr/bin/aweui-settings
Icon=preferences-system
Categories=Settings;System;
Terminal=false
EOF

mkdir -p "${ROOTFS_DIR}/var/lib/awepkg"
cat > "${ROOTFS_DIR}/var/lib/awepkg/base-system.meta" <<'EOF'
PKG_NAME=base-system
PKG_VER=1.0
PKG_DESC=AWEOS GNOME Base System
ARCH=x86_64
EOF

# Unmount the host bind/proc/sys/run mounts BEFORE chown and image
# creation. Previously they stayed mounted (cleanup ran only at EXIT),
# so chown -R walked host /dev and mke2fs -d packed host /proc, /sys
# and /dev contents into the shipped image.
cleanup
trap - EXIT
ROOTFS_DIR_ABS="$(cd -- "${ROOTFS_DIR}" && pwd -P)"
for mnt in dev dev/pts proc sys run; do
    if grep -qs " ${ROOTFS_DIR_ABS}/${mnt} " /proc/mounts; then
        echo "ERROR: ${ROOTFS_DIR}/${mnt} is still mounted; refusing to pack host filesystems into the image" >&2
        exit 1
    fi
done
# The host resolv.conf was only needed for apt in the chroot; do not
# ship the build host's DNS configuration in the image.
rm -f "${ROOTFS_DIR}/etc/resolv.conf"
printf '# Managed at runtime by NetworkManager/systemd-resolved.\n' > "${ROOTFS_DIR}/etc/resolv.conf"
chmod 0644 "${ROOTFS_DIR}/etc/resolv.conf"

test -d "${ROOTFS_DIR}/home/aweos" || { echo "ERROR: /home/aweos missing; autologin user was not created" >&2; exit 1; }
chown -R 0:0 "${ROOTFS_DIR}"
chown -R 1000:1000 "${ROOTFS_DIR}/home/aweos"

ROOTFS_IMG_TMP="$(mktemp "${BUILD_DIR}/.rootfs.img.XXXXXX")"
trap 'rm -f -- "$ROOTFS_IMG_TMP"' EXIT
dd if=/dev/zero of="${ROOTFS_IMG_TMP}" bs=1M count="${IMG_SIZE_MB}" status=none
mke2fs -t ext4 -F -d "${ROOTFS_DIR}" "${ROOTFS_IMG_TMP}" >/dev/null
regular_file "${ROOTFS_IMG_TMP}"
mv -f -- "${ROOTFS_IMG_TMP}" "${ROOTFS_IMG}"
trap - EXIT
echo "AWEOS GNOME rootfs built successfully."
