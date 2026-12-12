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

# Emit the FIRST and TERMINAL faulting events from the emulator debug trace.
# A triple fault makes QEMU print a full register dump, so a tail-only view
# drowns the root cause in reset noise. The first exception record carries the
# faulting vector and RIP, and the first CPU-reset record carries the EIP at
# reset; annotating those first records keeps the diagnosis fail-closed.
# Early kernel boot also legitimately takes many HANDLED page faults (demand
# mapping, KASLR probing), so the first records can be benign while the
# terminal exception records carry the fatal vector/RIP/CR2. The terminal
# records are annotated as well so the actual fault is always visible.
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

    # Terminal (last) exception records: the fatal fault after benign,
    # handled early-boot page faults.
    local last_exceptions
    last_exceptions="$(awk '
        /check_exception old:/ { pending = $0; next }
        pending != "" && /v=[0-9a-fA-F]+/ {
            print pending
            print $0
            pending = ""
        }
    ' "${debuglog}" | tail -n 10 | cut -c1-200 || true)"
    if [ -n "${last_exceptions}" ]; then
        while IFS= read -r line; do
            [ -n "${line}" ] || continue
            echo "::error::AWEOS ${label} terminal faulting record: ${line}"
        done <<< "${last_exceptions}"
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


# Re-run a failed boot with instruction disassembly filtered to a CPU-exception
# PC. This keeps the diagnostic artifact bounded while exposing the exact
# instruction bytes/mnemonic at the fault. When the trace carries more than a
# handful of exceptions, early boot handled the first ones (demand mapping),
# so the TERMINAL exception is the fatal fault and is targeted instead.
capture_fault_disassembly() {
    local mode="$1" debuglog="$2"
    shift 2

    local fault_info fault_pc filter_range fault_pc_hex
    local exception_count selection
    exception_count="$(grep -c 'check_exception old:' "${debuglog}" 2>/dev/null || true)"
    if [ "${exception_count:-0}" -gt 5 ]; then
        selection=last
    else
        selection=first
    fi
    if ! fault_info="$(bash "${SCRIPT_DIR}/qemu-fault-window.sh" "${debuglog}" 0x100 "${selection}")"; then
        echo "::warning::AWEOS ${mode} instruction trace skipped: no trustworthy ${selection}-exception PC."
        return 0
    fi
    read -r fault_pc filter_range <<< "${fault_info}"
    fault_pc_hex="${fault_pc#0x}"
    disasm_log="${BUILD_DIR}/qemu-${mode,,}-disasm.log"
    serial_log="${BUILD_DIR}/qemu-${mode,,}-disasm-serial.log"

    echo "AWEOS ${mode} targeted instruction trace: selection=${selection} PC=${fault_pc}, filter=${filter_range}"
    rm -f -- "${disasm_log}" "${serial_log}"
    set +e
    timeout "${AWEOS_QEMU_DISASM_TIMEOUT:-20s}" "$@" \
        -dfilter "${filter_range}" \
        -d "${AWEOS_QEMU_DISASM_FLAGS:-in_asm}" \
        -D "${disasm_log}" >"${serial_log}" 2>&1
    rc=$?
    set -e
    echo "AWEOS ${mode} targeted instruction trace exited with status ${rc}."

    if [ -s "${disasm_log}" ]; then
        local matching_instructions
        matching_instructions="$(grep -n -i -F -B 8 -A 8 -- "${fault_pc_hex}" "${disasm_log}" | head -n 80 || true)"
        if [ -n "${matching_instructions}" ]; then
            while IFS= read -r line; do
                [ -n "${line}" ] || continue
                echo "::error::AWEOS ${mode} faulting instruction context: ${line}"
            done <<< "${matching_instructions}"
        else
            echo "::warning::AWEOS ${mode} filtered disassembly contains no exact PC string; inspect the artifact."
        fi
    else
        echo "::warning::AWEOS ${mode} targeted disassembly log is empty; inspect its serial diagnostic artifact."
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
        capture_fault_disassembly "${mode}" "${debuglog}" "$@"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi

    grep -q "AWEOS ROOTFS READY: mode=" "${logfile}" || {
        echo "FAIL: root filesystem did not reach its init hand-off marker in ${mode} mode." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        capture_fault_disassembly "${mode}" "${debuglog}" "$@"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    }

    if grep -qiE "kernel panic|unable to mount root fs|VFS: Cannot open root device" "${logfile}"; then
        echo "FAIL: kernel/root-filesystem failure detected in ${mode} log." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        capture_fault_disassembly "${mode}" "${debuglog}" "$@"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi

    # Rootfs init is only the hand-off. Do not call that a desktop boot: the
    # AYUI compositor must initialize its backend and submit its first frame.
    if grep -q "AWEOS COMPOSITOR READY: session=ayui backend=winit first-frame=1" "${logfile}" ||
       grep -q "AYUI DESKTOP READY" "${logfile}"; then
        echo "SUCCESS: AWEOS ${mode} boot reached a running AYUI compositor."
    else
        echo "FAIL: AYUI compositor did not submit its first frame in ${mode} mode; rootfs hand-off alone is not desktop readiness." >&2
        annotate_first_fault "${debuglog}" "${mode}"
        capture_fault_disassembly "${mode}" "${debuglog}" "$@"
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi
}

if [ "${TARGET_MODE}" = "all" ] || [ "${TARGET_MODE}" = "bios" ]; then
    test_boot "BIOS" "${BIOS_LOG}"         qemu-system-x86_64 -machine q35 -cpu qemu64 -m 2048M -cdrom "${ISO_PATH}"         -display none -serial stdio -no-reboot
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
            qemu-system-x86_64 -machine q35 -cpu qemu64 -m 2048M -bios "${UEFI_FIRMWARE}" \
            -cdrom "${ISO_PATH}" -display none -serial stdio -no-reboot
    else
        echo "ERROR: OVMF firmware not found; UEFI boot test is required." >&2
        exit 1
    fi
fi

echo "=========================================="
echo "AWEOS QEMU boot verification completed."
echo "=========================================="
