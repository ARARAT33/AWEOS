#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-gnome-validator-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT
BUILD_DIR="$TEMP_ROOT/build"
ROOTFS_DIR="$BUILD_DIR/rootfs"
mkdir -p "$ROOTFS_DIR"/{etc/aweos,etc/systemd/system/multi-user.target.wants,usr/sbin,usr/bin,usr/share/wayland-sessions}

printf '%s\n' 'DESKTOP=GNOME' 'DISPLAY_MANAGER=gdm3' 'SESSION=ubuntu' > "$ROOTFS_DIR/etc/aweos/config"
for binary in usr/sbin/gdm3 usr/bin/gnome-session; do
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOTFS_DIR/$binary"
    chmod 0755 "$ROOTFS_DIR/$binary"
done
printf '%s\n' '[Desktop Entry]' 'Name=Ubuntu' 'Exec=/usr/bin/gnome-session --session=ubuntu' \
    > "$ROOTFS_DIR/usr/share/wayland-sessions/ubuntu.desktop"
ln -s /lib/systemd/system/gdm3.service \
    "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/gdm3.service"

pass=0
expect_ok() { bash "$SCRIPT_DIR/validate-gnome-session.sh" "$BUILD_DIR" >/dev/null; pass=$((pass+1)); }
expect_fail() {
    if bash "$SCRIPT_DIR/validate-gnome-session.sh" "$BUILD_DIR" >/dev/null 2>&1; then
        echo "ERROR: validator unexpectedly passed: $1" >&2; exit 1
    fi
    pass=$((pass+1))
}

expect_ok

# Non-GNOME config must fail closed.
printf '%s\n' 'DESKTOP=AYUI' 'DISPLAY_MANAGER=gdm3' 'SESSION=ubuntu' > "$ROOTFS_DIR/etc/aweos/config"
expect_fail "DESKTOP != GNOME"
printf '%s\n' 'DESKTOP=GNOME' 'DISPLAY_MANAGER=gdm3' 'SESSION=ubuntu' > "$ROOTFS_DIR/etc/aweos/config"

# Dangling Exec target must fail.
printf '%s\n' '[Desktop Entry]' 'Exec=/usr/bin/no-such-session' \
    > "$ROOTFS_DIR/usr/share/wayland-sessions/ubuntu.desktop"
expect_fail "dangling Exec"
printf '%s\n' '[Desktop Entry]' 'Name=Ubuntu' 'Exec=/usr/bin/gnome-session --session=ubuntu' \
    > "$ROOTFS_DIR/usr/share/wayland-sessions/ubuntu.desktop"

# Installed-but-not-enabled gdm3 must fail.
rm -f "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/gdm3.service"
expect_fail "gdm3 not enabled"

# Missing session entry must fail.
ln -s /lib/systemd/system/gdm3.service \
    "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/gdm3.service"
rm -f "$ROOTFS_DIR/usr/share/wayland-sessions/ubuntu.desktop"
expect_fail "missing session desktop"

echo "gnome-session validator tests: ${pass}/5 passed"
