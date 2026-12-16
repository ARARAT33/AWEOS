#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-rootfs-validator-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT

BUILD_DIR="$TEMP_ROOT/build"
ROOTFS_DIR="$BUILD_DIR/rootfs"

mkdir -p "$ROOTFS_DIR"/{bin,dev,etc,home,proc,root,run,sbin,sys,tmp,usr/bin,usr/lib,usr/share/applications,usr/share/wayland-sessions,var/log,etc/aweos,etc/aweui,etc/33id,var/lib/33id/device}
chmod 0700 "$ROOTFS_DIR/var/lib/33id/device"

printf '%s\n' 'root:x:0:0:root:/root:/bin/sh' 'aweos:x:1000:1000:AWEOS User:/home/aweos:/bin/sh' > "$ROOTFS_DIR/etc/passwd"
printf '%s\n' 'root:x:0:' 'aweos:x:1000:' > "$ROOTFS_DIR/etc/group"
printf '%s\n' 'root:*:19700:0:99999:7:::' > "$ROOTFS_DIR/etc/shadow"
printf '%s\n' 'NAME="AWEOS"' 'ID=aweos' > "$ROOTFS_DIR/etc/os-release"
printf '%s\n' 'NETWORK_AUTO=true' > "$ROOTFS_DIR/etc/aweos/config"
printf '%s\n' '[desktop]' > "$ROOTFS_DIR/etc/aweui/config.toml"
printf '%s\n' '#!/bin/sh' '/usr/bin/awe-firstboot-identity || true' 'exit 0' > "$ROOTFS_DIR/sbin/init"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOTFS_DIR/bin/busybox"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOTFS_DIR/usr/bin/aweui"
chmod 0755 "$ROOTFS_DIR/sbin/init" "$ROOTFS_DIR/bin/busybox" "$ROOTFS_DIR/usr/bin/aweui"
printf '%s\n' '[Desktop Entry]' 'Exec=/usr/bin/aweui' > "$ROOTFS_DIR/usr/share/wayland-sessions/ayui.desktop"
ln -s /bin/busybox "$ROOTFS_DIR/bin/sh"
chmod 0600 "$ROOTFS_DIR/etc/shadow"
chmod 1777 "$ROOTFS_DIR/tmp"
printf '%s\n' 'AWENET_ENABLED=false' 'AWENET_CLIENT=none' > "$ROOTFS_DIR/etc/aweos/awenet.conf"
for helper in awe-device-identity awe-firstboot-identity aweos-diagnostics aweos-info awepkg awe-device-approval awe-awenet-status awe-packages-status awe-system-status awe-verify-sha256; do
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOTFS_DIR/usr/bin/$helper"
    chmod 0755 "$ROOTFS_DIR/usr/bin/$helper"
done
printf '%s\n' '{"project":"AWEOS"}' > "$ROOTFS_DIR/etc/33id/33id.json"

# Exercise the same Makefile target used by the image build.
make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR"

# Missing boot-critical configuration must fail closed.
rm -f "$ROOTFS_DIR/etc/aweos/config"
if make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR" >"$TEMP_ROOT/invalid.out" 2>&1; then
    echo "ERROR: rootfs validator accepted a missing required configuration file." >&2
    exit 1
fi
grep -Fq 'required rootfs file is missing or empty: /etc/aweos/config' "$TEMP_ROOT/invalid.out"

printf '%s\n' 'NETWORK_AUTO=true' > "$ROOTFS_DIR/etc/aweos/config"

# World-readable shadow must fail.
chmod 0644 "$ROOTFS_DIR/etc/shadow"
if bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >"$TEMP_ROOT/shadow.out" 2>&1; then
    echo "ERROR: rootfs validator accepted mode-644 /etc/shadow." >&2; exit 1
fi
grep -Fq '/etc/shadow mode is 644, expected 600' "$TEMP_ROOT/shadow.out"
chmod 0600 "$ROOTFS_DIR/etc/shadow"

# AWENET enabled without a client must fail (no fake connectivity).
printf '%s\n' 'AWENET_ENABLED=true' 'AWENET_CLIENT=none' > "$ROOTFS_DIR/etc/aweos/awenet.conf"
if bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >"$TEMP_ROOT/awenet.out" 2>&1; then
    echo "ERROR: rootfs validator accepted AWENET enabled without a client." >&2; exit 1
fi
grep -Fq 'AWENET_ENABLED=true' "$TEMP_ROOT/awenet.out"
printf '%s\n' 'AWENET_ENABLED=false' 'AWENET_CLIENT=none' > "$ROOTFS_DIR/etc/aweos/awenet.conf"

# Private key material in the image must fail.
printf '%s\n' '-----BEGIN PRIVATE KEY-----' 'not-a-real-key' > "$ROOTFS_DIR/etc/leaked.pem"
if bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >"$TEMP_ROOT/key.out" 2>&1; then
    echo "ERROR: rootfs validator accepted private key material under /etc." >&2; exit 1
fi
grep -Fq 'private key material found' "$TEMP_ROOT/key.out"
rm -f "$ROOTFS_DIR/etc/leaked.pem"
bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >/dev/null

# A baked-in device identity must fail: identities are per-device and
# generated at first boot, never shipped (cloned) in the image.
printf '%s\n' 'not-a-real-key' > "$ROOTFS_DIR/var/lib/33id/device/device.key.pem"
if bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >"$TEMP_ROOT/baked.out" 2>&1; then
    echo "ERROR: rootfs validator accepted a shipped device identity." >&2; exit 1
fi
grep -Fq 'must be generated at first boot, never shipped' "$TEMP_ROOT/baked.out"
rm -f "$ROOTFS_DIR/var/lib/33id/device/device.key.pem"

# Loose identity state directory permissions must fail.
chmod 0755 "$ROOTFS_DIR/var/lib/33id/device"
if bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >"$TEMP_ROOT/statedir.out" 2>&1; then
    echo "ERROR: rootfs validator accepted mode-755 identity state directory." >&2; exit 1
fi
grep -Fq '/var/lib/33id/device mode is 755, expected 700' "$TEMP_ROOT/statedir.out"
chmod 0700 "$ROOTFS_DIR/var/lib/33id/device"

# Init that no longer invokes the first-boot hook must fail.
printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOTFS_DIR/sbin/init"
chmod 0755 "$ROOTFS_DIR/sbin/init"
if bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >"$TEMP_ROOT/nohook.out" 2>&1; then
    echo "ERROR: rootfs validator accepted init without the first-boot identity hook." >&2; exit 1
fi
grep -Fq 'first-boot identity hook is not wired' "$TEMP_ROOT/nohook.out"
printf '%s\n' '#!/bin/sh' '/usr/bin/awe-firstboot-identity || true' 'exit 0' > "$ROOTFS_DIR/sbin/init"
chmod 0755 "$ROOTFS_DIR/sbin/init"
bash "$SCRIPT_DIR/validate-rootfs-layout.sh" "$BUILD_DIR" >/dev/null

echo "PASS: Makefile invokes the rootfs validator and invalid rootfs layouts are rejected."
