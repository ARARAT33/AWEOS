#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

BUILD_DIR="${1:-build}"
ISO_PATH="${BUILD_DIR}/AWEOS-x86_64.iso"
BIOS_LOG="${BUILD_DIR}/qemu-bios.log"
UEFI_LOG="${BUILD_DIR}/qemu-uefi.log"
TARGET_MODE="${2:-all}"

case "${TARGET_MODE}" in
    all|bios|uefi) ;;
    *) echo "ERROR: unsupported QEMU target mode: ${TARGET_MODE}" >&2; exit 1 ;;
esac

test -s "${ISO_PATH}" || { echo "ERROR: ISO not found at ${ISO_PATH}" >&2; exit 1; }

echo "=========================================="
echo "AWEOS QEMU boot verification"
echo "=========================================="

# Emit the last serial-log lines as GitHub error annotations so the concrete
# failure is readable on the workflow run page without an authenticated session.
annotate_log_tail() {
    local logfile="$1" label="$2"
    [ -f "${logfile}" ] || return 0
    tail -n 8 "${logfile}" | while IFS= read -r line; do
        [ -n "${line}" ] || continue
        echo "::error::AWEOS ${label} diagnostic tail: ${line}"
    done
}

# Emit the FIRST faulting events from the emulator debug trace. A triple fault
# makes QEMU print a full register dump, so a tail-only view drowns the root
# cause in reset noise. The first exception record carries the
# faulting vector and RIP, and the first CPU-reset record carries the EIP at
# reset; annotating those first records keeps the diagnosis fail-closed.
annotate_first_fault() {
    local debuglog="$1" label="$2"
    [ -f "${debuglog}" ] || return 0

    # QEMU's -d int stream also contains ordinary hardware IRQs. Only pair
    # a check_exception record with its following v= record so the first
    # reported location is a CPU exception, not a timer/device interrupt.
    local first_exceptions
    first_exceptions="$(awk '
        /check_exception old:/ { pending = $0; next }
        pending != "" && /v=[0-9a-fA-F]+/ {
            print pending
            print $0
            pending = ""
            count++
            if (count >= 5) exit
        }
    ' "${debuglog}" | cut -c1-200 || true)"
    if [ -n "${first_exceptions}" ]; then
        while IFS= read -r line; do
            [ -n "${line}" ] || continue
            echo "::error::AWEOS ${label} first faulting record: ${line}"
        done <<< "${first_exceptions}"
    else
        echo "::error::AWEOS ${label} first-fault scan found no interrupt/exception records in the debug trace."
    fi

    local first_reset
    first_reset="$(grep -m 2 -E 'CPU Reset.*EIP=' "${debuglog}" | cut -c1-200 || true)"
    if [ -n "${first_reset}" ]; then
        while IFS= read -r line; do
            [ -n "${line}" ] || continue
            echo "::error::AWEOS ${label} first reset record: ${line}"
        done <<< "${first_reset}"
    fi
}

# Attribute the TERMINAL (fatal) CPU exception to a kernel symbol using the
# built kernel's System.map. Early boot legitimately takes many handled page
# faults, so the first exception record is usually benign and the fatal fault
# is only visible at the end of the trace. This is best-effort annotation: it
# never changes the test result, but it must be explicit when it cannot run.
annotate_terminal_fault() {
    local debuglog="$1" label="$2"
    local symbol_map="${BUILD_DIR}/linux-x86_64/System.map"
    [ -f "${debuglog}" ] || return 0
    if [ ! -s "${symbol_map}" ]; then
        echo "::error::AWEOS ${label} terminal-fault symbol attribution skipped: ${symbol_map} is missing."
        return 0
    fi
    local attribution
    attribution="$(bash "${SCRIPT_DIR}/attribute-fault-rip.sh" "${debuglog}" "${symbol_map}" "${label}" 2>&1 || true)"
    if [ -n "${attribution}" ]; then
        while IFS= read -r line; do
            [ -n "${line}" ] || continue
            echo "${line}"
        done <<< "${attribution}"
    fi
}

test_boot() {
    local mode="$1"
    local logfile="$2"
    local mode_lc="${mode,,}"
    local debuglog="${BUILD_DIR}/qemu-${mode_lc}-debug.log"
    local debug_flags="${AWEOS_QEMU_DEBUG_FLAGS:-int,guest_errors,cpu_reset}"
    shift 2

    echo "Testing AWEOS ${mode} boot..."
    echo "QEMU debug trace: ${debuglog} (flags: ${debug_flags})"
    rm -f "${logfile}" "${debuglog}"

    set +e
    timeout 100s "$@" -d "${debug_flags}" -D "${debuglog}" >"${logfile}" 2>&1
    local rc=$?
    set -e

    cat "${logfile}"

    # timeout(124) is expected because AWEUI is intentionally a long-running compositor.
    if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 124 ]; then
        echo "FAIL: QEMU exited with status ${rc} during ${mode} boot." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        annotate_terminal_fault "${debuglog}" "${mode}"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi

    grep -q "AWEOS ROOTFS READY: mode=" "${logfile}" || {
        echo "FAIL: root filesystem did not reach its init hand-off marker in ${mode} mode." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        annotate_terminal_fault "${debuglog}" "${mode}"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    }

    if grep -qiE "kernel panic|unable to mount root fs|VFS: Cannot open root device" "${logfile}"; then
        echo "FAIL: kernel/root-filesystem failure detected in ${mode} log." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        annotate_terminal_fault "${debuglog}" "${mode}"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi

    # Rootfs init is only the hand-off. Do not call that a desktop boot: the
    # AYUI compositor must initialize its backend and submit its first frame.
    if grep -q "AWEOS COMPOSITOR READY: session=ayui backend=winit first-frame=1" "${logfile}" ||
       grep -q "AYUI DESKTOP READY" "${logfile}"; then
        echo "SUCCESS: AWEOS ${mode} boot reached a running AYUI compositor."
    elif grep -q "AWEOS COMPOSITOR READY: session=ayui backend=headless" "${logfile}"; then
        echo "SUCCESS: AWEOS ${mode} boot reached a running AYUI headless Wayland session (no host display for the windowed backend; first-frame rendering stays gated on the windowed backend)."
    else
        echo "FAIL: AYUI compositor did not submit its first frame in ${mode} mode; rootfs hand-off alone is not desktop readiness." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        annotate_terminal_fault "${debuglog}" "${mode}"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi
}

if [ "${TARGET_MODE}" = "all" ] || [ "${TARGET_MODE}" = "bios" ]; then
    test_boot "BIOS" "${BIOS_LOG}"         qemu-system-x86_64 -machine q35 -m 2048M -cdrom "${ISO_PATH}"         -display none -serial stdio -no-reboot
fi

if [ "${TARGET_MODE}" = "all" ] || [ "${TARGET_MODE}" = "uefi" ]; then
    UEFI_FIRMWARE="${AWEOS_OVMF_FIRMWARE:-}"
    if [ -z "${UEFI_FIRMWARE}" ]; then
        for candidate in \
            /usr/share/ovmf/OVMF.fd \
            /usr/share/OVMF/OVMF_CODE_4M.fd \
            /usr/share/OVMF/OVMF_CODE.fd; do
            if [ -f "${candidate}" ]; then
                UEFI_FIRMWARE="${candidate}"
                break
            fi
        done
    fi

    if [ -n "${UEFI_FIRMWARE}" ] && [ -f "${UEFI_FIRMWARE}" ]; then
        test_boot "UEFI" "${UEFI_LOG}" \
            qemu-system-x86_64 -machine q35 -m 2048M -bios "${UEFI_FIRMWARE}" \
            -cdrom "${ISO_PATH}" -display none -serial stdio -no-reboot
    else
        echo "ERROR: OVMF firmware not found; UEFI boot test is required." >&2
        exit 1
    fi
fi

echo "=========================================="
echo "AWEOS QEMU boot verification completed."
echo "=========================================="
