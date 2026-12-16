#!/usr/bin/env bash
# Guarded `make clean`: recursively remove the build directory, but only
# after proving the target really is a build tree. Fail closed on empty,
# root, home, repository, system, or otherwise unexpected paths, so a
# stray `make clean BUILD_DIR=/` (or an empty/relative override, or a
# symlink pointing somewhere dangerous) can never delete outside the
# build tree. The previous Makefile recipe was an unquoted, unguarded
# `rm -rf $(BUILD_DIR)`.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"

die() { echo "ERROR: refusing to clean: $*" >&2; exit 1; }

[ "$#" -eq 1 ] || die "expected exactly one BUILD_DIR argument, got $#"
BUILD_DIR="$1"

[ -n "${BUILD_DIR}" ] || die "BUILD_DIR is empty"
case "${BUILD_DIR}" in
    *$'\n'*|*$'\r'*) die "BUILD_DIR contains a newline: '${BUILD_DIR}'" ;;
esac

# Resolve to an absolute, lexically normalized path (relative paths are
# taken against the caller's working directory, matching make), so that
# spellings like `build/../scripts` or `/tmp/x/../../etc` are judged by
# where they actually point.
case "${BUILD_DIR}" in
    /*) ABS_PATH="${BUILD_DIR}" ;;
    *)  ABS_PATH="${PWD}/${BUILD_DIR}" ;;
esac

normalize_path() {
    local path="$1" part
    local -a parts=() out=()
    IFS='/' read -r -a parts <<< "${path}"
    for part in "${parts[@]}"; do
        case "${part}" in
            ''|.) ;;
            ..) [ "${#out[@]}" -eq 0 ] || unset 'out[${#out[@]}-1]' ;;
            *) out+=("${part}") ;;
        esac
    done
    if [ "${#out[@]}" -eq 0 ]; then
        printf '/\n'
    else
        printf '/%s\n' "$(IFS='/'; echo "${out[*]}")"
    fi
}
ABS_PATH="$(normalize_path "${ABS_PATH}")"

# If the target exists, resolve symlinks too and judge (and remove) the
# real path; a symlink named "build" must not smuggle in /etc or $HOME.
if [ -e "${ABS_PATH}" ] || [ -L "${ABS_PATH}" ]; then
    [ -d "${ABS_PATH}" ] || die "'${ABS_PATH}' exists and is not a directory"
    ABS_PATH="$(cd -- "${ABS_PATH}" && pwd -P)"
fi

# --- Guards -------------------------------------------------------------
case "${ABS_PATH}" in
    /) die "BUILD_DIR resolves to the filesystem root" ;;
    /bin|/boot|/dev|/etc|/home|/lib|/lib64|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var)
        die "BUILD_DIR resolves to the system directory '${ABS_PATH}'" ;;
esac
# Depth-1 paths (/build, /data, ...) are never a project build tree.
case "${ABS_PATH}" in
    /*/*) ;;
    *) die "BUILD_DIR '${ABS_PATH}' is a top-level directory, not a build tree" ;;
esac
if [ -n "${HOME:-}" ]; then
    HOME_ABS="$(normalize_path "${HOME}")"
    case "${HOME_ABS}" in
        "${ABS_PATH}"|"${ABS_PATH}"/*)
            die "BUILD_DIR '${ABS_PATH}' is \$HOME or an ancestor of it" ;;
    esac
fi
case "${REPO_ROOT}" in
    "${ABS_PATH}")
        die "BUILD_DIR '${ABS_PATH}' is the repository root" ;;
    "${ABS_PATH}"/*)
        die "BUILD_DIR '${ABS_PATH}' is an ancestor of the repository root" ;;
esac
case "${ABS_PATH}" in
    "${REPO_ROOT}"/*)
        # Inside the repository only the gitignored build trees may be
        # removed wholesale; never scripts/, docs/, src/, ... and never
        # a nested path that could be a source subdirectory.
        rel="${ABS_PATH#"${REPO_ROOT}"/}"
        case "${rel}" in
            build|out|target) ;;
            *) die "BUILD_DIR '${ABS_PATH}' is inside the repository but is not build/, out/, or target/" ;;
        esac
        ;;
    *)
        # Outside the repository the directory must at least be named
        # like a build tree (build, aweos-build, build-x86_64, out,
        # target, ...). Anything else is treated as user data.
        base="${ABS_PATH##*/}"
        case "${base}" in
            build|build-*|build_*|*-build|*_build|out|*-out|target) ;;
            *) die "BUILD_DIR '${ABS_PATH}' does not look like a build tree (name it e.g. 'build' or 'aweos-build')" ;;
        esac
        ;;
esac

if [ ! -e "${ABS_PATH}" ]; then
    echo "Nothing to clean: ${ABS_PATH} does not exist."
    exit 0
fi

rm -rf -- "${ABS_PATH}"
echo "Removed build directory ${ABS_PATH}."
