#!/usr/bin/env bash
# Regression: awepkg must fail closed on unsafe packages and paths.
# Exercises the real scripts/awepkg.sh with isolated DB/target directories.
# Note: scripts are tracked without the executable bit, so awepkg is invoked
# through Bash, consistent with the rest of the suite.
set -euo pipefail

cd "$(dirname "$0")/.."
AWEPKG=./scripts/awepkg.sh

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "PASS: $1"; }

WORK=$(mktemp -d 2>/dev/null || echo "$PWD/awepkg-test-work.$$")
rm -rf "$WORK"; mkdir -p "$WORK"

awepkg() {
    # usage: awepkg [--allow-unsigned] <awepkg args...>
    local allow=0
    if [ "${1:-}" = "--allow-unsigned" ]; then allow=1; shift; fi
    AWEOS_PKG_DB_DIR="$WORK/db" AWEOS_PKG_TARGET_ROOT="$WORK/target" \
        AWEOS_PKG_TMPDIR="$WORK/tmp" AWEOS_PKG_ALLOW_UNSIGNED=$allow \
        AWEOS_PKG_TAR="${AWEOS_TEST_TAR:-tar}" bash "$AWEPKG" "$@" 2>"$WORK/stderr"
}

WORK_DB="$WORK/db"
WORK_TARGET="$WORK/target"
mkdir -p "$WORK_DB" "$WORK_TARGET" "$WORK/tmp"

# --- fixture builders --------------------------------------------------------
make_pkg() { # $1=archive  $2=name  $3=version  $4=payload-relative-file  $5=payload-content
    local archive="$1" name="$2" ver="$3" file="$4" content="$5"
    local stage="$WORK/stage.$$"
    rm -rf "$stage"; mkdir -p "$stage/root/$(dirname "$file")"
    printf '%s\n' "$content" > "$stage/root/$file"
    printf 'PKG_NAME=%s\nPKG_VER=%s\nPKG_DESC=fixture\n' "$name" "$ver" > "$stage/manifest.meta"
    (cd "$stage" && ${AWEOS_TEST_TAR:-tar} -czf "$archive" manifest.meta root)
    rm -rf "$stage"
}

make_evil_name_pkg() { # manifest PKG_NAME contains traversal
    local archive="$1"
    local stage="$WORK/stage_evil_name.$$"
    rm -rf "$stage"; mkdir -p "$stage/root"
    printf 'hello\n' > "$stage/root/marker.txt"
    printf 'PKG_NAME=../escape\nPKG_VER=1.0\n' > "$stage/manifest.meta"
    (cd "$stage" && ${AWEOS_TEST_TAR:-tar} -czf "$archive" manifest.meta root)
    rm -rf "$stage"
}

make_traversal_archive() { # extra top-level member after tar path normalization
    local archive="$1"
    local stage="$WORK/stage_trav.$$"
    rm -rf "$stage"; mkdir -p "$stage/root" "$WORK/outside"
    printf 'evil\n' > "$WORK/outside/escaped.sh"
    printf 'PKG_NAME=sneaky\nPKG_VER=1.0\n' > "$stage/manifest.meta"
    # The member is genuinely outside the package root. Do not fall back to a
    # harmless archive if fixture creation fails.
    (cd "$stage" && ${AWEOS_TEST_TAR:-tar} -czf "$archive" manifest.meta root ../outside/escaped.sh) || \
        fail "could not create traversal archive fixture"
    ${AWEOS_TEST_TAR:-tar} -tzf "$archive" | grep -qx 'outside/escaped.sh' || \
        fail "tar traversal fixture did not retain the unexpected member"
    rm -rf "$stage"
}

make_traversal_directory_archive() { # extra top-level directory after normalization
    local archive="$1"
    local stage="$WORK/stage_trav_dir.$$"
    rm -rf "$stage"; mkdir -p "$stage/root" "$WORK/outside/empty"
    printf 'PKG_NAME=sneakydir\nPKG_VER=1.0\n' > "$stage/manifest.meta"
    (cd "$stage" && ${AWEOS_TEST_TAR:-tar} -czf "$archive" manifest.meta root ../outside/empty) || \
        fail "could not create traversal directory fixture"
    ${AWEOS_TEST_TAR:-tar} -tzf "$archive" | grep -qx 'outside/empty/' || \
        fail "tar traversal directory fixture did not retain the unexpected member"
    rm -rf "$stage"
}

make_symlink_root_pkg() { # root/ must not redirect package reads outside extraction
    local archive="$1"
    local stage="$WORK/stage_symlink.$$"
    rm -rf "$stage"; mkdir -p "$stage" "$WORK/outside"
    printf 'sensitive fixture\n' > "$WORK/outside/marker.txt"
    printf 'PKG_NAME=symlinkroot\nPKG_VER=1.0\n' > "$stage/manifest.meta"
    ln -s "$WORK/outside" "$stage/root"
    (cd "$stage" && ${AWEOS_TEST_TAR:-tar} -czf "$archive" manifest.meta root) || \
        fail "could not create symlink-root fixture"
    rm -rf "$stage"
}

make_hardlink_pkg() { # hard links are unsupported and may target outside files
    local archive="$1"
    local stage="$WORK/stage_hardlink.$$"
    rm -rf "$stage"; mkdir -p "$stage/root/usr/share"
    printf 'PKG_NAME=hardlinked\nPKG_VER=1.0\n' > "$stage/manifest.meta"
    printf 'hard link fixture\n' > "$stage/root/usr/share/first.txt"
    ln "$stage/root/usr/share/first.txt" "$stage/root/usr/share/second.txt"
    (cd "$stage" && ${AWEOS_TEST_TAR:-tar} -czf "$archive" manifest.meta root) || \
        fail "could not create hardlink fixture"
    rm -rf "$stage"
}

# --- 1. unsigned installs are refused by default ------------------------------
make_pkg "$WORK/good.awe" demo 1.0 usr/share/demo.txt "demo payload"
if awepkg install "$WORK/good.awe"; then
    fail "unsigned install was allowed without AWEOS_PKG_ALLOW_UNSIGNED=1"
fi
[ ! -f "$WORK_DB/demo.meta" ] || fail "unsigned install wrote metadata"
pass "unsigned package install is refused by default"

# --- 2. valid explicit-override install lands at the exact path ---------------
awepkg --allow-unsigned install "$WORK/good.awe"
[ -f "$WORK_TARGET/usr/share/demo.txt" ] || fail "valid payload file missing after install"
grep -q "demo payload" "$WORK_TARGET/usr/share/demo.txt" || fail "payload content mismatch"
grep -q "^PKG_NAME=demo$" "$WORK_DB/demo.meta" || fail "metadata not recorded"
grep -q "^usr/share/demo.txt$" "$WORK_DB/demo.files" || fail "file list missing payload path"
pass "explicit-override install of a well-formed package succeeds"

# --- 3. traversal package names are rejected ---------------------------------
make_evil_name_pkg "$WORK/evilname.awe"
if awepkg --allow-unsigned install "$WORK/evilname.awe"; then
    fail "package with traversal PKG_NAME was installed"
fi
ESCAPED=$(find "$WORK_TARGET" "$WORK_DB" -name 'escape.*' 2>/dev/null || true)
[ -z "$ESCAPED" ] || fail "traversal package name escaped the database"
pass "package names containing path traversal are rejected"

# --- 4. archive members outside the package root are rejected -----------------
make_traversal_archive "$WORK/traversal.awe"
if awepkg --allow-unsigned install "$WORK/traversal.awe"; then
    fail "archive with an unexpected outside member was installed"
fi
[ ! -f "$WORK_DB/sneaky.meta" ] || fail "unexpected archive member wrote package metadata"
[ ! -e "$WORK/tmp/outside/escaped.sh" ] || fail "unexpected archive member was extracted"
pass "archives with unexpected top-level files are rejected before extraction"

# --- 4b. directory entries are validated too ----------------------------------
make_traversal_directory_archive "$WORK/traversal-dir.awe"
if awepkg --allow-unsigned install "$WORK/traversal-dir.awe"; then
    fail "archive with an unexpected outside directory was installed"
fi
[ ! -f "$WORK_DB/sneakydir.meta" ] || fail "unexpected directory entry wrote package metadata"
[ ! -e "$WORK/tmp/outside/empty" ] || fail "unexpected directory entry was extracted"
pass "unexpected directory entries are rejected before extraction"

# --- 4c. root/ symlinks cannot redirect package reads --------------------------
make_symlink_root_pkg "$WORK/symlink-root.awe"
if awepkg --allow-unsigned install "$WORK/symlink-root.awe"; then
    fail "package with a symlink root was installed"
fi
[ ! -f "$WORK_TARGET/marker.txt" ] || fail "symlink root caused external files to be copied"
[ ! -f "$WORK_DB/symlinkroot.meta" ] || fail "symlink-root package metadata was recorded"
pass "symlink and special-file entries are rejected before payload inspection"

# --- 4d. hard links are rejected -----------------------------------------------
make_hardlink_pkg "$WORK/hardlink.awe"
if awepkg --allow-unsigned install "$WORK/hardlink.awe"; then
    fail "package containing hard links was installed"
fi
[ ! -f "$WORK_DB/hardlinked.meta" ] || fail "hardlink package metadata was recorded"
pass "hard links are rejected before package payload inspection"

# --- 5. removal refuses forbidden recorded paths ------------------------------
printf 'etc/passwd\n' > "$WORK_DB/demo.files"
if awepkg remove demo; then
    fail "removal with forbidden recorded path succeeded"
fi
[ -f "$WORK_DB/demo.meta" ] || fail "removal failure deleted package metadata"
pass "removal aborts when the recorded file list contains forbidden paths"

# --- 6. removal refuses absolute or '..' recorded paths -----------------------
printf '/usr/share/demo.txt\n' > "$WORK_DB/demo.files"
if awepkg remove demo; then
    fail "removal with absolute recorded path succeeded"
fi
printf 'usr/../../etc/shadow\n' > "$WORK_DB/demo.files"
if awepkg remove demo; then
    fail "removal with '..' recorded path succeeded"
fi
pass "removal refuses absolute and traversal recorded paths"

# --- 7. clean removal still works ---------------------------------------------
printf 'usr/share/demo.txt\n' > "$WORK_DB/demo.files"
awepkg remove demo
[ ! -f "$WORK_TARGET/usr/share/demo.txt" ] || fail "recorded file was not removed"
[ ! -f "$WORK_DB/demo.meta" ] || fail "metadata not removed"
pass "clean removal of a validated package succeeds"

rm -rf "$WORK"
exit 0
