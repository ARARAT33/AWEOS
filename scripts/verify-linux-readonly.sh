#!/bin/bash
set -euo pipefail

LINUX_DIR="linux"

if [ ! -d "${LINUX_DIR}" ]; then
    echo "ERROR: ${LINUX_DIR} directory does not exist!" >&2
    exit 1
fi

if [ ! -f "${LINUX_DIR}/Makefile" ] || [ ! -s "${LINUX_DIR}/Makefile" ]; then
    echo "ERROR: ${LINUX_DIR}/Makefile does not exist or is empty!" >&2
    exit 1
fi

# Fail closed on states where `git status` would vacuously pass:
# - skip-worktree / assume-unchanged bits hide real modifications;
# - sparse checkout leaves tracked files absent, so nothing was checked.
# `git ls-files -v` tags: S = skip-worktree, lowercase = assume-unchanged.
HIDDEN_FILES=$(git ls-files -v -- "${LINUX_DIR}" | grep -E '^(S|[a-z]) ' || true)
if [ -n "${HIDDEN_FILES}" ]; then
    echo "ERROR: /linux files hidden from git status (skip-worktree/assume-unchanged):" >&2
    echo "${HIDDEN_FILES}" >&2
    exit 1
fi

TRACKED_COUNT=0
MISSING_FILES=""
while IFS= read -r tracked; do
    TRACKED_COUNT=$((TRACKED_COUNT + 1))
    if [ ! -e "${tracked}" ]; then
        MISSING_FILES="${MISSING_FILES}${tracked}
"
    fi
done < <(git ls-files -- "${LINUX_DIR}")
if [ "${TRACKED_COUNT}" -eq 0 ]; then
    echo "ERROR: no tracked files under ${LINUX_DIR}/; nothing was verified." >&2
    exit 1
fi
if [ -n "${MISSING_FILES}" ]; then
    echo "ERROR: tracked /linux files missing from working tree (sparse checkout?):" >&2
    echo "${MISSING_FILES}" >&2
    exit 1
fi

# Check git status for linux directory
MODIFIED_FILES=$(git status --porcelain -- "${LINUX_DIR}")
if [ -n "${MODIFIED_FILES}" ]; then
    echo "ERROR: /linux source directory has been modified!" >&2
    echo "${MODIFIED_FILES}" >&2
    exit 1
fi

echo "/linux: UNMODIFIED (${TRACKED_COUNT} tracked files present, read-only integrity check PASSED)"
