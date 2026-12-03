#!/bin/bash
set -euo pipefail

BUILD_DIR="${1:-build}"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

[ -d "${ROOTFS_DIR}" ] || fail "rootfs directory is missing: ${ROOTFS_DIR}"

for required_dir in bin dev etc home proc root run sbin sys tmp usr/bin usr/lib usr/share/applications var/log; do
    [ -d "${ROOTFS_DIR}/${required_dir}" ] || fail "required rootfs directory is missing: /${required_dir}"
done

for required_file in \
    etc/passwd \
    etc/group \
    etc/shadow \
    etc/os-release \
    etc/aweos/config \
    etc/aweui/config.toml \
    sbin/init \
    usr/share/wayland-sessions/ayui.desktop \
    usr/bin/aweui; do
    [ -s "${ROOTFS_DIR}/${required_file}" ] || fail "required rootfs file is missing or empty: /${required_file}"
done

[ -x "${ROOTFS_DIR}/sbin/init" ] || fail "/sbin/init is not executable"
[ -x "${ROOTFS_DIR}/bin/busybox" ] || fail "/bin/busybox is not executable"

# A file can exist and still fail execve(2) with ENOENT when its PT_INTERP
# loader is absent from the target rootfs. Check every installed ELF program,
# not just the path of the desktop executable.
command -v readelf >/dev/null 2>&1 || fail "readelf is required for ELF interpreter validation"
command -v readlink >/dev/null 2>&1 || fail "readlink is required for ELF interpreter validation"

for search_dir in "$ROOTFS_DIR/bin" "$ROOTFS_DIR/sbin" "$ROOTFS_DIR/usr/bin" "$ROOTFS_DIR/usr/sbin"; do
    [ -d "$search_dir" ] || continue
    while IFS= read -r -d '' executable; do
        if ! readelf -h "$executable" >/dev/null 2>&1; then
            continue
        fi

        if ! bash "${SCRIPT_DIR}/check-x86-64-baseline-isa.sh" "$executable"; then
            fail "executable violates the x86-64 baseline ISA: $executable"
        fi

        interpreter="$(LC_ALL=C readelf -l "$executable" | sed -n 's/.*Requesting program interpreter: \(.*\)]/\1/p')"
        [ -n "$interpreter" ] || continue

        case "$interpreter" in
            /*) ;;
            *) fail "ELF interpreter path is not absolute: $interpreter (required by $executable)" ;;
        esac
        case "/$interpreter/" in
            *"/../"*) fail "unsafe ELF interpreter path: $interpreter (required by $executable)" ;;
        esac

        interpreter_file="$ROOTFS_DIR$interpreter"
        if [ -L "$interpreter_file" ]; then
            link_target="$(readlink "$interpreter_file")"
            if [[ "$link_target" = /* ]]; then
                resolved_interpreter="$ROOTFS_DIR$link_target"
            else
                resolved_interpreter="$(dirname "$interpreter_file")/$link_target"
            fi
        else
            resolved_interpreter="$interpreter_file"
        fi

        [ -f "$resolved_interpreter" ] && [ -x "$resolved_interpreter" ] || \
            fail "ELF interpreter is missing or not executable: $interpreter (required by $executable)"
    done < <(find "$search_dir" -type f -perm /111 -print0)
done
awk -F: 'BEGIN { ok=0 } $1 == "aweos" && $3 == "1000" { ok=1 } END { exit ok ? 0 : 1 }' "${ROOTFS_DIR}/etc/passwd" \
    || fail "the aweos user with UID 1000 is missing from /etc/passwd"

awk -F: 'BEGIN { ok=0 } $1 == "aweos" && $3 == "1000" { ok=1 } END { exit ok ? 0 : 1 }' "${ROOTFS_DIR}/etc/group" \
    || fail "the aweos group with GID 1000 is missing from /etc/group"

if grep -q 'Exec=/usr/bin/aweui$' "${ROOTFS_DIR}/usr/share/wayland-sessions/ayui.desktop"; then
    :
else
    fail "AYUI Wayland session does not launch /usr/bin/aweui"
fi

echo "AWEOS rootfs layout validation passed: ${ROOTFS_DIR}"
