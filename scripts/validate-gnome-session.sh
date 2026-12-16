#!/bin/bash
# Fail-closed validator for the GNOME rootfs variant (build-rootfs-gnome.sh).
# The AYUI layout validator cannot prove the GNOME image can start a
# session: this checks the staged rootfs actually contains gdm3, a
# gnome-session binary, a session .desktop whose Exec target exists and is
# executable inside the image, and /etc/aweos/config declaring the GNOME
# desktop the builder claims. Absence is reported, never papered over.
set -euo pipefail

BUILD_DIR="${1:-build}"
ROOTFS_DIR="${BUILD_DIR}/rootfs"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

[ -d "${ROOTFS_DIR}" ] || fail "rootfs directory is missing: ${ROOTFS_DIR}"

config="${ROOTFS_DIR}/etc/aweos/config"
# Non-empty regular file: bare [ -s ] is true for a directory.
{ [ -f "${config}" ] && [ -s "${config}" ]; } || fail "required rootfs file is missing or empty: /etc/aweos/config"
grep -qx 'DESKTOP=GNOME' "${config}" \
    || fail "/etc/aweos/config does not declare DESKTOP=GNOME; not a GNOME rootfs"
grep -qx 'DISPLAY_MANAGER=gdm3' "${config}" \
    || fail "/etc/aweos/config does not declare DISPLAY_MANAGER=gdm3"
session_name="$(sed -n 's/^SESSION=//p' "${config}" | head -n 1)"
[ -n "${session_name}" ] || fail "/etc/aweos/config does not declare SESSION="
case "${session_name}" in
    *[!A-Za-z0-9._-]*) fail "SESSION value is not a plain session name: ${session_name}" ;;
esac

# A binary counts only as a non-empty executable REGULAR file: bare
# [ -x ] is true for directories (search permission), so a directory
# staged at usr/sbin/gdm3 — or a FIFO, or a zero-byte chmod +x file —
# would otherwise validate a GNOME image that cannot start a session.
# Symlinks are followed, so a symlinked real binary still counts.
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }

# Display manager and session binaries must be present and executable.
for binary in usr/sbin/gdm3 usr/bin/gnome-session; do
    executable_file "${ROOTFS_DIR}/${binary}" \
        || fail "/${binary} is missing or not an executable regular file in the GNOME rootfs"
done

# The declared session must have a .desktop entry (Wayland or X11) whose
# Exec program exists inside the image — a dangling session is a black
# screen at boot, so fail here instead.
session_file=""
for dir in usr/share/wayland-sessions usr/share/xsessions; do
    # A directory named *.desktop must not shadow a real entry in
    # the other session dir (bare [ -s ] is true for directories).
    if [ -f "${ROOTFS_DIR}/${dir}/${session_name}.desktop" ] && [ -s "${ROOTFS_DIR}/${dir}/${session_name}.desktop" ]; then
        session_file="${ROOTFS_DIR}/${dir}/${session_name}.desktop"
        break
    fi
done
[ -n "${session_file}" ] \
    || fail "no session desktop entry for SESSION=${session_name} in wayland-sessions/xsessions"
grep -qx '\[Desktop Entry\]' "${session_file}" \
    || fail "session file ${session_file} has no [Desktop Entry] section"
exec_line="$(sed -n 's/^Exec=//p' "${session_file}" | head -n 1)"
[ -n "${exec_line}" ] || fail "session file ${session_file} has no Exec="
exec_prog="${exec_line%% *}"
case "${exec_prog}" in
    /*) ;;
    *) fail "session Exec is not an absolute path: ${exec_prog}" ;;
esac
executable_file "${ROOTFS_DIR}${exec_prog}" \
    || fail "session Exec target ${exec_prog} is missing or not an executable regular file in the rootfs"

# gdm3 must be enabled for boot, not merely installed: the builder runs
# `systemctl enable gdm3`, which leaves this wants symlink.
[ -L "${ROOTFS_DIR}/etc/systemd/system/display-manager.service" ] \
    || [ -L "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/gdm3.service" ] \
    || fail "gdm3 is installed but not enabled (no display-manager/gdm3 wants symlink)"

echo "GNOME session validation OK: SESSION=${session_name} Exec=${exec_prog} (gdm3 enabled)"
