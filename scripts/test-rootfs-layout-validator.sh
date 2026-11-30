#!/usr/bin/env bash
set -euo pipefail

command -v cc >/dev/null 2>&1 || { echo "ERROR: cc is required for the rootfs validator test." >&2; exit 2; }
command -v readelf >/dev/null 2>&1 || { echo "ERROR: readelf is required for the rootfs validator test." >&2; exit 2; }
command -v readlink >/dev/null 2>&1 || { echo "ERROR: readlink is required for the rootfs validator test." >&2; exit 2; }
command -v objdump >/dev/null 2>&1 || { echo "ERROR: objdump is required for the rootfs validator test." >&2; exit 2; }

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-rootfs-validator-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT

BUILD_DIR="$TEMP_ROOT/build"
ROOTFS_DIR="$BUILD_DIR/rootfs"

mkdir -p "$ROOTFS_DIR"/{bin,dev,etc,home,proc,root,run,sbin,sys,tmp,usr/bin,usr/lib,usr/share/applications,usr/share/wayland-sessions,var/log,etc/aweos,etc/aweui}

printf '%s\n' 'root:x:0:0:root:/root:/bin/sh' 'aweos:x:1000:1000:AWEOS User:/home/aweos:/bin/sh' > "$ROOTFS_DIR/etc/passwd"
printf '%s\n' 'root:x:0:' 'aweos:x:1000:' > "$ROOTFS_DIR/etc/group"
printf '%s\n' 'root:*:19700:0:99999:7:::' > "$ROOTFS_DIR/etc/shadow"
printf '%s\n' 'NAME="AWEOS"' > "$ROOTFS_DIR/etc/os-release"
printf '%s\n' 'NETWORK_AUTO=true' > "$ROOTFS_DIR/etc/aweos/config"
printf '%s\n' '[desktop]' > "$ROOTFS_DIR/etc/aweui/config.toml"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$ROOTFS_DIR/sbin/init"
cat > "$TEMP_ROOT/busybox.S" <<'ASM'
.text
.globl _start
_start:
    ret
ASM
cc -nostdlib -no-pie -Wl,-e,_start "$TEMP_ROOT/busybox.S" -o "$ROOTFS_DIR/bin/busybox"
cat > "$TEMP_ROOT/aweui.c" <<'C'
int main(void) { return 0; }
C
cc -o "$ROOTFS_DIR/usr/bin/aweui" "$TEMP_ROOT/aweui.c"
chmod 0755 "$ROOTFS_DIR/sbin/init" "$ROOTFS_DIR/bin/busybox" "$ROOTFS_DIR/usr/bin/aweui"
printf '%s\n' '[Desktop Entry]' 'Exec=/usr/bin/aweui' > "$ROOTFS_DIR/usr/share/wayland-sessions/ayui.desktop"

INTERPRETER="$(LC_ALL=C readelf -l "$ROOTFS_DIR/usr/bin/aweui" | sed -n 's/.*Requesting program interpreter: \(.*\)]/\1/p')"
[ -n "$INTERPRETER" ] || { echo "ERROR: test fixture unexpectedly has no ELF interpreter." >&2; exit 1; }

# A dynamic executable with a missing PT_INTERP loader must be rejected even
# when the executable itself exists and is non-empty.
if make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR" >"$TEMP_ROOT/missing-interpreter.out" 2>&1; then
    echo "ERROR: rootfs validator accepted an ELF with a missing interpreter." >&2
    exit 1
fi
grep -Fq 'ELF interpreter is missing or not executable' "$TEMP_ROOT/missing-interpreter.out"

# A correctly installed executable loader is accepted.
mkdir -p "$ROOTFS_DIR$(dirname "$INTERPRETER")"
cp "$INTERPRETER" "$ROOTFS_DIR$INTERPRETER"
chmod 0755 "$ROOTFS_DIR$INTERPRETER"
make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR"

# A present but non-executable loader is also rejected.
chmod 0644 "$ROOTFS_DIR$INTERPRETER"
if make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR" >"$TEMP_ROOT/non-executable-interpreter.out" 2>&1; then
    echo "ERROR: rootfs validator accepted a non-executable ELF interpreter." >&2
    exit 1
fi
grep -Fq 'ELF interpreter is missing or not executable' "$TEMP_ROOT/non-executable-interpreter.out"
chmod 0755 "$ROOTFS_DIR$INTERPRETER"

# A rootfs with a dynamic loader but an AVX executable must be rejected.
cat > "$TEMP_ROOT/aweui-avx.S" <<'ASM'
.text
.globl _start
_start:
    vmovdqa %xmm0, %xmm1
    ret
ASM
cc -nostdlib -no-pie -mavx -Wl,-e,_start "$TEMP_ROOT/aweui-avx.S" -o "$ROOTFS_DIR/usr/bin/aweui-avx"
chmod 0755 "$ROOTFS_DIR/usr/bin/aweui-avx"
if make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR" >"$TEMP_ROOT/avx.out" 2>&1; then
    echo "ERROR: rootfs validator accepted an AVX executable." >&2
    exit 1
fi
grep -Fq 'Unsupported non-baseline x86-64 instruction' "$TEMP_ROOT/avx.out"
rm -f "$ROOTFS_DIR/usr/bin/aweui-avx"
make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR"

# Missing boot-critical configuration must fail closed.
rm -f "$ROOTFS_DIR/etc/aweos/config"
if make --no-print-directory -s -C "$REPO_ROOT" validate-rootfs BUILD_DIR="$BUILD_DIR" >"$TEMP_ROOT/invalid.out" 2>&1; then
    echo "ERROR: rootfs validator accepted a missing required configuration file." >&2
    exit 1
fi
grep -Fq 'required rootfs file is missing or empty: /etc/aweos/config' "$TEMP_ROOT/invalid.out"

echo "PASS: Makefile invokes the rootfs validator and invalid rootfs layouts are rejected."
