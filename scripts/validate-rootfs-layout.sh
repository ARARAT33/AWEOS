#!/bin/bash
set -euo pipefail

BUILD_DIR="${1:-build}"
ROOTFS_DIR="${BUILD_DIR}/rootfs"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

# A binary counts only as a non-empty executable REGULAR file: bare
# [ -x ] is true for directories (search permission) and a zero-byte
# chmod +x file executes nothing, so either staged at /sbin/init,
# /bin/busybox, a /usr/bin helper, or the AWENET client would validate
# an image that cannot boot or has no real client. Symlinks are
# followed, so a symlinked real binary still counts. The same applies
# to required files: bare [ -s ] is true for a directory (its size is
# non-zero), so a directory must not count as a config/binary file.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }
regular_file() { [ -f "$1" ] && [ -s "$1" ]; }

[ -d "${ROOTFS_DIR}" ] || fail "rootfs directory is missing: ${ROOTFS_DIR}"

for required_dir in bin dev etc home proc root run sbin sys tmp usr/bin usr/lib usr/share/applications var/log; do
    [ -d "${ROOTFS_DIR}/${required_dir}" ] || fail "required rootfs directory is missing: /${required_dir}"
done

for required_file in \
    etc/passwd \
    etc/group \
    etc/shadow \
    etc/os-release \
    etc/aweos/config \
    etc/aweui/config.toml \
    sbin/init \
    usr/share/wayland-sessions/ayui.desktop \
    usr/bin/aweui \
    usr/bin/awe-device-identity \
    usr/bin/awe-firstboot-identity \
    usr/bin/aweos-diagnostics \
    etc/33id/33id.json; do
    regular_file "${ROOTFS_DIR}/${required_file}" || fail "required rootfs file is missing or empty: /${required_file}"
done

executable_file "${ROOTFS_DIR}/sbin/init" || fail "/sbin/init is not an executable regular file"
executable_file "${ROOTFS_DIR}/bin/busybox" || fail "/bin/busybox is not an executable regular file"
# Absolute applet symlinks resolve inside the image, not on the build host.
# A symlink is accepted as before (its absolute target resolves inside
# the image, not on the build host), but a directory/empty file staged
# at /bin/sh is not a login shell.
executable_file "${ROOTFS_DIR}/bin/sh" || [ -L "${ROOTFS_DIR}/bin/sh" ] || fail "/bin/sh (login shell from /etc/passwd) is missing or not an executable regular file"
for helper in aweui aweos-info aweos-diagnostics awepkg awe-device-identity \
    awe-device-approval awe-firstboot-identity awe-awenet-status awe-packages-status awe-system-status awe-verify-sha256; do
    executable_file "${ROOTFS_DIR}/usr/bin/${helper}" || fail "/usr/bin/${helper} is missing or not an executable regular file"
done

# Permissions that are security-relevant, not just existence.
shadow_mode="$(stat -c %a "${ROOTFS_DIR}/etc/shadow")"
[ "${shadow_mode}" = "600" ] || fail "/etc/shadow mode is ${shadow_mode}, expected 600"
tmp_mode="$(stat -c %a "${ROOTFS_DIR}/tmp")"
[ "${tmp_mode}" = "1777" ] || fail "/tmp mode is ${tmp_mode}, expected 1777 (sticky world-writable)"

grep -qx 'ID=aweos' "${ROOTFS_DIR}/etc/os-release" \
    || fail "/etc/os-release does not identify ID=aweos"
grep -Eq '"project"[[:space:]]*:[[:space:]]*"AWEOS"' "${ROOTFS_DIR}/etc/33id/33id.json" \
    || fail "/etc/33id/33id.json is not the AWEOS project manifest"

# AWENET surface must stay honest: enabled requires a real client binary.
awenet_conf="${ROOTFS_DIR}/etc/aweos/awenet.conf"
regular_file "${awenet_conf}" || fail "required rootfs file is missing or empty: /etc/aweos/awenet.conf"
if grep -qx 'AWENET_ENABLED=true' "${awenet_conf}"; then
    awenet_client="$(sed -n 's/^AWENET_CLIENT=//p' "${awenet_conf}" | head -n 1)"
    case "${awenet_client}" in
        ''|none|*/*) fail "AWENET_ENABLED=true but AWENET_CLIENT '${awenet_client}' is not a client binary name" ;;
    esac
    executable_file "${ROOTFS_DIR}/usr/bin/${awenet_client}" \
        || fail "AWENET_ENABLED=true but /usr/bin/${awenet_client} is missing or not an executable regular file"
elif ! grep -qx 'AWENET_ENABLED=false' "${awenet_conf}"; then
    fail "/etc/aweos/awenet.conf must set AWENET_ENABLED=true or false explicitly"
fi

# First-boot identity wiring must not silently regress: /sbin/init has
# to invoke the hook, and the identity state directory must ship empty
# (0700) so each device generates its own local-unapproved identity at
# first boot instead of inheriting a baked-in, cloned one.
grep -q '/usr/bin/awe-firstboot-identity' "${ROOTFS_DIR}/sbin/init" \
    || fail "/sbin/init does not invoke /usr/bin/awe-firstboot-identity; first-boot identity hook is not wired"
identity_state_dir="${ROOTFS_DIR}/var/lib/33id/device"
[ -d "${identity_state_dir}" ] || fail "identity state directory is missing: /var/lib/33id/device"
[ ! -L "${identity_state_dir}" ] || fail "/var/lib/33id/device is a symlink; refusing to ship it"
identity_state_mode="$(stat -c %a "${identity_state_dir}")"
[ "${identity_state_mode}" = "700" ] \
    || fail "/var/lib/33id/device mode is ${identity_state_mode}, expected 700"
if [ -n "$(ls -A "${identity_state_dir}")" ]; then
    fail "/var/lib/33id/device is not empty; a device identity must be generated at first boot, never shipped in the image"
fi
# openssl absence is an allowed, loudly-reported build choice (see
# build-rootfs.sh AWEOS_REQUIRE_OPENSSL), but a present-but-unusable
# binary would make first-boot generation fail confusingly.
if { [ -e "${ROOTFS_DIR}/usr/bin/openssl" ] || [ -L "${ROOTFS_DIR}/usr/bin/openssl" ]; } \
    && ! executable_file "${ROOTFS_DIR}/usr/bin/openssl"; then
    fail "/usr/bin/openssl exists but is not an executable regular file; first-boot identity generation would fail"
fi
if [ ! -e "${ROOTFS_DIR}/usr/bin/openssl" ] && [ ! -L "${ROOTFS_DIR}/usr/bin/openssl" ]; then
    echo "NOTE: /usr/bin/openssl absent from rootfs; first-boot device identity generation will report not-available and fail closed."
fi

# No private key material may ship in the image (awepkg signing keys and
# device identity keys are generated/provisioned outside the rootfs).
if grep -rIlq 'BEGIN [A-Z ]*PRIVATE KEY' "${ROOTFS_DIR}/etc" "${ROOTFS_DIR}/var/lib/33id" 2>/dev/null; then
    fail "private key material found under /etc or /var/lib/33id in the rootfs; refusing to ship it"
fi
if { [ -e "${ROOTFS_DIR}/etc/awepkg/trusted.pub" ] || [ -L "${ROOTFS_DIR}/etc/awepkg/trusted.pub" ]; } \
    && ! regular_file "${ROOTFS_DIR}/etc/awepkg/trusted.pub"; then
    fail "/etc/awepkg/trusted.pub exists but is empty or not a regular file"
fi

awk -F: 'BEGIN { ok=0 } $1 == "aweos" && $3 == "1000" { ok=1 } END { exit ok ? 0 : 1 }' "${ROOTFS_DIR}/etc/passwd" \
    || fail "the aweos user with UID 1000 is missing from /etc/passwd"

awk -F: 'BEGIN { ok=0 } $1 == "aweos" && $3 == "1000" { ok=1 } END { exit ok ? 0 : 1 }' "${ROOTFS_DIR}/etc/group" \
    || fail "the aweos group with GID 1000 is missing from /etc/group"

if grep -q 'Exec=/usr/bin/aweui$' "${ROOTFS_DIR}/usr/share/wayland-sessions/ayui.desktop"; then
    :
else
    fail "AYUI Wayland session does not launch /usr/bin/aweui"
fi

echo "AWEOS rootfs layout validation passed: ${ROOTFS_DIR}"
