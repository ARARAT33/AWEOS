#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TMP_DIR"' EXIT

CC_BIN="${CC:-cc}"
command -v "$CC_BIN" >/dev/null 2>&1 || {
    echo "ERROR: C compiler '$CC_BIN' is required for core unit tests" >&2
    exit 1
}

"$CC_BIN" \
    -std=c11 -Wall -Wextra -Werror \
    -I "$REPO_ROOT/src/core" \
    "$REPO_ROOT/src/core/storage.c" \
    "$REPO_ROOT/src/core/transaction.c" \
    "$REPO_ROOT/src/core/archive.c" \
    "$REPO_ROOT/src/core/iso_verify.c" \
    "$REPO_ROOT/src/core/logging.c" \
    "$SCRIPT_DIR/test_core.c" \
    -o "$TMP_DIR/test_core"

"$TMP_DIR/test_core"
