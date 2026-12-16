#!/usr/bin/env bash
# Regression tests for the Makefile atomic-finalize and clean guards:
#  - finalize-rootfs.sh validates inputs before touching anything,
#    builds rootfs.img to a temp file, and publishes by rename only on
#    success (a failed finalize preserves the previous image and leaks
#    no temp file);
#  - clean-build-dir.sh refuses empty/root/home/repository/system and
#    otherwise unexpected paths, while still removing a real build tree;
#  - the Makefile routes finalize-rootfs/clean through those scripts
#    (no in-place `rm -f $(ROOTFS_IMG)`, no unguarded `rm -rf`).
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aweos-makefile-guards-test.XXXXXX")"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT

fail() { echo "ERROR: $*" >&2; exit 1; }

# --- Makefile wiring ----------------------------------------------------
grep -Fq 'bash ./scripts/finalize-rootfs.sh "$(BUILD_DIR)"' "${REPO_ROOT}/Makefile" \
    || fail "Makefile finalize-rootfs does not call scripts/finalize-rootfs.sh"
grep -Fq 'bash ./scripts/clean-build-dir.sh "$(BUILD_DIR)"' "${REPO_ROOT}/Makefile" \
    || fail "Makefile clean does not call scripts/clean-build-dir.sh"
if grep -Eq 'rm -rf[[:space:]]+\$\(BUILD_DIR\)' "${REPO_ROOT}/Makefile"; then
    fail "Makefile still has an unguarded rm -rf of BUILD_DIR"
fi
if grep -Eq 'rm -f[[:space:]]+"?\$\(ROOTFS_IMG\)' "${REPO_ROOT}/Makefile"; then
    fail "Makefile still deletes ROOTFS_IMG before rebuilding it"
fi

# --- finalize-rootfs: failure preserves the previous image --------------
BUILD="${TEMP_ROOT}/build"
BIN="${TEMP_ROOT}/bin"
BOOTLOADER="${TEMP_ROOT}/Bootloader"
mkdir -p "${BUILD}/rootfs/usr/bin" "${BIN}" "${BOOTLOADER}"
printf 'kernel\n' > "${TEMP_ROOT}/bzImage"
printf 'initramfs\n' > "${BUILD}/aweos-initramfs.cpio.gz"
printf 'bios\n' > "${BOOTLOADER}/limine-bios.sys"
printf 'efi\n' > "${BOOTLOADER}/BOOTX64.EFI"
printf '#!/bin/sh\nexit 0\n' > "${BIN}/limine"
chmod +x "${BIN}/limine"
printf 'previous good rootfs image\n' > "${BUILD}/rootfs.img"

cat > "${BIN}/mke2fs" <<'EOF'
#!/bin/sh
# Last argument is the image being created.
for last; do :; done
[ -n "${MKE2FS_FAIL:-}" ] && exit 1
printf 'finalized image\n' >> "$last"
exit 0
EOF
chmod +x "${BIN}/mke2fs"

run_finalize() {
    PATH="${BIN}:${PATH}" AWEOS_FINALIZE_ROOTFS_SIZE_MB=1 \
        bash "${SCRIPT_DIR}/finalize-rootfs.sh" \
        "${BUILD}" "${TEMP_ROOT}/bzImage" "${BUILD}/aweos-initramfs.cpio.gz" \
        "${BOOTLOADER}" "${BIN}/limine"
}

# Failing mke2fs: previous image untouched, no temp image leaked.
if MKE2FS_FAIL=1 run_finalize >"${TEMP_ROOT}/finalize-fail.out" 2>&1; then
    fail "finalize-rootfs accepted a failing mke2fs"
fi
grep -qx 'previous good rootfs image' "${BUILD}/rootfs.img" \
    || fail "failed finalize destroyed/replaced the previous rootfs.img"
if compgen -G "${BUILD}/.rootfs.img.finalize.*" >/dev/null; then
    fail "failed finalize left a temporary rootfs image behind"
fi

# Missing input: fail before touching the image or staging boot files.
rm -f "${BUILD}/rootfs/boot/bzImage"
if PATH="${BIN}:${PATH}" bash "${SCRIPT_DIR}/finalize-rootfs.sh" \
        "${BUILD}" "${TEMP_ROOT}/no-such-bzImage" \
        "${BUILD}/aweos-initramfs.cpio.gz" "${BOOTLOADER}" "${BIN}/limine" \
        >"${TEMP_ROOT}/finalize-missing.out" 2>&1; then
    fail "finalize-rootfs accepted a missing bzImage"
fi
grep -qx 'previous good rootfs image' "${BUILD}/rootfs.img" \
    || fail "missing-input finalize touched the previous rootfs.img"
[ ! -e "${BUILD}/rootfs/boot/bzImage" ] \
    || fail "missing-input finalize staged boot files before validating"

# Missing limine: fail closed, previous image untouched.
if PATH="${BIN}:${PATH}" bash "${SCRIPT_DIR}/finalize-rootfs.sh" \
        "${BUILD}" "${TEMP_ROOT}/bzImage" \
        "${BUILD}/aweos-initramfs.cpio.gz" "${BOOTLOADER}" "" \
        >"${TEMP_ROOT}/finalize-nolimine.out" 2>&1; then
    fail "finalize-rootfs accepted a missing limine tool"
fi
grep -qx 'previous good rootfs image' "${BUILD}/rootfs.img" \
    || fail "no-limine finalize touched the previous rootfs.img"

# Success: image is published, boot files staged, limine executable.
run_finalize >/dev/null
grep -q 'finalized image' "${BUILD}/rootfs.img" \
    || fail "successful finalize did not publish the new rootfs.img"
grep -qx 'kernel' "${BUILD}/rootfs/boot/bzImage" \
    || fail "finalize did not stage bzImage into the rootfs tree"
[ -x "${BUILD}/rootfs/usr/bin/limine" ] \
    || fail "finalize did not install an executable limine into the rootfs tree"
if compgen -G "${BUILD}/.rootfs.img.finalize.*" >/dev/null; then
    fail "successful finalize left a temporary rootfs image behind"
fi
if compgen -G "${BUILD}/rootfs/boot/*.aweos-tmp.*" >/dev/null; then
    fail "finalize left staged temporary boot files behind"
fi

# --- clean-build-dir: dangerous paths refused, build tree removed -------
expect_refused() {
    local target="$1" label="$2"
    # Run from the fixture root so relative targets (".", "..") resolve
    # deterministically inside the fixture, never in the caller's tree.
    if (cd "${TEMP_ROOT}" && bash "${SCRIPT_DIR}/clean-build-dir.sh" "${target}") \
            >"${TEMP_ROOT}/clean-refused.out" 2>&1; then
        fail "clean-build-dir accepted dangerous path (${label}): '${target}'"
    fi
    grep -q 'refusing to clean' "${TEMP_ROOT}/clean-refused.out" \
        || fail "clean-build-dir refusal for ${label} gave no reason"
}

expect_refused "" "empty"
expect_refused "/" "root"
expect_refused "." "dot"
expect_refused ".." "dotdot"
expect_refused "/etc" "system dir"
expect_refused "/tmp" "system dir"
expect_refused "${HOME}" "home"
expect_refused "${REPO_ROOT}" "repository root"
expect_refused "$(dirname -- "${REPO_ROOT}")" "repository ancestor"
expect_refused "${REPO_ROOT}/scripts" "repository source dir"
expect_refused "${TEMP_ROOT}/documents" "unexpected name"
expect_refused "${TEMP_ROOT}/build/../../etc" "dotdot escape to /etc"

# A symlink named like a build tree pointing at user data is refused by
# its resolved target, and the target survives.
mkdir -p "${TEMP_ROOT}/precious"
printf 'keep me\n' > "${TEMP_ROOT}/precious/data.txt"
ln -s "${TEMP_ROOT}/precious" "${TEMP_ROOT}/build-link"
expect_refused "${TEMP_ROOT}/build-link" "symlink to non-build dir"
grep -qx 'keep me' "${TEMP_ROOT}/precious/data.txt" \
    || fail "clean-build-dir deleted through a symlink"

# A real build tree (including via a path with spaces) is removed, and
# cleaning a nonexistent build tree is a no-op success.
mkdir -p "${TEMP_ROOT}/my build/output"
printf 'artifact\n' > "${TEMP_ROOT}/my build/output/file"
# Basename "my build" is not a build-tree name; use a nested build dir.
mkdir -p "${TEMP_ROOT}/my build/build"
printf 'artifact\n' > "${TEMP_ROOT}/my build/build/file"
bash "${SCRIPT_DIR}/clean-build-dir.sh" "${TEMP_ROOT}/my build/build" >/dev/null
[ ! -e "${TEMP_ROOT}/my build/build" ] \
    || fail "clean-build-dir did not remove a real build tree"
[ -e "${TEMP_ROOT}/my build/output/file" ] \
    || fail "clean-build-dir removed files outside the build tree"
bash "${SCRIPT_DIR}/clean-build-dir.sh" "${TEMP_ROOT}/build" >/dev/null

# End-to-end through make: dangerous BUILD_DIR refused, build tree cleaned.
if make -C "${REPO_ROOT}" clean BUILD_DIR=/ >"${TEMP_ROOT}/make-clean-root.out" 2>&1; then
    fail "make clean BUILD_DIR=/ was not refused"
fi
mkdir -p "${TEMP_ROOT}/e2e/build"
printf 'artifact\n' > "${TEMP_ROOT}/e2e/build/file"
make -C "${REPO_ROOT}" clean BUILD_DIR="${TEMP_ROOT}/e2e/build" >/dev/null
[ ! -e "${TEMP_ROOT}/e2e/build" ] \
    || fail "make clean did not remove the build tree"

echo "PASS: finalize-rootfs publishes atomically and preserves the prior image on failure; clean refuses dangerous paths and removes only build trees."
