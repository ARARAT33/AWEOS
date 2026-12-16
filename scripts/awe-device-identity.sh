#!/bin/sh
# AWEOS local 33ID device identity — first slice, local-only.
#
# Usage: awe-device-identity <init|show|verify> [--state-dir DIR] [--root DIR]
#   --state-dir DIR  Identity state directory
#                    (default: $AWEOS_33ID_STATE_DIR or /var/lib/33id/device)
#   --root DIR       Use DIR/var/lib/33id/device as the state directory
#                    (for inspecting/testing a rootfs without booting).
#
# What this is: generation and verification of a local Ed25519 device
# keypair following the 33ID local-identity standard
# (identityId = "33id:ed25519:" + base64url(SHA-256(raw public key))).
# The private key is stored 0600 and never printed; the public record
# (device-identity.json) contains no secret material.
#
# What this is NOT: authentication, login, device approval, or account
# linking. A fresh identity is "local-unapproved": no other party has
# approved this device, and possession of the record proves nothing.
# Approval, challenge-response proofs, rotation, revocation and
# recovery remain unimplemented. This script fails closed: without
# openssl it refuses to generate anything, and it never overwrites an
# existing identity.
set -u

cmd=""
STATE_DIR="${AWEOS_33ID_STATE_DIR:-/var/lib/33id/device}"
while [ $# -gt 0 ]; do
    case "$1" in
        init|show|verify)
            [ -z "$cmd" ] || { echo "ERROR: multiple commands given" >&2; exit 2; }
            cmd="$1"; shift ;;
        --state-dir)
            [ $# -ge 2 ] || { echo "ERROR: --state-dir requires a directory" >&2; exit 2; }
            STATE_DIR="$2"; shift 2 ;;
        --state-dir=*) STATE_DIR="${1#--state-dir=}"; shift ;;
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            root="${2%/}"; STATE_DIR="${root}/var/lib/33id/device"; shift 2 ;;
        --root=*) root="${1#--root=}"; STATE_DIR="${root%/}/var/lib/33id/device"; shift ;;
        -h|--help)
            echo "Usage: awe-device-identity <init|show|verify> [--state-dir DIR] [--root DIR]"
            exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$cmd" ] || { echo "ERROR: command required: init, show, or verify" >&2; exit 2; }

KEY_FILE="${STATE_DIR}/device.key.pem"
RECORD_FILE="${STATE_DIR}/device-identity.json"

die() { echo "ERROR: $*" >&2; exit 1; }

require_openssl() {
    command -v openssl >/dev/null 2>&1 \
        || die "openssl not found; refusing to generate or verify a device identity without it (fail-closed)"
}

# Raw 32-byte Ed25519 public key is the tail of the DER SubjectPublicKeyInfo.
raw_pubkey_b64url() { # private-key-file
    openssl pkey -in "$1" -pubout -outform DER 2>/dev/null \
        | tail -c 32 | openssl base64 -A | tr '+/' '-_' | tr -d '='
}
identity_id() { # private-key-file
    digest="$(openssl pkey -in "$1" -pubout -outform DER 2>/dev/null \
        | tail -c 32 | openssl dgst -sha256 -binary \
        | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
    printf '33id:ed25519:%s' "$digest"
}
json_field() { # file field -> value or empty
    sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$1" | head -n 1
}
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null || echo ""; }

case "$cmd" in
init)
    require_openssl
    [ ! -e "$KEY_FILE" ] && [ ! -L "$KEY_FILE" ] \
        && [ ! -e "$RECORD_FILE" ] && [ ! -L "$RECORD_FILE" ] \
        || die "device identity already exists in ${STATE_DIR}; refusing to overwrite (delete it manually only if you intend to abandon this identity)"
    mkdir -p "$STATE_DIR" || die "cannot create state directory ${STATE_DIR}"
    # The state directory holds a private key: if its permissions
    # cannot be restricted to 0700, fail closed instead of proceeding
    # with a world-traversable key directory.
    chmod 0700 "$STATE_DIR" \
        || die "cannot restrict state directory ${STATE_DIR} to 0700; no identity created"
    # Unpredictable mktemp names inside the state directory: a
    # predictable $$-suffixed name could be pre-planted as a symlink
    # redirecting the private-key write outside the state directory.
    tmp_key="$(mktemp "${STATE_DIR}/.device-key.XXXXXX" 2>/dev/null)" \
        || die "cannot create a safe temporary file in ${STATE_DIR}; no identity created"
    tmp_record="$(mktemp "${STATE_DIR}/.device-record.XXXXXX" 2>/dev/null)" \
        || { rm -f "$tmp_key"; die "cannot create a safe temporary file in ${STATE_DIR}; no identity created"; }
    trap 'rm -f "$tmp_key" "$tmp_record"' EXIT INT TERM
    ( umask 077; openssl genpkey -algorithm ED25519 -out "$tmp_key" ) 2>/dev/null \
        || die "openssl Ed25519 key generation failed; no identity created"
    chmod 0600 "$tmp_key" || die "cannot restrict private key permissions; no identity created"
    pub="$(raw_pubkey_b64url "$tmp_key")"
    id="$(identity_id "$tmp_key")"
    [ "${#pub}" -eq 43 ] && [ "${#id}" -eq 56 ] \
        || die "derived public key/identity has unexpected length; no identity created"
    created="$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo unknown)"
    cat > "$tmp_record" <<EOF || die "cannot write identity record; no identity created"
{
  "version": 1,
  "kind": "aweos-device-identity",
  "algorithm": "Ed25519",
  "identityId": "${id}",
  "publicKey": "${pub}",
  "status": "local-unapproved",
  "createdAt": "${created}",
  "approval": "not-approved",
  "note": "Local device key only. This record is not authentication, login, or device approval; no other party has approved this device."
}
EOF
    chmod 0644 "$tmp_record" \
        || die "cannot set identity record permissions; no identity created"
    # Install via hardlink: ln fails if the destination appeared
    # since the existence check, so a concurrent init can never be
    # silently overwritten the way mv would overwrite it.
    ln "$tmp_key" "$KEY_FILE" 2>/dev/null \
        || die "cannot install private key into ${STATE_DIR} (identity may already exist); no identity created"
    rm -f "$tmp_key"
    if ! ln "$tmp_record" "$RECORD_FILE" 2>/dev/null; then
        rm -f "$KEY_FILE"
        die "cannot install identity record; private key removed, no identity created"
    fi
    rm -f "$tmp_record"
    trap - EXIT INT TERM
    echo "Local device identity created (local-unapproved; NOT authenticated or approved)."
    echo "identityId: ${id}"
    echo "Private key: ${KEY_FILE} (0600, never share it)"
    echo "Public record: ${RECORD_FILE}"
    ;;
show)
    [ -f "$RECORD_FILE" ] \
        || die "no device identity record at ${RECORD_FILE} (run: awe-device-identity init)"
    cat "$RECORD_FILE"
    ;;
verify)
    require_openssl
    [ -f "$KEY_FILE" ] || die "private key missing at ${KEY_FILE}"
    [ -f "$RECORD_FILE" ] || die "identity record missing at ${RECORD_FILE}"
    mode="$(file_mode "$KEY_FILE")"
    [ "$mode" = "600" ] \
        || die "private key permissions are '${mode:-unknown}', expected 600; refusing to trust this identity"
    openssl pkey -in "$KEY_FILE" -noout 2>/dev/null \
        || die "private key at ${KEY_FILE} is not a readable key"
    expected_id="$(identity_id "$KEY_FILE")"
    expected_pub="$(raw_pubkey_b64url "$KEY_FILE")"
    record_id="$(json_field "$RECORD_FILE" identityId)"
    record_pub="$(json_field "$RECORD_FILE" publicKey)"
    record_status="$(json_field "$RECORD_FILE" status)"
    [ "$record_id" = "$expected_id" ] \
        || die "identityId mismatch: record has '${record_id}', key derives '${expected_id}'"
    [ "$record_pub" = "$expected_pub" ] \
        || die "publicKey mismatch between record and private key"
    [ "$record_status" = "local-unapproved" ] \
        || die "unexpected identity status '${record_status}'; only local-unapproved is supported (approval is not implemented)"
    echo "Device identity consistent: ${expected_id}"
    echo "Status: local-unapproved (keypair and permissions verified locally;"
    echo "this is NOT authentication and NOT device approval)."
    ;;
esac
exit 0
