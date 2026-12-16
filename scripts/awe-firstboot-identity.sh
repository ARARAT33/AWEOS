#!/bin/sh
# AWEOS first-boot local device identity hook — idempotent, fail-closed.
#
# Usage: awe-firstboot-identity [--root DIR] [--state-dir DIR]
#   --root DIR       Use DIR/var/lib/33id/device as state (rootfs testing)
#   --state-dir DIR  Explicit identity state directory
# Environment:
#   AWEOS_33ID_STATE_DIR   default state dir override
#   AWEOS_DEVICE_IDENTITY_BIN  path to awe-device-identity (default: PATH,
#                              then /usr/bin/awe-device-identity)
#
# Behavior:
#   - Identity record + private key both present: verify them; success is
#     reported as local-unapproved, never as authentication/approval.
#   - Neither present: create a fresh local-unapproved identity via
#     awe-device-identity init (which fails closed without openssl).
#   - Exactly one present (partial/corrupt state): FAIL, change nothing.
#     A first-boot hook must never silently replace a half-lost identity.
#   - Symlinked/non-regular key, record, or state directory: FAIL,
#     change nothing (a planted symlink must not redirect the private
#     key write or make verification trust a file outside the state dir).
#   - openssl missing: reported as not-available (distinct from a
#     corrupt identity); nothing is created or modified.
# Exit status is non-zero on any failure so init/systemd can log it;
# callers decide whether boot continues (identity is not a boot gate).
set -u

STATE_DIR="${AWEOS_33ID_STATE_DIR:-/var/lib/33id/device}"
while [ $# -gt 0 ]; do
    case "$1" in
        --state-dir)
            [ $# -ge 2 ] || { echo "ERROR: --state-dir requires a directory" >&2; exit 2; }
            STATE_DIR="$2"; shift 2 ;;
        --state-dir=*) STATE_DIR="${1#--state-dir=}"; shift ;;
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            STATE_DIR="${2%/}/var/lib/33id/device"; shift 2 ;;
        --root=*) STATE_DIR="${1#--root=}"; STATE_DIR="${STATE_DIR%/}/var/lib/33id/device"; shift ;;
        -h|--help)
            echo "Usage: awe-firstboot-identity [--root DIR] [--state-dir DIR]"; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done

IDENTITY_BIN="${AWEOS_DEVICE_IDENTITY_BIN:-}"
if [ -z "$IDENTITY_BIN" ]; then
    if command -v awe-device-identity >/dev/null 2>&1; then
        IDENTITY_BIN="awe-device-identity"
    elif [ -f /usr/bin/awe-device-identity ] && [ -s /usr/bin/awe-device-identity ] && [ -x /usr/bin/awe-device-identity ]; then
        IDENTITY_BIN="/usr/bin/awe-device-identity"
    else
        echo "ERROR: awe-device-identity not found; cannot create or verify a local device identity (fail-closed)" >&2
        exit 1
    fi
fi
# A path must be a non-empty executable regular file (bare [ -x ] is
# true for directories; an empty executable runs nothing and would
# fake identity creation). A bare name is resolved via PATH.
case "$IDENTITY_BIN" in
    */*) { [ -f "$IDENTITY_BIN" ] && [ -s "$IDENTITY_BIN" ] && [ -x "$IDENTITY_BIN" ]; } ;;
    *) command -v "$IDENTITY_BIN" >/dev/null 2>&1 ;;
esac || {
    echo "ERROR: awe-device-identity is not an executable regular file: ${IDENTITY_BIN}" >&2; exit 1; }

KEY_FILE="${STATE_DIR}/device.key.pem"
RECORD_FILE="${STATE_DIR}/device-identity.json"
if [ -L "$STATE_DIR" ]; then
    echo "ERROR: identity state directory is a symlink (${STATE_DIR}); refusing to follow it (fail-closed)" >&2
    exit 1
fi
for f in "$KEY_FILE" "$RECORD_FILE"; do
    if [ -L "$f" ]; then
        echo "ERROR: identity file is a symlink (${f}); refusing to trust or replace it (fail-closed)" >&2
        exit 1
    fi
    if [ -e "$f" ] && [ ! -f "$f" ]; then
        echo "ERROR: identity path exists but is not a regular file (${f}); leaving it untouched (fail-closed)" >&2
        exit 1
    fi
done
have_key=0; have_record=0
[ -f "$KEY_FILE" ] && have_key=1
[ -f "$RECORD_FILE" ] && have_record=1

if [ "$have_key" -eq 1 ] && [ "$have_record" -eq 1 ]; then
    if "$IDENTITY_BIN" verify --state-dir "$STATE_DIR"; then
        echo "First-boot identity: existing local device identity verified (local-unapproved; not authentication or approval)."
        exit 0
    fi
    if ! command -v openssl >/dev/null 2>&1; then
        echo "ERROR: openssl not found; existing local device identity cannot be verified on this system (not-available; identity left untouched)" >&2
        exit 1
    fi
    echo "ERROR: existing device identity failed verification; leaving it untouched (fail-closed)" >&2
    exit 1
fi

if [ "$have_key" -ne "$have_record" ]; then
    echo "ERROR: partial device identity state in ${STATE_DIR} (key present: ${have_key}, record present: ${have_record}); refusing to overwrite or complete it automatically" >&2
    exit 1
fi

if ! command -v openssl >/dev/null 2>&1; then
    echo "ERROR: openssl not found; local device identity cannot be generated on this system (not-available; fail-closed). Ship openssl in the rootfs or port awe-device-identity to a native binary." >&2
    exit 1
fi

if "$IDENTITY_BIN" init --state-dir "$STATE_DIR"; then
    echo "First-boot identity: created local-unapproved device identity."
    exit 0
fi
echo "ERROR: device identity creation failed; no identity was created (fail-closed)" >&2
exit 1
