#!/usr/bin/env bash
# Compile and run the shared C core (src/core) and updater (src/updater)
# unit-test suites via their existing per-suite runners.
#
# Until 2026-12-31 these runners existed but were invoked by nothing: the
# archive, boot-mode, updater and core suites were untested dead code. This
# wrapper wires them into "make test-shell" and therefore into CI. On a host
# without a C compiler it defers with a NOTE so cheap checks still pass
# (same contract as scripts/test-aosin-c.sh).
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
    echo "NOTE: no C compiler (cc/gcc/clang) available; core/updater C tests deferred to CI."
    exit 0
fi

cd "$repo_root" || { echo "FAIL: cannot enter repository root" >&2; exit 1; }

status=0
for runner in \
    src/core/tests/run_core_tests.sh \
    src/core/tests/run_archive_tests.sh \
    src/core/tests/run_boot_mode_tests.sh \
    src/updater/tests/run_updater_tests.sh; do
    echo "Running $runner (CC=$CC)..."
    if ! CC="$CC" bash "$runner"; then
        echo "FAIL: $runner" >&2
        status=1
    fi
done

if [ "$status" -ne 0 ]; then
    echo "FAIL: core/updater C test suites failed" >&2
    exit 1
fi

echo "PASS: core/updater C test suites"
