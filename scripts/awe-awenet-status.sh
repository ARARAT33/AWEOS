#!/bin/sh
# AWEOS AWENET integration surface — honest status, no fake connectivity.
#
# Usage: awe-awenet-status [--root DIR] [--json]
#   --json  Emit one JSON object (tool/status/enabled/client/
#           clientInstalled/connectivityProven/detail); exit status
#           unchanged. connectivityProven is always false here: only
#           a real peer handshake may prove connectivity.
# Config: /etc/aweos/awenet.conf with keys:
#   AWENET_ENABLED=false   master switch (default false)
#   AWENET_CLIENT=none     client binary name under /usr/bin, or "none"
#
# There is currently NO AWENET client in AWEOS. This script defines the
# configuration/status contract a future client must satisfy and reports
# reality until then:
#   exit 0  CONNECTED-UNVERIFIED  client present+enabled (connectivity is
#                                 still not proven by this script)
#   exit 3  NOT-CONNECTED         disabled or no client (the honest state)
#   exit 4  MISCONFIGURED         enabled=true but client missing/invalid
#   exit 2  usage/config parse error
# It never prints CONNECTED without a client binary, and even then it
# says UNVERIFIED: only a real peer handshake may claim connectivity.
set -u

ROOT="/"
JSON=0
while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            ROOT="$2"; shift 2 ;;
        --root=*) ROOT="${1#--root=}"; shift ;;
        --json) JSON=1; shift ;;
        -h|--help) echo "Usage: awe-awenet-status [--root DIR] [--json]"; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ "$ROOT" != "/" ] && ROOT="${ROOT%/}"
prefix() { if [ "$ROOT" = "/" ]; then printf '%s' "$1"; else printf '%s%s' "$ROOT" "$1"; fi; }

# Same JSON-escaping contract as awe-packages-status/awe-system-status.
json_tab=$(printf '\t'); json_cr=$(printf '\r')
json_escape() {
    printf '%s' "$1" \
        | tr '\n\001-\010\013\014\016-\037\177' ' ' \
        | sed "s/\\\\/\\\\\\\\/g; s/\"/\\\\\"/g; s/${json_tab}/\\\\t/g; s/${json_cr}/\\\\r/g"
}
# emit STATUS DETAIL EXIT — human line, or one JSON object with --json.
# enabled/client/client_installed are read from globals set before use;
# config-parse errors emit ERROR with the raw (escaped) values seen.
enabled="false"; client="none"; client_installed=false
emit() {
    if [ "$JSON" -eq 1 ]; then
        printf '{"tool":"awe-awenet-status","status":"%s","enabled":%s,"client":"%s","clientInstalled":%s,"connectivityProven":false,"detail":"%s"}\n' \
            "$1" "$enabled" "$(json_escape "$client")" "$client_installed" "$(json_escape "$2")"
    elif [ "$1" = ERROR ]; then
        echo "ERROR: $2" >&2
    else
        echo "$1: $2"
    fi
    exit "$3"
}

CONFIG="$(prefix /etc/aweos/awenet.conf)"
if [ -e "$CONFIG" ] || [ -L "$CONFIG" ]; then
    # A present-but-unreadable-as-file config (directory, FIFO, empty)
    # is a misconfiguration, not silently "disabled".
    { [ -f "$CONFIG" ] && [ -s "$CONFIG" ]; } \
        || emit ERROR "AWENET config ${CONFIG} exists but is not a non-empty regular file" 2
    while IFS='=' read -r key value || [ -n "$key" ]; do
        case "$key" in
            ''|'#'*) continue ;;
            AWENET_ENABLED) enabled="$value" ;;
            AWENET_CLIENT) client="$value" ;;
            *) emit ERROR "unknown key in ${CONFIG}: ${key}" 2 ;;
        esac
    done < "$CONFIG"
fi

case "$enabled" in
    true|false) ;;
    *) bad_enabled="$enabled"; enabled=false
       emit ERROR "AWENET_ENABLED must be true or false, got '${bad_enabled}'" 2 ;;
esac
# Same plain-name contract aweos-diagnostics enforces for this config:
# '.' and '..' contain no slash yet resolve to directories, and any
# other punctuation has no business in a binary name.
case "$client" in
    ''|.|..|*[!A-Za-z0-9._+-]*)
        emit ERROR "AWENET_CLIENT must be a plain binary name or 'none', got '${client}'" 2 ;;
esac

# A client is installed only if it is a non-empty executable REGULAR
# file. Bare [ -x ] is true for directories (search permission), so a
# directory named /usr/bin/awenetd — or a FIFO, or a zero-byte chmod +x
# file (which executes nothing) — would otherwise report
# CONNECTED-UNVERIFIED/clientInstalled:true with no client present.
client_installed_file() { [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ]; }

client_path=""
if [ "$client" != "none" ]; then
    client_path="$(prefix "/usr/bin/${client}")"
    client_installed_file "$client_path" && client_installed=true
fi

if [ "$enabled" = "true" ]; then
    if [ "$client" = "none" ] || ! client_installed_file "$client_path"; then
        emit MISCONFIGURED "AWENET_ENABLED=true but no executable AWENET client at ${client_path:-<none configured>}; refusing to claim connectivity." 4
    fi
    emit CONNECTED-UNVERIFIED "AWENET client ${client_path} is installed and enabled, but this script does not perform a peer handshake; connectivity is NOT proven." 0
fi

if [ "$client" != "none" ] && client_installed_file "$client_path"; then
    emit NOT-CONNECTED "AWENET client ${client_path} is installed but AWENET_ENABLED=false in ${CONFIG}." 3
else
    emit NOT-CONNECTED "no AWENET client is integrated in AWEOS yet (config: ${CONFIG}, enabled=${enabled}, client=${client}). Decentralized networking is not available; nothing is simulated." 3
fi
