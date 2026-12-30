#!/usr/bin/env bash
# Compile and run the AOSIN C unit tests (src/aosin/tests/test_aosin.c).
#
# This brings the AOSIN C core (package create/inspect/install/remove and the
# installed-package registry) under real compilation and execution, instead of
# being shipped untested. Runs in CI wherever a C compiler exists; on a host
# without one it defers with a NOTE so the cheap checks still pass.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"

CC="${AWEOS_CC:-}"
if [ -z "$CC" ]; then
    for candidate in cc gcc clang; do
        if command -v "$candidate" >/dev/null 2>&1; then
            CC="$candidate"
            break
        fi
    done
fi

if [ -z "$CC" ]; then
    echo "NOTE: no C compiler (cc/gcc/clang) available; AOSIN C tests deferred to CI."
    exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/aweos-aosin-test.XXXXXX" 2>/dev/null || { mkdir -p "${TMPDIR:-/tmp}/aweos-aosin-test.$$"; echo "${TMPDIR:-/tmp}/aweos-aosin-test.$$"; })"
cleanup() { rm -rf -- "$work"; }
trap cleanup EXIT

cd "$repo_root" || { echo "FAIL: cannot enter repository root" >&2; exit 1; }

echo "Building AOSIN C tests with $CC..."
if ! "$CC" -std=c11 -Wall -Wextra \
    -o "$work/test_aosin" \
    src/aosin/aosin_core.c \
    src/aosin/tests/test_aosin.c; then
    echo "FAIL: AOSIN C test build failed" >&2
    exit 1
fi

mkdir -p "$work/run/build"
cd "$work/run" || { echo "FAIL: cannot enter test workdir" >&2; exit 1; }
if ! "$work/test_aosin"; then
    echo "FAIL: AOSIN C unit tests failed" >&2
    exit 1
fi

echo "PASS: AOSIN C package and registry tests"
