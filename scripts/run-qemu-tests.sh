#!/bin/bash
set -euo pipefail

BUILD_DIR="${1:-build}"
ISO_PATH="${BUILD_DIR}/AWEOS-x86_64.iso"
BIOS_LOG="${BUILD_DIR}/qemu-bios.log"
UEFI_LOG="${BUILD_DIR}/qemu-uefi.log"
TARGET_MODE="${2:-all}"

case "${TARGET_MODE}" in
    all|bios|uefi) ;;
    *) echo "ERROR: unsupported QEMU target mode: ${TARGET_MODE}" >&2; exit 2 ;;
esac

test -s "${ISO_PATH}" || { echo "ERROR: ISO not found at ${ISO_PATH}" >&2; exit 1; }

echo "=========================================="
echo "AWEOS QEMU boot verification"
echo "=========================================="

# Emit serial-log lines as GitHub error annotations so the concrete failure is
# readable on the workflow run page without an authenticated session.
# GitHub shows at most 10 error annotations per step; image/boot run
# #47035321348 spent all 10 on diagnostic tails, so the fault-byte mapper
# result was dropped. Keep each tail at 3 lines so the mapper's match
# annotations survive the cap.
annotate_log_tail() {
    local logfile="$1" label="$2"
    [ -f "${logfile}" ] || return 0
    tail -n 3 "${logfile}" | while IFS= read -r line; do
        [ -n "${line}" ] || continue
        echo "::error::AWEOS ${label} diagnostic tail: ${line}"
    done
}

# Emit the fault evidence itself (user RIP and Code bytes) as annotations so
# the failing instruction is visible on the run page, not only register dumps.
annotate_fault_lines() {
    local logfile="$1" label="$2"
    [ -f "${logfile}" ] || return 0
    grep -hE 'RIP: 0033:0x[[:xdigit:]]+|(^|[[:space:]])Code: ' "${logfile}" | tail -n 4 | while IFS= read -r line; do
        [ -n "${line}" ] || continue
        echo "::error::AWEOS ${label} fault evidence: ${line}"
    done
}

test_boot() {
    local mode="$1"
    local logfile="$2"
    local mode_lc="${mode,,}"
    local debuglog="${BUILD_DIR}/qemu-${mode_lc}-debug.log"
    local debug_flags="${AWEOS_QEMU_DEBUG_FLAGS:-guest_errors,cpu_reset}"
    local timeout_seconds="${AWEOS_QEMU_TIMEOUT_SECONDS:-100}"
    local dfilter="${AWEOS_QEMU_DFILTER:-}"
    local -a dfilter_args=()
    shift 2

    case "${timeout_seconds}" in
        ''|*[!0-9]*)
            echo "ERROR: AWEOS_QEMU_TIMEOUT_SECONDS must be a positive integer." >&2
            return 2
            ;;
    esac
    if [ "${timeout_seconds}" -lt 1 ]; then
        echo "ERROR: AWEOS_QEMU_TIMEOUT_SECONDS must be greater than zero." >&2
        return 2
    fi

    if [[ -n "${dfilter}" ]]; then
        if [[ ! "${dfilter}" =~ ^0x[[:xdigit:]]+\.\.0x[[:xdigit:]]+$ ]]; then
            echo "ERROR: AWEOS_QEMU_DFILTER must use QEMU's 0xSTART..0xEND range syntax." >&2
            return 2
        fi
        dfilter_args=(-dfilter "${dfilter}")
    fi

    echo "Testing AWEOS ${mode} boot..."
    echo "QEMU debug trace: ${debuglog} (flags: ${debug_flags})"
    if [[ -n "${dfilter}" ]]; then echo "QEMU debug address filter: ${dfilter}"; fi
    rm -f "${logfile}" "${debuglog}"

    set +e
    timeout "${timeout_seconds}s" "$@" "${dfilter_args[@]}" -d "${debug_flags}" -D "${debuglog}" >"${logfile}" 2>&1
    local rc=$?
    set -e

    cat "${logfile}"

    # A userspace SIGILL is reported by the kernel with a user-mode RIP. Capture
    # a narrowly filtered instruction trace on a second boot so the exact opcode
    # can be mapped without flooding the normal QEMU debug artifact.
    if grep -qE 'RIP: 0033:0x[[:xdigit:]]+' "${logfile}"; then
        annotate_fault_lines "${logfile}" "${mode}"

        local user_trace="${BUILD_DIR}/qemu-${mode_lc}-user-isa-trace.log"
        echo "Detected a userspace exception; capturing a targeted instruction trace."
        if bash "$(dirname "${BASH_SOURCE[0]}")/trace-qemu-user-isa-fault.sh" "${logfile}" "${user_trace}" "$@"; then
            annotate_log_tail "${user_trace}" "${mode} user ISA trace"
        else
            echo "WARNING: targeted userspace instruction trace could not be captured." >&2
        fi

        # Map the faulting instruction bytes to a concrete rootfs ELF and file
        # offset, so the faulting RIP is attributed to a real binary.
        # The mapper's full output is persisted to a log and to the step
        # summary, because the per-step ::error:: annotation cap must stay
        # reserved for the mapper's concrete match lines.
        local fault_root="${AWEOS_FAULT_ELF_ROOTS:-${BUILD_DIR}/rootfs}"
        local fault_map_log="${BUILD_DIR}/qemu-${mode_lc}-fault-map.log"
        if [ -d "${fault_root}" ]; then
            set +e
            bash "$(dirname "${BASH_SOURCE[0]}")/map-user-fault-bytes.sh" "${logfile}" "${fault_root}" >"${fault_map_log}" 2>&1
            local map_status=$?
            set -e
            cat "${fault_map_log}" >&2
            if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
                {
                    echo "## QEMU ${mode} fault-byte map"
                    cat "${fault_map_log}"
                } >>"${GITHUB_STEP_SUMMARY}"
            fi
            # Process substitution: a no-match grep must not trip pipefail here.
            while IFS= read -r line; do
                [ -n "${line}" ] || continue
                echo "${line}"
            done < <(grep -E '::error::AWEOS FAULT MAP' "${fault_map_log}" | head -n 2)
            if [ "${map_status}" -ne 0 ]; then
                echo "WARNING: fault-byte mapping could not identify a rootfs ELF (exit ${map_status}); see ${fault_map_log}." >&2
            fi
        fi
    fi

    # timeout(124) is expected because AWEUI is intentionally a long-running compositor.
    if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 124 ]; then
        echo "FAIL: QEMU exited with status ${rc} during ${mode} boot." >&2
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi

    grep -q "AWEOS ROOTFS READY: mode=" "${logfile}" || {
        echo "FAIL: root filesystem did not reach its init hand-off marker in ${mode} mode." >&2
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    }

    if grep -qiE "kernel panic|unable to mount root fs|VFS: Cannot open root device" "${logfile}"; then
        echo "FAIL: kernel/root-filesystem failure detected in ${mode} log." >&2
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
        annotate_log_tail "${logfile}" "${mode} serial"
        annotate_log_tail "${debuglog}" "${mode} QEMU debug"
        return 1
    fi
}

if [ "${TARGET_MODE}" = "all" ] || [ "${TARGET_MODE}" = "bios" ]; then
    # Pin the CI CPU model to the x86-64 baseline; do not inherit host AVX/BMI features.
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
