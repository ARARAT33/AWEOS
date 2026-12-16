#!/usr/bin/env bash
# Regression tests for the presence-predicate sweep: bare [ -x ]/[ -s ]
# are true for directories and a zero-byte chmod +x file executes
# nothing, so directories/empty files staged where a binary, helper,
# config, record, or build input belongs must fail closed (or be
# skipped for a real fallback), never fake success. Symlinks to real
# files still count.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-presence-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT
pass=0
ok() { pass=$((pass + 1)); }
expect_fail() { # label, command...
    local label="$1"; shift
    if "$@" >"$TEMP_ROOT/out" 2>&1; then
        echo "ERROR: unexpectedly succeeded: $label" >&2; cat "$TEMP_ROOT/out" >&2; exit 1
    fi
    ok
}
grep_out() { grep -Fq "$1" "$TEMP_ROOT/out" || { echo "ERROR: missing '$1' in output" >&2; cat "$TEMP_ROOT/out" >&2; exit 1; }; }

# --- AWENET status: empty/directory client, directory config --------
ROOT="$TEMP_ROOT/root"
mkdir -p "$ROOT/etc/aweos" "$ROOT/usr/bin"
printf '%s\n' 'AWENET_ENABLED=true' 'AWENET_CLIENT=awe-node' > "$ROOT/etc/aweos/awenet.conf"
: > "$ROOT/usr/bin/awe-node"; chmod 0755 "$ROOT/usr/bin/awe-node"
expect_fail "awenet empty client" sh "$SCRIPT_DIR/awe-awenet-status.sh" --root "$ROOT"
grep_out 'MISCONFIGURED'
rm -f "$ROOT/usr/bin/awe-node"; mkdir -p "$ROOT/usr/bin/awe-node"
expect_fail "awenet directory client" sh "$SCRIPT_DIR/awe-awenet-status.sh" --root "$ROOT"
grep_out 'MISCONFIGURED'
rmdir "$ROOT/usr/bin/awe-node"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOT/usr/bin/awe-node.real"; chmod 0755 "$ROOT/usr/bin/awe-node.real"
ln -s awe-node.real "$ROOT/usr/bin/awe-node"
sh "$SCRIPT_DIR/awe-awenet-status.sh" --root "$ROOT" >"$TEMP_ROOT/out" 2>&1
grep_out 'CONNECTED-UNVERIFIED'; ok
rm -f "$ROOT/etc/aweos/awenet.conf"; mkdir -p "$ROOT/etc/aweos/awenet.conf"
expect_fail "awenet directory config" sh "$SCRIPT_DIR/awe-awenet-status.sh" --root "$ROOT"
grep_out 'not a non-empty regular file'
rmdir "$ROOT/etc/aweos/awenet.conf"; : > "$ROOT/etc/aweos/awenet.conf"
expect_fail "awenet empty config" sh "$SCRIPT_DIR/awe-awenet-status.sh" --root "$ROOT"

# --- Diagnostics: empty openssl/device/awenet-conf/helper -----------
mkdir -p "$ROOT/var/lib/33id/device"
printf '%s\n' 'AWENET_ENABLED=false' 'AWENET_CLIENT=none' > "$ROOT/etc/aweos/awenet.conf"
: > "$ROOT/usr/bin/openssl"; chmod 0755 "$ROOT/usr/bin/openssl"
: > "$ROOT/var/lib/33id/device/device-identity.json"
: > "$ROOT/var/lib/33id/device/device.key.pem"; chmod 0600 "$ROOT/var/lib/33id/device/device.key.pem"
sh "$SCRIPT_DIR/aweos-diagnostics.sh" --root "$ROOT" >"$TEMP_ROOT/out" 2>&1 || true
if grep -Eq '^PASS +openssl' "$TEMP_ROOT/out"; then echo "ERROR: empty openssl PASSed diagnostics" >&2; exit 1; fi
if grep -Eq '^PASS +device-identity' "$TEMP_ROOT/out"; then echo "ERROR: empty device identity PASSed diagnostics" >&2; exit 1; fi
ok
: > "$ROOT/etc/aweos/awenet.conf"
sh "$SCRIPT_DIR/aweos-diagnostics.sh" --root "$ROOT" >"$TEMP_ROOT/out" 2>&1 || true
grep -Eq '^FAIL +awenet' "$TEMP_ROOT/out" || { echo "ERROR: empty awenet.conf not FAIL in diagnostics" >&2; exit 1; }
ok
# Empty packages helper sibling must not fake a package-db PASS.
mkdir -p "$TEMP_ROOT/diag"
cp "$SCRIPT_DIR/aweos-diagnostics.sh" "$TEMP_ROOT/diag/"
: > "$TEMP_ROOT/diag/awe-packages-status.sh"
printf '%s\n' 'AWENET_ENABLED=false' 'AWENET_CLIENT=none' > "$ROOT/etc/aweos/awenet.conf"
sh "$TEMP_ROOT/diag/aweos-diagnostics.sh" --root "$ROOT" >"$TEMP_ROOT/out" 2>&1 || true
if grep -Eq '^PASS +package-db' "$TEMP_ROOT/out"; then echo "ERROR: empty packages helper PASSed diagnostics" >&2; exit 1; fi
ok

# --- aweos-info: empty diagnostics sibling is not a pass -------------
mkdir -p "$TEMP_ROOT/info"
cp "$SCRIPT_DIR/aweos-info.sh" "$TEMP_ROOT/info/"
: > "$TEMP_ROOT/info/aweos-diagnostics.sh"
expect_fail "info empty diagnostics sibling" env PATH=/usr/bin:/bin sh "$TEMP_ROOT/info/aweos-info.sh" diagnostics
grep_out 'aweos-diagnostics not found'
mkdir -p "$TEMP_ROOT/info/aweos-diagnostics"
expect_fail "info directory diagnostics sibling" env PATH=/usr/bin:/bin sh "$TEMP_ROOT/info/aweos-info.sh" diagnostics

# --- system-status: empty helper is UNAVAILABLE, not OK --------------
mkdir -p "$TEMP_ROOT/sys"
cp "$SCRIPT_DIR/awe-system-status.sh" "$TEMP_ROOT/sys/"
: > "$TEMP_ROOT/sys/awe-packages-status.sh"
sh "$TEMP_ROOT/sys/awe-system-status.sh" --root "$ROOT" >"$TEMP_ROOT/out" 2>&1 || true
grep_out 'packages:    UNAVAILABLE'; ok

# --- firstboot: empty/directory identity binary ----------------------
: > "$TEMP_ROOT/empty-bin"; chmod 0755 "$TEMP_ROOT/empty-bin"
expect_fail "firstboot empty identity bin" env AWEOS_DEVICE_IDENTITY_BIN="$TEMP_ROOT/empty-bin" \
    sh "$SCRIPT_DIR/awe-firstboot-identity.sh" --state-dir "$TEMP_ROOT/state"
mkdir -p "$TEMP_ROOT/dir-bin"
expect_fail "firstboot directory identity bin" env AWEOS_DEVICE_IDENTITY_BIN="$TEMP_ROOT/dir-bin" \
    sh "$SCRIPT_DIR/awe-firstboot-identity.sh" --state-dir "$TEMP_ROOT/state"

# --- identity/approval records: empty is not a record ----------------
mkdir -p "$TEMP_ROOT/state"
: > "$TEMP_ROOT/state/device-identity.json"
expect_fail "identity show empty record" sh "$SCRIPT_DIR/awe-device-identity.sh" show --state-dir "$TEMP_ROOT/state"
: > "$TEMP_ROOT/state/approval-grant.json"; : > "$TEMP_ROOT/state/approval-request.json"
expect_fail "approval show empty grant/request" sh "$SCRIPT_DIR/awe-device-approval.sh" show --state-dir "$TEMP_ROOT/state"

# --- awepkg: empty meta / empty files list ---------------------------
PKGROOT="$TEMP_ROOT/pkgroot"
mkdir -p "$PKGROOT/var/lib/awepkg"
: > "$PKGROOT/var/lib/awepkg/demo.meta"
expect_fail "awepkg info empty meta" env AWEOS_AWEPKG_ROOT="$PKGROOT" sh "$SCRIPT_DIR/awepkg.sh" info demo
printf '%s\n' 'PKG_NAME=demo' > "$PKGROOT/var/lib/awepkg/demo.meta"
: > "$PKGROOT/var/lib/awepkg/demo.files"
expect_fail "awepkg remove empty files list" env AWEOS_AWEPKG_ROOT="$PKGROOT" sh "$SCRIPT_DIR/awepkg.sh" remove demo
[ -f "$PKGROOT/var/lib/awepkg/demo.meta" ] || { echo "ERROR: awepkg remove dropped metadata on empty files list" >&2; exit 1; }
ok

# --- GNOME validator: directory desktop must not shadow real entry ---
GBUILD="$TEMP_ROOT/gbuild"; GROOT="$GBUILD/rootfs"
mkdir -p "$GROOT"/{etc/aweos,etc/systemd/system/multi-user.target.wants,usr/sbin,usr/bin,usr/share/wayland-sessions,usr/share/xsessions}
printf '%s\n' 'DESKTOP=GNOME' 'DISPLAY_MANAGER=gdm3' 'SESSION=ubuntu' > "$GROOT/etc/aweos/config"
for binary in usr/sbin/gdm3 usr/bin/gnome-session; do
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$GROOT/$binary"; chmod 0755 "$GROOT/$binary"
done
mkdir -p "$GROOT/usr/share/wayland-sessions/ubuntu.desktop"
printf '%s\n' '[Desktop Entry]' 'Exec=/usr/bin/gnome-session' > "$GROOT/usr/share/xsessions/ubuntu.desktop"
ln -s /lib/systemd/system/gdm3.service "$GROOT/etc/systemd/system/multi-user.target.wants/gdm3.service"
bash "$SCRIPT_DIR/validate-gnome-session.sh" "$GBUILD" >/dev/null; ok
rm -f "$GROOT/etc/aweos/config"; mkdir -p "$GROOT/etc/aweos/config"
expect_fail "gnome directory config" bash "$SCRIPT_DIR/validate-gnome-session.sh" "$GBUILD"

# --- Build inputs: directories/empty files fail validation -----------
BIN="$TEMP_ROOT/bin"; mkdir -p "$BIN"
for tool in limine busybox mke2fs ldd cpio debootstrap chroot sfdisk; do
    printf '%s\n' '#!/bin/sh' 'exit 0' > "$BIN/$tool"; chmod 0755 "$BIN/$tool"
done
BUILD="$TEMP_ROOT/build"; mkdir -p "$BUILD/rootfs.img"
expect_fail "disk-image directory rootfs.img" env PATH="$BIN:$PATH" LIMINE_TOOL="$BIN/limine" \
    bash "$SCRIPT_DIR/build-disk-image.sh" "$BUILD"
rmdir "$BUILD/rootfs.img"; printf 'rootfs\n' > "$BUILD/rootfs.img"
: > "$TEMP_ROOT/empty-limine"; chmod 0755 "$TEMP_ROOT/empty-limine"
expect_fail "disk-image empty limine" env PATH="$BIN:$PATH" LIMINE_TOOL="$TEMP_ROOT/empty-limine" \
    bash "$SCRIPT_DIR/build-disk-image.sh" "$BUILD"

mkdir -p "$BUILD/linux-x86_64/arch/x86/boot/bzImage"
expect_fail "iso directory bzImage" env PATH="$BIN:$PATH" LIMINE_TOOL="$BIN/limine" \
    AWEOS_LIMINE_ASSET_DIR="$TEMP_ROOT/assets" AWEOS_LIMINE_CONFIG="$TEMP_ROOT/assets/limine.conf" \
    bash "$SCRIPT_DIR/build-iso.sh" "$BUILD"

KSRC="$TEMP_ROOT/ksrc"; mkdir -p "$KSRC/scripts/config"
printf 'all:\n' > "$KSRC/Makefile"
expect_fail "config-kernel directory scripts/config" bash "$SCRIPT_DIR/config-kernel.sh" "$KSRC" "$TEMP_ROOT/kbuild"
: > "$KSRC/Makefile"
expect_fail "config-kernel empty Makefile" bash "$SCRIPT_DIR/config-kernel.sh" "$KSRC" "$TEMP_ROOT/kbuild"

mkdir -p "$TEMP_ROOT/fin/rootfs" "$TEMP_ROOT/fin/bzImage"
printf 'initramfs\n' > "$TEMP_ROOT/fin/initramfs.cpio.gz"
expect_fail "finalize directory bzImage" env PATH="$BIN:$PATH" \
    bash "$SCRIPT_DIR/finalize-rootfs.sh" "$TEMP_ROOT/fin" "$TEMP_ROOT/fin/bzImage" \
    "$TEMP_ROOT/fin/initramfs.cpio.gz" "$TEMP_ROOT/assets" "$BIN/limine"

# Empty userland binary must stop rootfs builders before staging.
RBUILD="$TEMP_ROOT/rbuild"; mkdir -p "$RBUILD"
: > "$RBUILD/aweui"; chmod 0755 "$RBUILD/aweui"
expect_fail "build-rootfs empty aweui" env PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-rootfs.sh" "$RBUILD"
grep_out 'required userland binary missing'
expect_fail "build-rootfs-gnome empty aweui" env PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-rootfs-gnome.sh" "$RBUILD"
grep_out 'required userland binary missing'

# Directory busybox on PATH is not a busybox for initramfs staging.
mkdir -p "$TEMP_ROOT/dirbin/busybox"
expect_fail "initramfs directory busybox" env PATH="$TEMP_ROOT/dirbin:$BIN:$PATH" \
    bash "$SCRIPT_DIR/build-initramfs.sh" "$TEMP_ROOT/ibuild"

# --- Misc validators --------------------------------------------------
: > "$TEMP_ROOT/empty.config"
expect_fail "verify-kernel-config empty config" bash "$SCRIPT_DIR/verify-kernel-config.sh" "$TEMP_ROOT/empty.config" EXT4_FS
mkdir -p "$TEMP_ROOT/trace"
printf 'symbol\n' > "$TEMP_ROOT/System.map"
expect_fail "attribute-fault-rip directory trace" bash "$SCRIPT_DIR/attribute-fault-rip.sh" "$TEMP_ROOT/trace" "$TEMP_ROOT/System.map"
mkdir -p "$TEMP_ROOT/qemu/AWEOS-x86_64.iso"
expect_fail "qemu directory ISO" bash "$SCRIPT_DIR/run-qemu-tests.sh" "$TEMP_ROOT/qemu" bios
printf 'data\n' > "$TEMP_ROOT/data.bin"; : > "$TEMP_ROOT/data.bin.sha256"
expect_fail "verify-sha256 empty sidecar" sh "$SCRIPT_DIR/awe-verify-sha256.sh" "$TEMP_ROOT/data.bin"

# --- Workflow snippets: no bare presence predicates ------------------
# .github/workflows/*.yml run blocks are not executed by this harness,
# so guard them statically: binary checks pair test -f/-s/-x, artifact
# and log checks pair -f with -s. Audited and deliberately unchanged:
# `test -d linux[/kernel|/arch]` (a directory is what is wanted; exact
# index-tree equality is verified separately) and
# `[ -f build-make-image.log ]` (optional diagnostics log; -f already
# excludes directories and an empty log is present, not absent).
WF_DIR="$SCRIPT_DIR/../.github/workflows"
wf_grep() { grep -Fq "$1" "$WF_DIR/$2" || { echo "ERROR: workflow $2 missing: $1" >&2; exit 1; }; ok; }
wf_count() { # expected, fixed-string, file
    local got; got="$(grep -Fc "$2" "$WF_DIR/$3")"
    [ "$got" = "$1" ] || { echo "ERROR: workflow $3: '$2' count $got != $1" >&2; exit 1; }
    ok
}
wf_grep 'test -f bin/limine' build-aweos-x86_64.yml
wf_grep 'test -s bin/limine' build-aweos-x86_64.yml
wf_grep 'test -x bin/limine' build-aweos-x86_64.yml
wf_grep 'if [ -f "$logfile" ] && [ -s "$logfile" ]; then' build-aweos-x86_64.yml
wf_grep 'if [ -f "$debuglog" ] && [ -s "$debuglog" ]; then' build-aweos-x86_64.yml
wf_grep 'test -f build/aweos-sha256sums.txt' build-aweos-x86_64.yml
wf_grep 'test -f "target/release/${binary}"' validate-userland.yml
wf_grep 'test -s "target/release/${binary}"' validate-userland.yml
wf_grep 'test -x "target/release/${binary}"' validate-userland.yml
wf_count 2 'test -s linux/Makefile' aweos-linux-sync.yml
wf_count 2 'test -s linux/Kconfig' aweos-linux-sync.yml
wf_count 4 'test -s "$SRC/' import-limine-x86_64.yml
# No bare [ -s ] condition (true for directories) may return.
if grep -rnE '\[ -s ' "$WF_DIR" | grep -vE '\[ -f .*\] && \[ -s '; then
    echo "ERROR: bare [ -s ] presence check in a workflow" >&2; exit 1
fi
ok
# The paired predicates accept a symlink to a real binary and reject
# symlinks to a directory or an empty executable (fail-closed).
WF="$TEMP_ROOT/wf"; mkdir -p "$WF/realdir"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$WF/real-bin"; chmod 0755 "$WF/real-bin"
ln -s real-bin "$WF/link-bin"; ln -s realdir "$WF/link-dir"
: > "$WF/empty-bin"; chmod 0755 "$WF/empty-bin"; ln -s empty-bin "$WF/link-empty"
bash -c 'set -euo pipefail; test -f "$1"; test -s "$1"; test -x "$1"' _ "$WF/link-bin"; ok
expect_fail "workflow predicates reject symlink to directory" \
    bash -c 'set -euo pipefail; test -f "$1"; test -s "$1"; test -x "$1"' _ "$WF/link-dir"
expect_fail "workflow predicates reject symlink to empty executable" \
    bash -c 'set -euo pipefail; test -f "$1"; test -s "$1"; test -x "$1"' _ "$WF/link-empty"

echo "presence-predicate tests: ${pass} passed"
