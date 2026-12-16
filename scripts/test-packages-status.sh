#!/usr/bin/env bash
# Fixture tests for awe-packages-status: real awepkg database state,
# honest missing/empty states, corrupt database fails closed.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-packages.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT
status="$repo_root/scripts/awe-packages-status.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { # root [extra args...] -> sets rc, out
    local root="$1"; shift
    set +e; out="$(sh "$status" --root "$root" "$@" 2>&1)"; rc=$?; set -e
}
mkdb() { mkdir -p "$tmp_root/$1/var/lib/awepkg"; echo "$tmp_root/$1/var/lib/awepkg"; }

sh -n "$status" || fail "status script has a POSIX sh syntax error"

# Missing database: honest NO-DATABASE, exit 3, no package claim.
mkdir -p "$tmp_root/nodb"
run "$tmp_root/nodb"
[ "$rc" -eq 3 ] || fail "missing-db exit $rc != 3"
case "$out" in *"NO-DATABASE"*"no installed packages can be confirmed"*) ;; *) fail "missing-db output: $out" ;; esac
run "$tmp_root/nodb" --json
[ "$rc" -eq 3 ] || fail "missing-db --json exit $rc != 3"
case "$out" in *'"status":"NO-DATABASE"'*'"count":null'*) ;; *) fail "missing-db json: $out" ;; esac

# Empty database: present and empty is a real, reportable state.
db="$(mkdb empty)"
run "$tmp_root/empty"
[ "$rc" -eq 0 ] || fail "empty-db exit $rc != 0"
case "$out" in *"OK: 0 packages installed"*) ;; *) fail "empty-db output: $out" ;; esac

# Populated database in awepkg's real format, including the shipped
# base-system shape (extra ARCH key, no .files) and an awepkg-installed
# package with a .files list. Description containing '=' is kept whole.
db="$(mkdb populated)"
printf 'PKG_NAME=base-system\nPKG_VER=0.1.0\nPKG_DESC=AWEOS Base Userspace\nARCH=x86_64\n' \
    > "$db/base-system.meta"
printf 'PKG_NAME=hello\nPKG_VER=1.2.3\nPKG_DESC=Demo = package\n' > "$db/hello.meta"
printf 'usr/bin/hello\nusr/share/hello/data.txt\n' > "$db/hello.files"
run "$tmp_root/populated"
[ "$rc" -eq 0 ] || fail "populated exit $rc != 0: $out"
case "$out" in *"OK: 2 package(s) installed"*) ;; *) fail "populated output: $out" ;; esac
case "$out" in *"base-system"*"0.1.0"*"no file list recorded"*) ;; *) fail "base-system line: $out" ;; esac
case "$out" in *"hello"*"1.2.3"*"Demo = package"*"2 file(s) recorded"*) ;; *) fail "hello line: $out" ;; esac
run "$tmp_root/populated" --json
[ "$rc" -eq 0 ] || fail "populated --json exit $rc != 0"
if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$out" > "$tmp_root/populated.json"
    python3 - "$tmp_root/populated.json" <<'PY' || fail "populated --json content wrong"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["tool"] == "awe-packages-status" and d["status"] == "OK" and d["count"] == 2
pkgs = {p["name"]: p for p in d["packages"]}
assert pkgs["base-system"] == {"name": "base-system", "version": "0.1.0",
                               "description": "AWEOS Base Userspace", "files": None}
assert pkgs["hello"]["files"] == 2 and pkgs["hello"]["description"] == "Demo = package"
assert d["problems"] == []
PY
fi

# Corrupt databases fail closed (exit 4, CORRUPT, never an OK count).
expect_corrupt() { # label root
    run "$2"
    [ "$rc" -eq 4 ] || fail "$1 exit $rc != 4: $out"
    case "$out" in *"CORRUPT:"*"refusing to report package state as authoritative"*) ;; *) fail "$1 output: $out" ;; esac
    case "$out" in *"OK:"*) fail "$1 claimed OK" ;; esac
}

db="$(mkdb corrupt-empty-meta)"; : > "$db/ghost.meta"
expect_corrupt "empty-meta" "$tmp_root/corrupt-empty-meta"

db="$(mkdb corrupt-no-ver)"; printf 'PKG_NAME=noversion\n' > "$db/noversion.meta"
expect_corrupt "missing-version" "$tmp_root/corrupt-no-ver"

db="$(mkdb corrupt-mismatch)"; printf 'PKG_NAME=other\nPKG_VER=1.0\n' > "$db/renamed.meta"
expect_corrupt "name-mismatch" "$tmp_root/corrupt-mismatch"

db="$(mkdb corrupt-unsafe)"; printf 'PKG_NAME=../evil\nPKG_VER=1.0\n' > "$db/evil.meta"
expect_corrupt "unsafe-name" "$tmp_root/corrupt-unsafe"

db="$(mkdb corrupt-dup)"; printf 'PKG_NAME=dup\nPKG_NAME=dup\nPKG_VER=1.0\n' > "$db/dup.meta"
expect_corrupt "duplicate-key" "$tmp_root/corrupt-dup"

db="$(mkdb corrupt-malformed)"; printf 'PKG_NAME=bad\nthis is not key value\nPKG_VER=1.0\n' > "$db/bad.meta"
expect_corrupt "malformed-line" "$tmp_root/corrupt-malformed"

db="$(mkdb corrupt-orphan)"; printf 'usr/bin/ghost\n' > "$db/ghost.files"
expect_corrupt "orphan-files" "$tmp_root/corrupt-orphan"

db="$(mkdb corrupt-traversal)"
printf 'PKG_NAME=evil\nPKG_VER=1.0\n' > "$db/evil.meta"
printf '../../etc/passwd\n' > "$db/evil.files"
expect_corrupt "traversal-files" "$tmp_root/corrupt-traversal"

db="$(mkdb corrupt-empty-files)"
printf 'PKG_NAME=hollow\nPKG_VER=1.0\n' > "$db/hollow.meta"
: > "$db/hollow.files"
expect_corrupt "empty-files" "$tmp_root/corrupt-empty-files"

db="$(mkdb corrupt-unknown)"; printf 'surprise\n' > "$db/README"
expect_corrupt "unknown-entry" "$tmp_root/corrupt-unknown"

mkdir -p "$tmp_root/corrupt-symlink-db/elsewhere" "$tmp_root/corrupt-symlink-db/var/lib"
ln -s "$tmp_root/corrupt-symlink-db/elsewhere" "$tmp_root/corrupt-symlink-db/var/lib/awepkg"
expect_corrupt "symlink-db" "$tmp_root/corrupt-symlink-db"

# One corrupt entry poisons the whole report: valid packages must not
# be presented as authoritative alongside corruption.
db="$(mkdb corrupt-mixed)"
printf 'PKG_NAME=good\nPKG_VER=1.0\n' > "$db/good.meta"
printf 'PKG_NAME=broken\n' > "$db/broken.meta"
expect_corrupt "mixed" "$tmp_root/corrupt-mixed"
run "$tmp_root/corrupt-mixed" --json
[ "$rc" -eq 4 ] || fail "mixed --json exit $rc != 4"
case "$out" in *'"status":"CORRUPT"'*'"count":null'*'"packages":[]'*) ;; *) fail "mixed json: $out" ;; esac

# Usage errors are exit 2, never silently ignored.
run "$tmp_root/empty" --bogus; [ "$rc" -eq 2 ] || fail "unknown arg exit $rc != 2"
set +e; out="$(sh "$status" --root 2>&1)"; rc=$?; set -e
[ "$rc" -eq 2 ] || fail "dangling --root exit $rc != 2"

# AWEOS_AWEPKG_ROOT (awepkg's own override) is honoured without --root.
set +e; out="$(AWEOS_AWEPKG_ROOT="$tmp_root/populated" sh "$status" 2>&1)"; rc=$?; set -e
[ "$rc" -eq 0 ] || fail "env-root exit $rc != 0: $out"
case "$out" in *"OK: 2 package(s)"*) ;; *) fail "env-root output: $out" ;; esac

echo "PASS: packages status reports real awepkg state (missing/empty/populated honest, corrupt database fails closed)."
