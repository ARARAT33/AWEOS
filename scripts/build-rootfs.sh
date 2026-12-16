#!/bin/bash
set -euo pipefail

if [ "${AWEOS_DESKTOP:-ayui}" = "gnome" ]; then
    exec bash "$(dirname "$0")/build-rootfs-gnome.sh" "$@"
fi

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
BUILD_DIR="${1:-build}"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
ROOTFS_IMG="${BUILD_DIR}/rootfs.img"
IMG_SIZE_MB="${2:-512}"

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
# Validate inputs/tools BEFORE removing the previous rootfs tree, so a
# misconfigured rebuild cannot destroy the last good staging tree.
command -v mke2fs >/dev/null 2>&1 || { echo "ERROR: mke2fs is required to build the rootfs image" >&2; exit 1; }
command -v ldd >/dev/null 2>&1 || { echo "ERROR: ldd is required to copy runtime libraries verifiably" >&2; exit 1; }
test -n "$(command -v busybox || true)" || { echo "ERROR: busybox binary not found" >&2; exit 1; }
for binary in aweui aweui-installer aweui-settings aweui-control-center aweui-file-manager aweui-terminal aweui-system-monitor aweui-diagnostics aweui-text-editor aweui-calculator aweui-firstboot-setup aweui-user-app-template; do
    executable_file "${BUILD_DIR}/${binary}" || { echo "ERROR: required userland binary missing or not an executable regular file: ${BUILD_DIR}/${binary}" >&2; exit 1; }
done
for helper in aweos-info.sh aweos-diagnostics.sh awepkg.sh awe-device-identity.sh awe-device-approval.sh awe-firstboot-identity.sh awe-awenet-status.sh awe-packages-status.sh awe-system-status.sh awe-verify-sha256.sh; do
    regular_file "${SCRIPT_DIR}/${helper}" || { echo "ERROR: missing or empty helper ${SCRIPT_DIR}/${helper}" >&2; exit 1; }
done
regular_file "${REPO_ROOT}/33id.json" || { echo "ERROR: missing or empty 33id.json manifest" >&2; exit 1; }

echo "Building AWEOS root filesystem in ${ROOTFS_DIR}..."

rm -rf "${ROOTFS_DIR}"
mkdir -p "${ROOTFS_DIR}"/{bin,sbin,usr/bin,usr/sbin,usr/lib,usr/share/applications,usr/share/backgrounds,etc,dev,proc,sys,run,tmp,var/log,var/cache,var/lib/awepkg,var/tmp,home/aweos,root,opt,mnt,media,srv,boot,etc/aweos,etc/aweui}
mkdir -p "${ROOTFS_DIR}/run/user/0"
chmod 0700 "${ROOTFS_DIR}/run/user/0"

BUSYBOX_BIN="$(command -v busybox || true)"
test -n "${BUSYBOX_BIN}" || { echo "ERROR: busybox binary not found" >&2; exit 1; }
cp -L "${BUSYBOX_BIN}" "${ROOTFS_DIR}/bin/busybox"
chmod 0755 "${ROOTFS_DIR}/bin/busybox"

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

copy_runtime_deps() {
    local binary="$1" ldd_output libs lib
    # Fail closed: without ldd, or with unresolved libraries, the image
    # would ship binaries that cannot start while claiming success.
    command -v ldd >/dev/null 2>&1 || { echo "ERROR: ldd is required to copy runtime libraries for ${binary}" >&2; return 1; }
    ldd_output="$(ldd "${binary}" 2>&1 || true)"
    case "${ldd_output}" in
        *"not a dynamic executable"*|*"statically linked"*) return 0 ;;
        *"not found"*)
            echo "ERROR: ${binary} has unresolved shared libraries; refusing to ship a broken rootfs:" >&2
            echo "${ldd_output}" >&2
            return 1 ;;
    esac
    libs="$(printf '%s\n' "${ldd_output}" | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^\//) print $i }')"
    if [ -z "${libs}" ]; then
        echo "ERROR: could not determine runtime libraries for ${binary} from ldd output; refusing to guess" >&2
        echo "${ldd_output}" >&2
        return 1
    fi
    while IFS= read -r lib; do
        [ -n "${lib}" ] || continue
        regular_file "${lib}" || { echo "ERROR: runtime library for ${binary} is missing or empty: ${lib}" >&2; return 1; }
        install -D -m 0644 "${lib}" "${ROOTFS_DIR}${lib}" || return 1
    done <<< "${libs}"
}

for binary in ${RUST_BINS}; do
    source="${BUILD_DIR}/${binary}"
    executable_file "${source}" || { echo "ERROR: required userland binary missing or not an executable regular file: ${source}" >&2; exit 1; }
    install -D -m 0755 "${source}" "${ROOTFS_DIR}/usr/bin/${binary}"
    copy_runtime_deps "${source}"
done

(
    cd "${ROOTFS_DIR}"
    for applet in $(./bin/busybox --list); do
        case "${applet}" in
            ''|.|..|*/*|*[!A-Za-z0-9._+-]*)
                echo "ERROR: unsafe busybox applet name: '${applet}'" >&2; exit 1 ;;
        esac
        target="bin/${applet}"
        [ -e "${target}" ] || ln -s /bin/busybox "${target}"
    done
)

chmod 1777 "${ROOTFS_DIR}/tmp" "${ROOTFS_DIR}/var/tmp"

cat > "${ROOTFS_DIR}/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/sh
aweos:x:1000:1000:AWEOS User:/home/aweos:/bin/sh
EOF
cat > "${ROOTFS_DIR}/etc/group" <<'EOF'
root:x:0:
aweos:x:1000:
tty:x:5:
wheel:x:10:
EOF
cat > "${ROOTFS_DIR}/etc/shadow" <<'EOF'
root:*:19700:0:99999:7:::
aweos:*:19700:0:99999:7:::
EOF
chmod 0600 "${ROOTFS_DIR}/etc/shadow"

cat > "${ROOTFS_DIR}/etc/shells" <<'EOF'
/bin/sh
/bin/ash
EOF
cat > "${ROOTFS_DIR}/etc/hostname" <<'EOF'
aweos
EOF
cat > "${ROOTFS_DIR}/etc/hosts" <<'EOF'
127.0.0.1 localhost aweos
::1 localhost aweos
EOF
cat > "${ROOTFS_DIR}/etc/os-release" <<'EOF'
NAME="AWEOS"
ID=aweos
PRETTY_NAME="AWEOS"
VERSION="0.1.0"
VERSION_ID="0.1.0"
BUILD_ID="x86_64"
HOME_URL="https://github.com/ARARAT33/AWEOS"
ARCH=x86_64
EOF
cat > "${ROOTFS_DIR}/etc/aweos-release" <<'EOF'
AWEOS 0.1.0 (x86_64)
EOF
cat > "${ROOTFS_DIR}/etc/aweos/config" <<'EOF'
AUTOLOGIN=true
DEFAULT_USER=root
HOSTNAME=aweos
NETWORK_AUTO=true
EOF

cat > "${ROOTFS_DIR}/etc/aweui/config.toml" <<'EOF'
[desktop]
wallpaper = "/usr/share/backgrounds/aweos-default.png"
theme = "AWEUI-Dark"
icon_theme = "AWEUI-Icons"
font = "Sans"
font_size = 10
accent_color = "#3b82f6"

[input]
repeat_rate = 25
repeat_delay = 200
tap_to_click = true
pointer_speed = 1.0

[wm]
default_mode = "floating"
gap_size = 6
border_width = 2
active_border_color = "#3b82f6"
inactive_border_color = "#334155"
workspace_count = 4

[panel]
position = "top"
height = 32
auto_hide = false
widgets = ["launcher", "workspaces", "window_title", "cpu_ram", "clock", "control_center_toggle"]
EOF

cat > "${ROOTFS_DIR}/etc/profile" <<'EOF'
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
export TERM=xterm
export HOME="${HOME:-/root}"
export USER="${USER:-root}"
if [ "${USER}" = "root" ]; then
    export PS1='root@aweos:\w# '
else
    export PS1='aweos@aweos:\w$ '
fi
EOF
cp "${ROOTFS_DIR}/etc/profile" "${ROOTFS_DIR}/root/.profile"
cp "${ROOTFS_DIR}/etc/profile" "${ROOTFS_DIR}/home/aweos/.profile"

make_desktop() {
    local file="$1" name="$2" exec="$3" comment="$4" categories="$5"
    cat > "${ROOTFS_DIR}/usr/share/applications/${file}" <<EOF
[Desktop Entry]
Type=Application
Name=${name}
Exec=${exec}
Comment=${comment}
Categories=${categories}
Terminal=false
EOF
}
make_desktop aweui-terminal.desktop "AWE Terminal" aweui-terminal "System terminal" "System;TerminalEmulator;"
make_desktop aweui-files.desktop "AWE File Manager" aweui-file-manager "Browse files" "System;FileManager;"
make_desktop aweui-settings.desktop "AWE Settings" aweui-settings "System settings" "Settings;System;"
make_desktop aweui-control-center.desktop "AWE Control Center" aweui-control-center "System controls" "Settings;System;"
make_desktop aweui-calculator.desktop "AWE Calculator" "aweui-calculator -i" "Scientific calculator" "Utility;Calculator;"
make_desktop aweui-monitor.desktop "AWE System Monitor" aweui-system-monitor "System resource monitor" "System;Monitor;"
make_desktop aweui-editor.desktop "AWE Text Viewer" aweui-text-editor "View a text file" "Utility;TextEditor;"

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

# ---- openssl provisioning for local device identity (honest, fail-closed) ----
# awe-device-identity needs openssl at runtime. Copy the build host's
# openssl binary and its shared libraries into the rootfs when available.
# AWEOS_REQUIRE_OPENSSL=1 makes a missing host openssl a build failure;
# otherwise the image builds with a loud NOTE and first-boot identity
# generation will fail closed on the device (diagnostics report it).
OPENSSL_BIN="$(command -v openssl || true)"
if [ -n "${OPENSSL_BIN}" ]; then
    install -D -m 0755 "${OPENSSL_BIN}" "${ROOTFS_DIR}/usr/bin/openssl"
    copy_runtime_deps "${OPENSSL_BIN}"
    echo "openssl provisioned into rootfs from ${OPENSSL_BIN} (device identity generation enabled; still local-unapproved)"
elif [ "${AWEOS_REQUIRE_OPENSSL:-0}" = "1" ]; then
    echo "ERROR: AWEOS_REQUIRE_OPENSSL=1 but no host openssl found; refusing to build an image whose device identity cannot be generated" >&2
    exit 1
else
    echo "NOTE: no host openssl found; rootfs ships WITHOUT openssl and first-boot device identity generation will fail closed. Set AWEOS_REQUIRE_OPENSSL=1 to make this a build error."
fi

# ---- AWEOS package trust anchor provisioning (fail-closed) ----
# /etc/awepkg/trusted.pub is the single root of trust for awepkg installs.
# It is never committed and never generated inside the installed image by
# default; it comes from the builder environment:
#   AWEOS_AWEPKG_TRUST_ANCHOR=<path-to-public.pem>
#       validate and install this public key as the rootfs trust anchor.
#   AWEOS_AWEPKG_ROOTFS_KEYGEN=1
#       generate a fresh throwaway keypair in build/awepkg-keys/ and use
#       its public half as the anchor. Development/testing images only:
#       the private key stays in the build tree and must never be shipped
#       in any released artifact.
# With neither set, no anchor is installed and awepkg keeps refusing all
# signature-verified installs; the fail-closed default is preserved.
AWEPKG_ETC="${ROOTFS_DIR}/etc/awepkg"
mkdir -p "${AWEPKG_ETC}"

if [ -n "${AWEOS_AWEPKG_TRUST_ANCHOR:-}" ]; then
    regular_file "${AWEOS_AWEPKG_TRUST_ANCHOR}" || { echo "ERROR: AWEOS_AWEPKG_TRUST_ANCHOR is set but missing/empty: ${AWEOS_AWEPKG_TRUST_ANCHOR}" >&2; exit 1; }
    command -v openssl >/dev/null 2>&1 || { echo "ERROR: openssl is required to validate AWEOS_AWEPKG_TRUST_ANCHOR" >&2; exit 1; }
    if ! openssl pkey -pubin -in "${AWEOS_AWEPKG_TRUST_ANCHOR}" -noout >/dev/null 2>&1; then
        echo "ERROR: AWEOS_AWEPKG_TRUST_ANCHOR is not a valid public key: ${AWEOS_AWEPKG_TRUST_ANCHOR}" >&2
        exit 1
    fi
    install -D -m 0644 "${AWEOS_AWEPKG_TRUST_ANCHOR}" "${AWEPKG_ETC}/trusted.pub"
    echo "AWEOS package trust anchor provisioned from ${AWEOS_AWEPKG_TRUST_ANCHOR}"
elif [ "${AWEOS_AWEPKG_ROOTFS_KEYGEN:-0}" = "1" ]; then
    command -v openssl >/dev/null 2>&1 || { echo "ERROR: openssl is required for AWEOS_AWEPKG_ROOTFS_KEYGEN=1" >&2; exit 1; }
    KEYS_DIR="${BUILD_DIR}/awepkg-keys"
    if ! regular_file "${KEYS_DIR}/awepkg-signing-public.pem"; then
        mkdir -p "${KEYS_DIR}"
        openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 \
            -out "${KEYS_DIR}/awepkg-signing-private.pem" >/dev/null 2>&1 \
            || { echo "ERROR: awepkg rootfs keygen failed" >&2; exit 1; }
        openssl pkey -in "${KEYS_DIR}/awepkg-signing-private.pem" -pubout \
            -out "${KEYS_DIR}/awepkg-signing-public.pem" >/dev/null 2>&1 \
            || { echo "ERROR: awepkg rootfs public key derivation failed" >&2; exit 1; }
        chmod 0600 "${KEYS_DIR}/awepkg-signing-private.pem"
        chmod 0644 "${KEYS_DIR}/awepkg-signing-public.pem"
        echo "Generated throwaway awepkg signing keys in ${KEYS_DIR} (keep the private key out of every shipped artifact)"
    fi
    install -D -m 0644 "${KEYS_DIR}/awepkg-signing-public.pem" "${AWEPKG_ETC}/trusted.pub"
    echo "AWEOS package trust anchor provisioned from the build-local keypair ${KEYS_DIR}"
else
    echo "NOTE: no AWEOS_AWEPKG_TRUST_ANCHOR / AWEOS_AWEPKG_ROOTFS_KEYGEN set; /etc/awepkg/trusted.pub is NOT provisioned and awepkg installs stay fail-closed."
fi

cat > "${AWEPKG_ETC}/README" <<'AWEOF'
/etc/awepkg/trusted.pub is the awepkg root of trust (RSA public key).
It is provisioned by the image builder, never committed to the
repository, never generated on the installed system. Packages whose
manifest.sig does not verify against it are refused
(AWEOS_AWEPKG_ALLOW_UNSIGNED=1 skips ONLY the signature check, never
path safety). See docs/AOSIN-PACKAGE-SIGNING.md.
AWEOF
chmod 0644 "${AWEPKG_ETC}/README"

cat > "${ROOTFS_DIR}/var/lib/awepkg/base-system.meta" <<'EOF'
PKG_NAME=base-system
PKG_VER=0.1.0
PKG_DESC=AWEOS Base Userspace
ARCH=x86_64
EOF

cat > "${ROOTFS_DIR}/sbin/init" <<'EOF'
#!/bin/sh
set -eu
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /run /run/user/0 /tmp
mount -t devpts devpts /dev/pts 2>/dev/null || true
mount -t tmpfs tmpfs /run 2>/dev/null || true
mkdir -p /run/user/0
chmod 0700 /run/user/0
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    export XDG_RUNTIME_DIR=/run/user/0
fi

[ -f /etc/hostname ] && hostname -F /etc/hostname 2>/dev/null || true

MODE=gui
if grep -qw aweos.mode=installer /proc/cmdline 2>/dev/null; then
    MODE=installer
elif grep -qw aweos.mode=aweui /proc/cmdline 2>/dev/null; then
    MODE=aweui
elif grep -qw aweos.mode=headless /proc/cmdline 2>/dev/null; then
    MODE=headless
fi

# First-boot local device identity (local-unapproved; not authentication).
# Idempotent and fail-closed; failure is logged but does not block boot,
# because identity is not a boot gate and no approval exists yet.
if [ -f /usr/bin/awe-firstboot-identity ] && [ -s /usr/bin/awe-firstboot-identity ] && [ -x /usr/bin/awe-firstboot-identity ]; then
    /usr/bin/awe-firstboot-identity || echo "WARNING: local device identity unavailable (see aweos-diagnostics); continuing boot without it"
fi

echo "AWEOS ROOTFS READY: mode=${MODE}"

case "${MODE}" in
    installer)
        exec /usr/bin/aweui-installer
        ;;
    aweui|gui)
        if [ -f /usr/bin/aweui-firstboot-setup ] && [ -s /usr/bin/aweui-firstboot-setup ] && [ -x /usr/bin/aweui-firstboot-setup ] && grep -q '^fresh_install=true' /etc/aweos/first_boot 2>/dev/null; then
            /usr/bin/aweui-firstboot-setup || true
        fi
        exec /usr/bin/aweui
        ;;
    headless)
        exec /bin/busybox cttyhack /bin/sh
        ;;
esac
EOF
chmod 0755 "${ROOTFS_DIR}/sbin/init"

mkdir -p "${ROOTFS_DIR}/usr/share/wayland-sessions" "${ROOTFS_DIR}/etc/xdg/autostart"
cat > "${ROOTFS_DIR}/usr/share/wayland-sessions/ayui.desktop" <<'EOF'
[Desktop Entry]
Name=AYUI
Comment=AWEOS native desktop
Exec=/usr/bin/aweui
Type=Application
DesktopNames=AYUI
X-GDM-SessionRegisters=true
EOF

cat > "${ROOTFS_DIR}/etc/xdg/autostart/ayui-shell.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=AYUI Shell
Exec=/usr/bin/aweui
OnlyShowIn=AYUI;
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF

cat > "${ROOTFS_DIR}/etc/aweos/session.conf" <<'EOF'
DEFAULT_DESKTOP=AYUI
SECONDARY_DESKTOP=GNOME
WAYLAND_SESSION=ayui
EOF

cat > "${ROOTFS_DIR}/etc/aweos/first_boot" <<'EOF'
fresh_install=false
EOF

chown -R 0:0 "${ROOTFS_DIR}" 2>/dev/null || true
chown -R 1000:1000 "${ROOTFS_DIR}/home/aweos" 2>/dev/null || true

echo "Creating persistent ext4 rootfs image ${ROOTFS_IMG} (${IMG_SIZE_MB} MiB)..."
# Build to a temp image and publish atomically so a failed mke2fs/dd
# cannot replace a previously good rootfs.img with a partial one.
ROOTFS_IMG_TMP="$(mktemp "${BUILD_DIR}/.rootfs.img.XXXXXX")"
trap 'rm -f -- "$ROOTFS_IMG_TMP"' EXIT
dd if=/dev/zero of="${ROOTFS_IMG_TMP}" bs=1M count="${IMG_SIZE_MB}" status=none
mke2fs -t ext4 -F -d "${ROOTFS_DIR}" "${ROOTFS_IMG_TMP}" >/dev/null
regular_file "${ROOTFS_IMG_TMP}"
mv -f -- "${ROOTFS_IMG_TMP}" "${ROOTFS_IMG}"
trap - EXIT
echo "AWEOS rootfs built successfully."
