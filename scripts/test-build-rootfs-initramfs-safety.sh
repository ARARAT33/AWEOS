#!/usr/bin/env bash
# Regression test: rootfs/initramfs builders validate inputs before
# removing prior staging trees, fail closed on unresolved runtime
# libraries / unsafe applet names, and publish images atomically.
# Uses stub busybox/cpio; no root, kernel, or QEMU involved.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-rootfs-initramfs-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT
BIN="$TEMP_ROOT/bin"
mkdir -p "$BIN"

cat > "$BIN/busybox" <<'EOF'
#!/bin/sh
if [ "$1" = "--list" ]; then
    if [ -n "${BUSYBOX_EVIL_APPLET:-}" ]; then echo "../evil"; else printf 'sh\nls\nmount\n'; fi
fi
exit 0
EOF
cat > "$BIN/cpio" <<'EOF'
#!/bin/sh
cat >/dev/null
[ -n "${CPIO_FAIL:-}" ] && exit 1
printf 'fake-cpio-archive'
EOF
chmod +x "$BIN/busybox" "$BIN/cpio"

# --- initramfs: success, then failure preserves prior artifact ---
BUILD="$TEMP_ROOT/build"
mkdir -p "$BUILD"
PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-initramfs.sh" "$BUILD" >/dev/null
test -s "$BUILD/aweos-initramfs.cpio.gz"
cp "$BUILD/aweos-initramfs.cpio.gz" "$TEMP_ROOT/good-initramfs.gz"
if CPIO_FAIL=1 PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-initramfs.sh" "$BUILD" >"$TEMP_ROOT/cpio-fail.out" 2>&1; then
    echo "ERROR: build-initramfs accepted a failing cpio" >&2; exit 1
fi
cmp "$TEMP_ROOT/good-initramfs.gz" "$BUILD/aweos-initramfs.cpio.gz"

# Unsafe applet name must fail closed.
if BUSYBOX_EVIL_APPLET=1 PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-initramfs.sh" "$BUILD" >"$TEMP_ROOT/evil.out" 2>&1; then
    echo "ERROR: build-initramfs accepted an unsafe applet name" >&2; exit 1
fi
grep -Fq 'unsafe busybox applet name' "$TEMP_ROOT/evil.out"
[ ! -e "$BUILD/evil" ] || { echo "ERROR: applet path escaped bin/" >&2; exit 1; }

# Missing busybox must not remove the previous staging tree.
mkdir -p "$BUILD/initramfs"
printf 'sentinel\n' > "$BUILD/initramfs/sentinel"
EMPTY_BIN="$TEMP_ROOT/empty-bin"; mkdir -p "$EMPTY_BIN"
if PATH="$EMPTY_BIN:/usr/bin:/bin" bash "$SCRIPT_DIR/build-initramfs.sh" "$BUILD" >"$TEMP_ROOT/nobb.out" 2>&1; then
    # /usr/bin may contain a real busybox on some hosts; only assert when absent.
    if [ ! -x /usr/bin/busybox ] && [ ! -x /bin/busybox ]; then
        echo "ERROR: build-initramfs succeeded without busybox" >&2; exit 1
    fi
else
    grep -qx sentinel "$BUILD/initramfs/sentinel"
fi

# Unsafe BUILD_DIR refused.
if PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-initramfs.sh" / >"$TEMP_ROOT/unsafe.out" 2>&1; then
    echo "ERROR: build-initramfs accepted BUILD_DIR=/" >&2; exit 1
fi
grep -Fq 'refusing unsafe BUILD_DIR' "$TEMP_ROOT/unsafe.out"

# --- rootfs: missing userland binary preserves prior tree; bad size refused ---
RBUILD="$TEMP_ROOT/rbuild"
mkdir -p "$RBUILD/rootfs"
printf 'sentinel\n' > "$RBUILD/rootfs/sentinel"
if PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-rootfs.sh" "$RBUILD" >"$TEMP_ROOT/rootfs-missing.out" 2>&1; then
    echo "ERROR: build-rootfs succeeded without userland binaries" >&2; exit 1
fi
grep -qx sentinel "$RBUILD/rootfs/sentinel"
grep -Fq 'required userland binary missing' "$TEMP_ROOT/rootfs-missing.out"

if PATH="$BIN:$PATH" bash "$SCRIPT_DIR/build-rootfs.sh" "$RBUILD" not-a-size >"$TEMP_ROOT/rootfs-size.out" 2>&1; then
    echo "ERROR: build-rootfs accepted a non-numeric image size" >&2; exit 1
fi
grep -qx sentinel "$RBUILD/rootfs/sentinel"

# Static guards: runtime-library copying must not silently skip ldd or
# unresolved libraries in either builder.
for f in build-rootfs.sh build-initramfs.sh; do
    grep -Fq 'unresolved shared libraries' "$SCRIPT_DIR/$f" || {
        echo "ERROR: $f no longer fails closed on unresolved libraries" >&2; exit 1; }
    if grep -Fq 'command -v ldd >/dev/null 2>&1 || return 0' "$SCRIPT_DIR/$f"; then
        echo "ERROR: $f silently skips runtime libraries without ldd" >&2; exit 1
    fi
done

echo "PASS: rootfs/initramfs builders validate before removal, fail closed on libraries/applets, and publish atomically."
