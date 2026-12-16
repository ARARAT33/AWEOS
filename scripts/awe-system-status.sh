#!/bin/sh
# AWEOS system-status aggregator — one fail-closed backend surface over
# the real per-subsystem status tools. This is the single entry point a
# desktop UI / control center consumes instead of re-implementing (and
# possibly diverging from) each subsystem's honesty rules.
#
# Usage: awe-system-status [--root DIR] [--json]
#   --root DIR   Inspect DIR as the system root (default: /, or
#                $AWEOS_SYSTEM_ROOT). Use a built rootfs or a fixture
#                tree to aggregate status without booting.
#   --json       Emit one JSON object embedding each subsystem's own
#                validated JSON (packages, diagnostics) plus status
#                objects for identity and AWENET; exit status unchanged.
#
# Surfaces (each delegated to its authoritative tool, never re-derived
# here and never mocked):
#   packages    awe-packages-status --json  (real awepkg database)
#   diagnostics aweos-diagnostics --json    (boot/rootfs checks)
#   identity    awe-device-identity verify  (local-unapproved keypair;
#               verified locally is NOT authentication or approval)
#   awenet      awe-awenet-status --json    (NOT-CONNECTED until a real
#               client performs a peer handshake; never simulated)
#
# A helper that is missing, crashes, or whose output contradicts its
# exit status is reported UNAVAILABLE/FAILED — never as OK. Helper JSON
# is embedded only after its tool name, status field and exit code are
# cross-checked, so a broken or substituted helper cannot inject an
# authoritative-looking "OK" into the aggregate.
#
# Overall status / exit code:
#   0  OK          every surface verified with nothing outstanding.
#                  Unreachable today by design: identity is
#                  local-unapproved and AWENET has no handshake proof,
#                  so an honest aggregate cannot claim OK yet.
#   3  INCOMPLETE  no hard failure, but something is absent,
#                  unavailable, unverified or not connected.
#   1  FAIL        a surface reported corruption, misconfiguration or
#                  a failing check (or a helper contradicted itself).
#   2  usage error
set -u

ROOT="${AWEOS_SYSTEM_ROOT:-/}"
JSON=0
while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            ROOT="$2"; shift 2 ;;
        --root=*) ROOT="${1#--root=}"; shift ;;
        --json) JSON=1; shift ;;
        -h|--help) echo "Usage: awe-system-status [--root DIR] [--json]"; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$ROOT" ] || { echo "ERROR: --root must not be empty" >&2; exit 2; }
[ "$ROOT" != "/" ] && ROOT="${ROOT%/}"
prefix() { if [ "$ROOT" = "/" ]; then printf '%s' "$1"; else printf '%s%s' "$ROOT" "$1"; fi; }

# Same JSON-escaping contract as aweos-diagnostics/awe-packages-status:
# output is always one parseable JSON object, never raw control bytes.
json_tab=$(printf '\t'); json_cr=$(printf '\r')
json_escape() {
    printf '%s' "$1" \
        | tr '\n\001-\010\013\014\016-\037\177' ' ' \
        | sed "s/\\\\/\\\\\\\\/g; s/\"/\\\\\"/g; s/${json_tab}/\\\\t/g; s/${json_cr}/\\\\r/g"
}
# Extract a simple "field":"value" string from a one-line JSON object.
# FIRST occurrence only: a greedy match would let a nested/later field
# (e.g. a substituted helper appending ,"x":{"status":"OK"}) override
# the authoritative top-level status the exit code is checked against.
json_str() { # json field
    printf '%s' "$1" | awk -v pat="\"$2\":\"" '
        { i = index($0, pat); if (!i) exit
          rest = substr($0, i + length(pat))
          j = index(rest, "\""); if (j) print substr(rest, 1, j - 1) }'
}
json_num() { # json field
    printf '%s' "$1" | awk -v pat="\"$2\":" '
        { i = index($0, pat); if (!i) exit
          rest = substr($0, i + length(pat))
          if (match(rest, /^[0-9]+/)) print substr(rest, 1, RLENGTH) }'
}
first_line() { printf '%s\n' "$1" | head -n 1; }
# Helper JSON is exactly one line; extra lines (stderr noise merged by
# 2>&1, or a second object) mean the output is not the contract.
single_line() { case "$1" in *"
"*) return 1 ;; *) return 0 ;; esac; }

# Locate a helper the same way aweos-diagnostics locates
# awe-packages-status: sibling of this script (repo checkout or
# /usr/bin in the shipped rootfs), then under the inspected root.
find_helper() { # name -> path or empty
    for cand in "$(dirname "$0")/$1.sh" "$(dirname "$0")/$1" \
                "$(prefix "/usr/bin/$1")"; do
        # Non-empty regular file only: an empty helper run via sh
        # exits 0, and a directory is not a helper at all.
        if [ -f "$cand" ] && [ -s "$cand" ]; then printf '%s' "$cand"; return 0; fi
    done
    return 0
}

hard_fail=0
incomplete=0
human_lines=""
add_human() { # line
    if [ -n "$human_lines" ]; then human_lines="${human_lines}
$1"; else human_lines="$1"; fi
}
# Synthesized status object for surfaces without their own JSON.
status_obj() { # status detail
    printf '{"status":"%s","detail":"%s"}' \
        "$(json_escape "$1")" "$(json_escape "$2")"
}

# --- packages ------------------------------------------------------------
pkg_json=""; pkg_human=""
helper="$(find_helper awe-packages-status)"
if [ -z "$helper" ]; then
    incomplete=1
    pkg_json="$(status_obj UNAVAILABLE "awe-packages-status not found; package state NOT validated")"
    pkg_human="packages:    UNAVAILABLE (awe-packages-status not found; package state NOT validated)"
else
    out="$(sh "$helper" --root "$ROOT" --json 2>&1)"; rc=$?
    status="$(json_str "$out" status)"
    case "$out" in
        '{"tool":"awe-packages-status",'*\}) ;;
        *) status="" ;;
    esac
    single_line "$out" || status=""
    # Exit code and embedded status must agree; anything else means the
    # helper is broken/substituted and its output must not be trusted.
    case "${rc}:${status}" in
        0:OK)
            pkg_json="$out"
            pkg_human="packages:    OK ($(json_num "$out" count) package(s) installed, database validated)" ;;
        3:NO-DATABASE)
            incomplete=1; pkg_json="$out"
            pkg_human="packages:    NO-DATABASE (no package database under ${ROOT}; no installed packages can be confirmed)" ;;
        4:CORRUPT)
            hard_fail=1; pkg_json="$out"
            pkg_human="packages:    CORRUPT (package database failed validation; see awe-packages-status)" ;;
        *)
            hard_fail=1
            pkg_json="$(status_obj FAILED "awe-packages-status exit ${rc} with unrecognized/contradictory output: $(first_line "$out")")"
            pkg_human="packages:    FAILED (awe-packages-status exit ${rc}, output not trusted: $(first_line "$out"))" ;;
    esac
fi
add_human "$pkg_human"

# --- diagnostics ---------------------------------------------------------
diag_json=""; diag_human=""
helper="$(find_helper aweos-diagnostics)"
if [ -z "$helper" ]; then
    incomplete=1
    diag_json="$(status_obj UNAVAILABLE "aweos-diagnostics not found; boot/rootfs checks NOT run")"
    diag_human="diagnostics: UNAVAILABLE (aweos-diagnostics not found; checks NOT run)"
else
    out="$(sh "$helper" --root "$ROOT" --json 2>&1)"; rc=$?
    result="$(json_str "$out" result)"
    case "$out" in
        '{"tool":"aweos-diagnostics",'*\}) ;;
        *) result="" ;;
    esac
    single_line "$out" || result=""
    warn="$(json_num "$out" warn)"; notimpl="$(json_num "$out" notImplemented)"
    case "${rc}:${result}" in
        0:NO-FAILING-CHECKS)
            diag_json="$out"
            if [ "${warn:-0}" -gt 0 ] || [ "${notimpl:-0}" -gt 0 ]; then
                incomplete=1
            fi
            diag_human="diagnostics: NO-FAILING-CHECKS ($(json_num "$out" pass) pass, ${warn:-?} warn, 0 fail, ${notimpl:-?} not-implemented)" ;;
        1:FAIL)
            hard_fail=1; diag_json="$out"
            diag_human="diagnostics: FAIL ($(json_num "$out" fail) failing check(s); see aweos-diagnostics)" ;;
        *)
            hard_fail=1
            diag_json="$(status_obj FAILED "aweos-diagnostics exit ${rc} with unrecognized/contradictory output: $(first_line "$out")")"
            diag_human="diagnostics: FAILED (aweos-diagnostics exit ${rc}, output not trusted: $(first_line "$out"))" ;;
    esac
fi
add_human "$diag_human"

# --- identity --------------------------------------------------------------
# Absent identity is an honest INCOMPLETE (first boot creates a
# local-unapproved one); a half-present identity is a hard FAIL; a
# present identity that cannot be checked (no openssl) is UNVERIFIED,
# never assumed good. A verified identity is still local-unapproved:
# not authentication, not approval — so it keeps the aggregate
# INCOMPLETE until a real approval flow exists.
id_json=""; id_human=""
record="$(prefix /var/lib/33id/device/device-identity.json)"
key="$(prefix /var/lib/33id/device/device.key.pem)"
if [ ! -e "$record" ] && [ ! -L "$record" ] && [ ! -e "$key" ] && [ ! -L "$key" ]; then
    incomplete=1
    id_json="$(status_obj ABSENT "no local device identity under ${ROOT} (first boot creates a local-unapproved one; not authentication)")"
    id_human="identity:    ABSENT (no local device identity; first boot creates a local-unapproved one)"
else
    helper="$(find_helper awe-device-identity)"
    if [ -z "$helper" ]; then
        incomplete=1
        id_json="$(status_obj UNVERIFIED "identity files present but awe-device-identity not found; identity NOT verified")"
        id_human="identity:    UNVERIFIED (awe-device-identity not found; identity NOT verified)"
    else
        out="$(sh "$helper" verify --root "$ROOT" 2>&1)"; rc=$?
        if [ "$rc" -eq 0 ]; then
            case "$out" in
                *"Device identity consistent: 33id:ed25519:"*"local-unapproved"*)
                    incomplete=1
                    id_line="$(first_line "$out")"
                    id_json="$(status_obj LOCAL-UNAPPROVED-VERIFIED "${id_line}; keypair/permissions verified locally only — NOT authentication and NOT device approval")"
                    id_human="identity:    LOCAL-UNAPPROVED-VERIFIED (${id_line#Device identity consistent: }; not authentication, not approval)" ;;
                *)
                    hard_fail=1
                    id_json="$(status_obj FAILED "awe-device-identity verify exited 0 with unrecognized output: $(first_line "$out")")"
                    id_human="identity:    FAILED (verify output not trusted: $(first_line "$out"))" ;;
            esac
        else
            case "$out" in
                *"openssl not found"*)
                    incomplete=1
                    id_json="$(status_obj UNVERIFIED "identity present but openssl unavailable; identity NOT verified (fail-closed)")"
                    id_human="identity:    UNVERIFIED (openssl unavailable; identity NOT verified)" ;;
                *)
                    hard_fail=1
                    id_json="$(status_obj FAILED "$(first_line "$out")")"
                    id_human="identity:    FAILED ($(first_line "$out"))" ;;
            esac
        fi
    fi
fi
add_human "$id_human"

# --- AWENET ----------------------------------------------------------------
# Delegated to awe-awenet-status so the aggregate can never claim more
# than that surface does: CONNECTED-UNVERIFIED still proves nothing
# (no peer handshake), NOT-CONNECTED is the honest shipped state, and
# MISCONFIGURED / unparsable config is a hard failure.
net_json=""; net_human=""
helper="$(find_helper awe-awenet-status)"
if [ -z "$helper" ]; then
    incomplete=1
    net_json="$(status_obj UNAVAILABLE "awe-awenet-status not found; AWENET state NOT checked (assume NOT-CONNECTED)")"
    net_human="awenet:      UNAVAILABLE (awe-awenet-status not found; assume NOT-CONNECTED)"
else
    out="$(sh "$helper" --root "$ROOT" --json 2>&1)"; rc=$?
    line="$(first_line "$out")"
    status="$(json_str "$out" status)"
    case "$out" in
        '{"tool":"awe-awenet-status",'*'"connectivityProven":false,'*\}) ;;
        *) status="" ;;
    esac
    single_line "$out" || status=""
    detail="$(json_str "$out" detail)"
    case "${rc}:${status}" in
        0:CONNECTED-UNVERIFIED)
            incomplete=1; net_json="$out"
            net_human="awenet:      CONNECTED-UNVERIFIED (client enabled; no peer handshake performed, connectivity NOT proven)" ;;
        3:NOT-CONNECTED)
            incomplete=1; net_json="$out"
            net_human="awenet:      NOT-CONNECTED (no AWENET connectivity; nothing simulated)" ;;
        4:MISCONFIGURED)
            hard_fail=1; net_json="$out"
            net_human="awenet:      MISCONFIGURED (${detail})" ;;
        *)
            hard_fail=1
            net_json="$(status_obj FAILED "awe-awenet-status exit ${rc} with unrecognized/contradictory output: ${line}")"
            net_human="awenet:      FAILED (awe-awenet-status exit ${rc}, output not trusted: ${line})" ;;
    esac
fi
add_human "$net_human"

# --- aggregate ---------------------------------------------------------------
if [ "$hard_fail" -gt 0 ]; then
    overall="FAIL"; exit_code=1
elif [ "$incomplete" -gt 0 ]; then
    overall="INCOMPLETE"; exit_code=3
else
    overall="OK"; exit_code=0
fi

if [ "$JSON" -eq 1 ]; then
    printf '{"tool":"awe-system-status","root":"%s","status":"%s","surfaces":{"packages":%s,"diagnostics":%s,"identity":%s,"awenet":%s}}\n' \
        "$(json_escape "$ROOT")" "$overall" \
        "$pkg_json" "$diag_json" "$id_json" "$net_json"
else
    echo "AWEOS System Status (root: ${ROOT})"
    printf '%s\n' "$human_lines"
    case "$overall" in
        FAIL) echo "Overall: FAIL (a surface reported corruption, misconfiguration or a failing check; system is NOT verified healthy)" ;;
        INCOMPLETE) echo "Overall: INCOMPLETE (no hard failure, but a surface is absent, unavailable, unverified or not connected; not a health claim)" ;;
        OK) echo "Overall: OK (every surface verified with nothing outstanding)" ;;
    esac
fi
exit "$exit_code"
