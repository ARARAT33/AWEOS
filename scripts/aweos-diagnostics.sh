#!/bin/sh
# AWEOS system diagnostics — honest, fail-closed reporting.
#
# Usage: aweos-diagnostics [--root DIR] [--json]
#   --json       Emit one JSON summary object (checks, counts, result)
#                instead of human-readable lines; exit status unchanged.
#   --root DIR   Inspect DIR as the system root (default: /, or
#                $AWEOS_DIAG_ROOT). Use a built rootfs or a repository
#                checkout to check boot artifacts without booting.
#
# Every check reports PASS, WARN, FAIL, or NOT-IMPLEMENTED. The exit
# status is 1 if any check FAILs, 0 otherwise. WARN and
# NOT-IMPLEMENTED never mask a FAIL, and this script never claims the
# system is healthy when a check failed. Presence of a 33id.json
# manifest is reported as manifest-only: it is not 33ID authentication,
# and no AWENET connectivity is claimed without an installed client.
set -u

ROOT="${AWEOS_DIAG_ROOT:-/}"
JSON=0
while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            ROOT="$2"; shift 2 ;;
        --root=*) ROOT="${1#--root=}"; shift ;;
        --json) JSON=1; shift ;;
        -h|--help)
            echo "Usage: aweos-diagnostics [--root DIR] [--json]"; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
# Strip a trailing slash (except for "/" itself) so paths join cleanly.
[ "$ROOT" != "/" ] && ROOT="${ROOT%/}"
prefix() { if [ "$ROOT" = "/" ]; then printf '%s' "$1"; else printf '%s%s' "$ROOT" "$1"; fi; }

pass=0; warn=0; fail=0; notimpl=0
json_checks=""
# Escape a string for inclusion in JSON. Backslash, quote, tab and CR
# get their JSON escapes; every other control character (including a
# newline embedded in a path or config value) is replaced with a space
# so the output is always one parseable JSON object, never raw control
# bytes that would corrupt or inject into the summary.
json_tab=$(printf '\t'); json_cr=$(printf '\r')
json_escape() {
    printf '%s' "$1" \
        | tr '\n\001-\010\013\014\016-\037\177' ' ' \
        | sed "s/\\\\/\\\\\\\\/g; s/\"/\\\\\"/g; s/${json_tab}/\\\\t/g; s/${json_cr}/\\\\r/g"
}
report() { # status label detail
    if [ "$JSON" -eq 1 ]; then
        entry="{\"status\":\"$(json_escape "$1")\",\"check\":\"$(json_escape "$2")\",\"detail\":\"$(json_escape "$3")\"}"
        if [ -n "$json_checks" ]; then json_checks="${json_checks},${entry}"; else json_checks="$entry"; fi
    else
        printf '%-15s %s: %s\n' "$1" "$2" "$3"
    fi
    case "$1" in
        PASS) pass=$((pass + 1)) ;;
        WARN) warn=$((warn + 1)) ;;
        FAIL) fail=$((fail + 1)) ;;
        NOT-IMPLEMENTED) notimpl=$((notimpl + 1)) ;;
    esac
}
nonempty() { [ -f "$1" ] && [ -s "$1" ]; }
# A binary is present only as a non-empty executable REGULAR file:
# bare [ -x ] is true for directories and a zero-byte chmod +x file
# executes nothing, so e.g. a directory/empty /usr/bin/awenetd or
# /usr/bin/openssl would otherwise PASS with no binary installed
# (same contract as awe-awenet-status).
executable_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }

if [ "$JSON" -eq 0 ]; then
    echo "AWEOS System Diagnostics (root: ${ROOT})"
    echo "Kernel (host): $(uname -r 2>/dev/null || echo unknown)  Arch: $(uname -m 2>/dev/null || echo unknown)"
fi

# --- OS identity -------------------------------------------------------
os_release="$(prefix /etc/os-release)"
if [ -r "$os_release" ]; then
    pretty="$(sed -n 's/^PRETTY_NAME=//p' "$os_release" | head -n 1 | tr -d '"')"
    case "$pretty" in
        *AWEOS*) report PASS os-release "${pretty}" ;;
        *) report WARN os-release "present but does not identify as AWEOS (${pretty:-no PRETTY_NAME})" ;;
    esac
else
    report WARN os-release "missing at ${os_release} (repository checkout or incomplete rootfs?)"
fi

# --- Virtual filesystems / device nodes (live-system checks) -----------
for d in proc sys dev run; do
    if [ -d "$(prefix "/$d")" ]; then
        report PASS "vfs:/$d" "present"
    else
        report WARN "vfs:/$d" "absent under ${ROOT} (expected only on a booted system)"
    fi
done
if [ -c "$(prefix /dev/null)" ]; then
    report PASS "dev:/dev/null" "character device present"
else
    report WARN "dev:/dev/null" "absent under ${ROOT} (expected only on a booted system)"
fi

# --- Boot configuration ------------------------------------------------
boot_conf=""
for cand in "$(prefix /boot/limine.conf)" "$(prefix /limine.conf)" \
            "${ROOT}/Bootloader/x86_64/limine.conf"; do
    if nonempty "$cand"; then boot_conf="$cand"; break; fi
done
if [ -n "$boot_conf" ]; then
    if grep -q 'kernel_path:.*bzImage' "$boot_conf" \
       && grep -q 'module_path:.*aweos-initramfs' "$boot_conf"; then
        report PASS boot-config "${boot_conf} references bzImage and aweos-initramfs"
    else
        report FAIL boot-config "${boot_conf} does not reference both bzImage and aweos-initramfs"
    fi
else
    report FAIL boot-config "no non-empty limine.conf found under ${ROOT}"
fi

# --- Kernel image and initramfs ----------------------------------------
kernel=""
for cand in "$(prefix /boot/bzImage)" \
            "${ROOT}/build/linux-x86_64/arch/x86/boot/bzImage"; do
    if nonempty "$cand"; then kernel="$cand"; break; fi
done
if [ -n "$kernel" ]; then
    report PASS kernel-image "${kernel} present and non-empty"
else
    report FAIL kernel-image "no non-empty bzImage under ${ROOT} (kernel not built or not installed)"
fi

initramfs=""
for cand in "$(prefix /boot/aweos-initramfs.cpio.gz)" \
            "${ROOT}/build/aweos-initramfs.cpio.gz"; do
    if nonempty "$cand"; then initramfs="$cand"; break; fi
done
if [ -n "$initramfs" ]; then
    report PASS initramfs "${initramfs} present and non-empty"
else
    report FAIL initramfs "no non-empty aweos-initramfs.cpio.gz under ${ROOT} (not built or not installed)"
fi

# --- Package database ----------------------------------------------------
# Validated by awe-packages-status (the packages backend surface), not
# by counting files: a corrupt database is a FAIL, a missing one a
# WARN, and an unvalidated database is never reported as PASS.
packages_status=""
for cand in "$(dirname "$0")/awe-packages-status.sh" \
            "$(dirname "$0")/awe-packages-status" \
            "$(prefix /usr/bin/awe-packages-status)"; do
    # An empty helper run via sh exits 0 and would fake a PASS.
    if nonempty "$cand"; then packages_status="$cand"; break; fi
done
if [ -n "$packages_status" ]; then
    pkg_out="$(sh "$packages_status" --root "$ROOT" 2>&1)"; pkg_rc=$?
    pkg_first="$(printf '%s\n' "$pkg_out" | head -n 1)"
    case "$pkg_rc" in
        0) report PASS package-db "${pkg_first}" ;;
        3) report WARN package-db "${pkg_first}" ;;
        4) report FAIL package-db "${pkg_first} (see awe-packages-status)" ;;
        *) report FAIL package-db "awe-packages-status failed unexpectedly (exit ${pkg_rc}): ${pkg_first}" ;;
    esac
elif [ -d "$(prefix /var/lib/awepkg)" ]; then
    report WARN package-db "/var/lib/awepkg present but awe-packages-status is unavailable; database NOT validated"
else
    report WARN package-db "/var/lib/awepkg absent under ${ROOT} (awe-packages-status unavailable)"
fi

# --- 33ID identity integration -------------------------------------------
# A manifest alone is documentation, not authentication. Only an
# installed identity client would change this, and none exists yet.
manifest=""
for cand in "$(prefix /etc/33id/33id.json)" "${ROOT}/33id.json"; do
    if nonempty "$cand"; then manifest="$cand"; break; fi
done
if executable_file "$(prefix /usr/bin/33id)" || executable_file "$(prefix /usr/bin/aweos-33id)"; then
    report WARN 33id-auth "identity client binary present but not verified by this script"
elif [ -n "$manifest" ]; then
    report NOT-IMPLEMENTED 33id-auth "manifest present (${manifest}); 33ID authentication/device approval not implemented"
else
    report NOT-IMPLEMENTED 33id-auth "no 33id.json manifest and no identity client; 33ID authentication not implemented"
fi

# --- Local 33ID device identity --------------------------------------------
# A local device key (awe-device-identity) is local-unapproved: its
# presence is reported as a fact, never as authentication or approval.
device_record="$(prefix /var/lib/33id/device/device-identity.json)"
device_key="$(prefix /var/lib/33id/device/device.key.pem)"
if [ -L "$device_record" ] || [ -L "$device_key" ]; then
    # A symlinked record/key points outside the state directory;
    # nonempty() follows links, so without this a planted symlink
    # reported PASS for an identity that is not really installed.
    report FAIL device-identity "identity record/key is a symlink; refusing to trust it (${device_record}, ${device_key})"
elif nonempty "$device_record"; then
    if nonempty "$device_key"; then
        key_mode="$(stat -c '%a' "$device_key" 2>/dev/null || echo "")"
        if [ -n "$key_mode" ] && [ "$key_mode" != "600" ]; then
            report FAIL device-identity "private key permissions are ${key_mode}, expected 600 (${device_key})"
        else
            report PASS device-identity "local device identity present (local-unapproved; not authentication or approval)"
        fi
    else
        report FAIL device-identity "identity record present but private key missing (${device_key})"
    fi
elif [ -e "$device_record" ] || [ -L "$device_record" ] || [ -e "$device_key" ] || [ -L "$device_key" ]; then
    # Present but empty/non-regular is corrupt state, not "absent".
    report FAIL device-identity "identity record/key present but empty or not a regular file (${device_record}, ${device_key})"
else
    report WARN device-identity "absent (no local device identity; run awe-device-identity init to create a local-unapproved one)"
fi

# --- openssl (device identity generation dependency) -----------------------
if executable_file "$(prefix /usr/bin/openssl)"; then
    report PASS openssl "/usr/bin/openssl present (device identity generation possible; still local-unapproved)"
elif [ "$ROOT" = "/" ] && command -v openssl >/dev/null 2>&1; then
    report PASS openssl "openssl present on PATH (device identity generation possible; still local-unapproved)"
else
    report WARN openssl "absent under ${ROOT}; first-boot device identity generation will fail closed"
fi

# --- AWENET connectivity ---------------------------------------------------
# Config-aware: enabled-but-no-client is a FAIL (misconfiguration), a
# present client is only ever "unverified", and the shipped default
# (disabled, no client) is honestly NOT-IMPLEMENTED.
awenet_conf="$(prefix /etc/aweos/awenet.conf)"
awenet_enabled="false"; awenet_client="none"; awenet_bad=""
# Present-but-empty/directory config must not read as "disabled":
# parse only a non-empty regular file, flag anything else present.
if { [ -e "$awenet_conf" ] || [ -L "$awenet_conf" ]; } && ! nonempty "$awenet_conf"; then
    awenet_bad="awenet.conf exists but is not a non-empty regular file"
elif nonempty "$awenet_conf"; then
    awenet_enabled="$(sed -n 's/^AWENET_ENABLED=//p' "$awenet_conf" | head -n 1)"
    awenet_client="$(sed -n 's/^AWENET_CLIENT=//p' "$awenet_conf" | head -n 1)"
    [ -n "$awenet_enabled" ] || awenet_enabled="false"
    [ -n "$awenet_client" ] || awenet_client="none"
    # Same contract as awe-awenet-status: an unparsable config is a
    # misconfiguration (FAIL), never silently "disabled". In
    # particular AWENET_CLIENT must be a plain binary name: a value
    # like ../../bin/sh must not let an unrelated executable outside
    # /usr/bin satisfy the enabled-client check.
    unknown_key="$(grep -Ev '^(#.*)?$|^AWENET_ENABLED=|^AWENET_CLIENT=' \
        "$awenet_conf" 2>/dev/null | head -n 1)"
    case "$awenet_enabled" in
        true|false) ;;
        *) awenet_bad="AWENET_ENABLED must be true or false, got '${awenet_enabled}'" ;;
    esac
    case "$awenet_client" in
        ''|.|..|*[!A-Za-z0-9._+-]*)
            [ -n "$awenet_bad" ] || awenet_bad="AWENET_CLIENT must be a plain binary name or 'none', got '${awenet_client}'" ;;
    esac
    if [ -z "$awenet_bad" ] && [ -n "$unknown_key" ]; then
        awenet_bad="unknown line in awenet.conf: '${unknown_key}'"
    fi
fi
if [ -n "$awenet_bad" ]; then
    report FAIL awenet "misconfigured /etc/aweos/awenet.conf: ${awenet_bad} (see awe-awenet-status)"
elif [ "$awenet_enabled" = "true" ]; then
    if [ "$awenet_client" != "none" ] && executable_file "$(prefix "/usr/bin/${awenet_client}")"; then
        report WARN awenet "client /usr/bin/${awenet_client} enabled but connectivity not verified (no peer handshake performed)"
    else
        report FAIL awenet "AWENET_ENABLED=true but client '${awenet_client}' is not installed/executable (misconfigured; see awe-awenet-status)"
    fi
elif executable_file "$(prefix /usr/bin/awenet)" || executable_file "$(prefix /usr/bin/awenetd)"; then
    report WARN awenet "AWENET client binary present but disabled in /etc/aweos/awenet.conf; not connected"
else
    report NOT-IMPLEMENTED awenet "no AWENET client installed; decentralized networking not integrated (awe-awenet-status reports NOT-CONNECTED)"
fi

if [ "$JSON" -eq 1 ]; then
    if [ "$fail" -gt 0 ]; then result="FAIL"; else result="NO-FAILING-CHECKS"; fi
    printf '{"tool":"aweos-diagnostics","root":"%s","result":"%s","summary":{"pass":%s,"warn":%s,"fail":%s,"notImplemented":%s},"checks":[%s]}\n' \
        "$(json_escape "$ROOT")" "$result" "$pass" "$warn" "$fail" "$notimpl" "$json_checks"
    [ "$fail" -gt 0 ] && exit 1
    exit 0
fi
echo "Summary: ${pass} pass, ${warn} warn, ${fail} fail, ${notimpl} not-implemented"
if [ "$fail" -gt 0 ]; then
    echo "Result: FAIL (${fail} failing check(s)); system is NOT verified bootable/healthy."
    exit 1
fi
echo "Result: no failing checks (warnings/not-implemented items above still apply)."
exit 0
