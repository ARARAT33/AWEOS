#!/bin/bash
# Fixture tests for verify-linux-readonly.sh fail-closed behavior.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
cd "${TMP}"
git init -q .
git config user.email test@local; git config user.name test
mkdir -p linux
printf 'all:\n\t@true\n' > linux/Makefile
echo source > linux/main.c
git add linux && git commit -qm fixture
cp "${SCRIPT_DIR}/verify-linux-readonly.sh" ./verify.sh

fail=0
expect() { # name expected_rc
    bash ./verify.sh >/dev/null 2>&1; rc=$?
    if [ "${rc}" -ne "$2" ]; then echo "FAIL: $1 (rc=${rc}, want $2)"; fail=1;
    else echo "ok: $1"; fi
}
expect "clean tree passes" 0
echo tamper >> linux/main.c
expect "modified tracked file fails" 1
git checkout -q -- linux/main.c
git update-index --skip-worktree linux/main.c
echo tamper >> linux/main.c
expect "skip-worktree hidden modification fails" 1
git update-index --no-skip-worktree linux/main.c
git checkout -q -- linux/main.c
rm linux/main.c
expect "missing tracked file fails" 1
git checkout -q -- linux/main.c
expect "restored tree passes" 0
exit "${fail}"
