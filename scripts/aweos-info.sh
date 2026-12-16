#!/bin/sh
# AWEOS system information — observed values only, honest unknowns.
#
# Usage: aweos-info [--root DIR] [info|status|diagnostics|help]
#   --root DIR   Read os-release/proc data under DIR (default: /),
#                for inspecting a rootfs without booting it.
# Installed also as `aweos` (default: info) and `aweos-status`
# (default: status); the invoked name picks the default command.
#
# This tool reports what it can observe and says "unknown" for the
# rest. It never invents a version, CPU model, architecture, hostname
# or init system, and `status` never claims the system is
# "Operational": health is decided only by aweos-diagnostics, whose
# fail-closed checks this script can invoke via `diagnostics`.
set -u

ROOT="/"
CMD=""
while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            ROOT="$2"; shift 2 ;;
        --root=*) ROOT="${1#--root=}"; shift ;;
        info|status|diagnostics|help)
            [ -z "$CMD" ] || { echo "ERROR: multiple commands given" >&2; exit 2; }
            CMD="$1"; shift ;;
        -h|--help) CMD="help"; shift ;;
        *) echo "ERROR: unknown argument: $1" >&2
           echo "Usage: aweos-info [--root DIR] [info|status|diagnostics|help]" >&2
           exit 2 ;;
    esac
done
[ "$ROOT" != "/" ] && ROOT="${ROOT%/}"
prefix() { if [ "$ROOT" = "/" ]; then printf '%s' "$1"; else printf '%s%s' "$ROOT" "$1"; fi; }

if [ -z "$CMD" ]; then
    case "${0##*/}" in
        aweos-status) CMD="status" ;;
        *) CMD="info" ;;
    esac
fi

# Read KEY=value from os-release; prints empty when absent. Surrounding
# quotes are stripped; the value is otherwise reported as-is.
os_release_field() {
    f="$(prefix /etc/os-release)"
    [ -r "$f" ] || return 0
    v="$(sed -n "s/^$1=//p" "$f" 2>/dev/null | head -n 1)"
    case "$v" in
        \"*\") v="${v#\"}"; v="${v%\"}" ;;
        \'*\') v="${v#\'}"; v="${v%\'}" ;;
    esac
    printf '%s' "$v"
}

get_uptime() {
    f="$(prefix /proc/uptime)"
    if [ -r "$f" ]; then
        upsec="$(awk '{print int($1)}' "$f" 2>/dev/null)"
        case "$upsec" in
            ''|*[!0-9]*) echo "unknown"; return ;;
        esac
        echo "$((upsec / 60))m $((upsec % 60))s"
    else
        echo "unknown"
    fi
}

get_mem() {
    f="$(prefix /proc/meminfo)"
    if [ -r "$f" ]; then
        total="$(awk '/^MemTotal:/ {print $2}' "$f" 2>/dev/null)"
        avail="$(awk '/^MemAvailable:/ {print $2}' "$f" 2>/dev/null)"
        case "$total" in ''|*[!0-9]*) echo "unknown"; return ;; esac
        case "$avail" in ''|*[!0-9]*) echo "unknown"; return ;; esac
        total_mb=$((total / 1024)); avail_mb=$((avail / 1024))
        used_mb=$((total_mb - avail_mb))
        [ "$used_mb" -lt 0 ] && used_mb=0
        echo "${used_mb}MB / ${total_mb}MB"
    else
        echo "unknown"
    fi
}

get_cpu() {
    f="$(prefix /proc/cpuinfo)"
    if [ -r "$f" ]; then
        model="$(sed -n 's/^model name[[:space:]]*:[[:space:]]*//p' "$f" 2>/dev/null | head -n 1)"
        if [ -n "$model" ]; then echo "$model"; return; fi
    fi
    echo "unknown"
}

get_hostname() {
    f="$(prefix /proc/sys/kernel/hostname)"
    if [ -r "$f" ]; then
        h="$(head -n 1 "$f" 2>/dev/null)"
        if [ -n "$h" ]; then echo "$h"; return; fi
    fi
    if [ "$ROOT" = "/" ] && command -v hostname >/dev/null 2>&1; then
        h="$(hostname 2>/dev/null)"
        if [ -n "$h" ]; then echo "$h"; return; fi
    fi
    echo "unknown"
}

get_init() {
    f="$(prefix /proc/1/comm)"
    if [ -r "$f" ]; then
        i="$(head -n 1 "$f" 2>/dev/null)"
        if [ -n "$i" ]; then echo "$i (PID 1, observed)"; return; fi
    fi
    echo "unknown"
}

get_process_count() {
    proc="$(prefix /proc)"
    if [ -d "$proc" ]; then
        count=0
        for entry in "$proc"/[0-9]*; do
            [ -d "$entry" ] && count=$((count + 1))
        done
        echo "$count"
    else
        echo "unknown"
    fi
}

case "$CMD" in
    info)
        pretty="$(os_release_field PRETTY_NAME)"
        version="$(os_release_field VERSION_ID)"
        echo "========================================"
        echo "       AWEOS System Information        "
        echo "========================================"
        echo "OS Name:       ${pretty:-unknown (no PRETTY_NAME in $(prefix /etc/os-release))}"
        echo "Version:       ${version:-unknown}"
        echo "Architecture:  $(uname -m 2>/dev/null || echo unknown)"
        echo "Kernel:        $(uname -r 2>/dev/null || echo unknown)"
        echo "Hostname:      $(get_hostname)"
        echo "Uptime:        $(get_uptime)"
        echo "Memory:        $(get_mem)"
        echo "CPU:           $(get_cpu)"
        rootfs_line="$(df -h "$ROOT" 2>/dev/null | awk 'NR==2 {print $1 " (" $4 " free)"}')"
        echo "Root FS:       ${rootfs_line:-unknown}"
        echo "Init System:   $(get_init)"
        echo "========================================"
        ;;

    status)
        echo "AWEOS System Status: not verified by this tool"
        echo "(health is decided by 'aweos diagnostics', which fails closed;"
        echo " this summary only reports observed values)"
        echo "Process Count: $(get_process_count)"
        echo "Uptime:        $(get_uptime)"
        echo "Memory Usage:  $(get_mem)"
        ;;

    diagnostics)
        diag="${AWEOS_DIAGNOSTICS_BIN:-}"; diag_via_sh=0
        if [ -z "$diag" ]; then
            sibling="$(dirname "$0")/aweos-diagnostics"
            sibling_sh="$(dirname "$0")/aweos-diagnostics.sh"
            if command -v aweos-diagnostics >/dev/null 2>&1; then
                diag="aweos-diagnostics"
            elif [ -f "$sibling" ] && [ -s "$sibling" ] && [ -x "$sibling" ]; then
                diag="$sibling"
            elif [ -f "$sibling_sh" ] && [ -s "$sibling_sh" ]; then
                # An empty .sh run via sh exits 0: that is not a
                # diagnostics pass, so it must not be selected.
                diag="$sibling_sh"; diag_via_sh=1
            elif [ -f /usr/bin/aweos-diagnostics ] && [ -s /usr/bin/aweos-diagnostics ] && [ -x /usr/bin/aweos-diagnostics ]; then
                diag="/usr/bin/aweos-diagnostics"
            else
                echo "ERROR: aweos-diagnostics not found; system health is NOT verified" >&2
                exit 1
            fi
        fi
        # Propagate the diagnostics exit status exactly (exec).
        if [ "$diag_via_sh" -eq 1 ]; then
            if [ "$ROOT" != "/" ]; then exec sh "$diag" --root "$ROOT"; fi
            exec sh "$diag"
        fi
        if [ "$ROOT" != "/" ]; then exec "$diag" --root "$ROOT"; fi
        exec "$diag"
        ;;

    help)
        echo "Usage: aweos-info [--root DIR] [info|status|diagnostics|help]"
        ;;
esac
exit 0
