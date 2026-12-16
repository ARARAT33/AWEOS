#!/bin/sh
# AWEOS local 33ID device identity — first slice, local-only.
#
# Usage: awe-device-identity <init|show|verify|announce> [--state-dir DIR] [--root DIR]
#        awe-device-identity verify-announcement FILE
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
# `announce` emits a 33ID peer-identity announcement v1 (project
# AWEOS, subjectKind aweos-device): a self-signed, 1-hour statement of
# key possession, status always local-unapproved, verifiable with
# 33ID- tools/peer-identity-check.mjs. It approves nothing.
# `verify-announcement FILE` is the consuming side: it fully verifies
# a peer/device announcement (signature, identity derivation, expiry,
# local-unapproved only) and reports key possession only. It grants
# no approval, admission, or authentication.
# Approval, challenge-response proofs, rotation, revocation and
# recovery remain unimplemented. This script fails closed: without
# openssl it refuses to generate anything, and it never overwrites an
# existing identity.
set -u

cmd=""
announcement_file=""
STATE_DIR="${AWEOS_33ID_STATE_DIR:-/var/lib/33id/device}"
while [ $# -gt 0 ]; do
    case "$1" in
        init|show|verify|announce)
            [ -z "$cmd" ] || { echo "ERROR: multiple commands given" >&2; exit 2; }
            cmd="$1"; shift ;;
        verify-announcement)
            [ -z "$cmd" ] || { echo "ERROR: multiple commands given" >&2; exit 2; }
            [ $# -ge 2 ] || { echo "ERROR: verify-announcement requires a FILE" >&2; exit 2; }
            cmd="$1"; announcement_file="$2"; shift 2 ;;
        --state-dir)
            [ $# -ge 2 ] || { echo "ERROR: --state-dir requires a directory" >&2; exit 2; }
            STATE_DIR="$2"; shift 2 ;;
        --state-dir=*) STATE_DIR="${1#--state-dir=}"; shift ;;
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            root="${2%/}"; STATE_DIR="${root}/var/lib/33id/device"; shift 2 ;;
        --root=*) root="${1#--root=}"; STATE_DIR="${root%/}/var/lib/33id/device"; shift ;;
        -h|--help)
            echo "Usage: awe-device-identity <init|show|verify|announce|verify-announcement FILE> [--state-dir DIR] [--root DIR]"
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
json_num() { # file field -> value or empty
    sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\\([0-9][0-9]*\\).*/\\1/p" "$1" | head -n 1
}
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null || echo ""; }

# The state directory itself must never be a symlink: init would
# chmod the link target to 0700 and write the private key outside
# the intended directory, and verify/show would trust files outside
# it. (awe-firstboot-identity already refuses this; the direct tool
# must too, since it is also run by hand and from diagnostics.)
[ ! -L "$STATE_DIR" ] \
    || die "identity state directory is a symlink (${STATE_DIR}); refusing to follow it (fail-closed)"

# A key is an Ed25519 key only if openssl says so AND its DER
# SubjectPublicKeyInfo is the 44-byte Ed25519 form. Without this,
# verify derived identityId/publicKey from the last 32 DER bytes of
# ANY key type, so an EC/RSA/X25519 key with a crafted record
# verified as a 33id:ed25519: identity. Length alone is not enough:
# X25519 SPKI is also 44 bytes, hence the algorithm header check.
require_ed25519_key() { # private-key-file
    header="$(openssl pkey -in "$1" -text -noout 2>/dev/null | head -n 1)"
    case "$header" in
        "ED25519 Private-Key:"*) ;;
        *) die "private key at $1 is not an Ed25519 key; refusing to trust this identity" ;;
    esac
    der_len="$(openssl pkey -in "$1" -pubout -outform DER 2>/dev/null | wc -c | tr -d ' ')"
    [ "$der_len" = "44" ] \
        || die "private key at $1 does not have the 44-byte Ed25519 public-key form; refusing to trust this identity"
}

case "$cmd" in
init)
    require_openssl
    [ ! -e "$KEY_FILE" ] && [ ! -L "$KEY_FILE" ] \
        && [ ! -e "$RECORD_FILE" ] && [ ! -L "$RECORD_FILE" ] \
        || die "device identity already exists in ${STATE_DIR}; refusing to overwrite (delete it manually only if you intend to abandon this identity)"
    mkdir -p "$STATE_DIR" || die "cannot create state directory ${STATE_DIR}"
    # Re-check after creation: a symlink planted between the check
    # above and mkdir must not redirect the chmod/key write below.
    { [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ]; } \
        || die "identity state directory ${STATE_DIR} is not a real directory; no identity created"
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
    require_ed25519_key "$tmp_key"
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
    [ ! -L "$RECORD_FILE" ] \
        || die "identity record is a symlink (${RECORD_FILE}); refusing to trust it (fail-closed)"
    { [ -f "$RECORD_FILE" ] && [ -s "$RECORD_FILE" ]; } \
        || die "no device identity record at ${RECORD_FILE} (run: awe-device-identity init)"
    cat "$RECORD_FILE"
    ;;
verify|announce)
    require_openssl
    [ ! -L "$KEY_FILE" ] \
        || die "private key is a symlink (${KEY_FILE}); refusing to trust it (fail-closed)"
    [ ! -L "$RECORD_FILE" ] \
        || die "identity record is a symlink (${RECORD_FILE}); refusing to trust it (fail-closed)"
    { [ -f "$KEY_FILE" ] && [ -s "$KEY_FILE" ]; } || die "private key missing or empty at ${KEY_FILE}"
    { [ -f "$RECORD_FILE" ] && [ -s "$RECORD_FILE" ]; } || die "identity record missing or empty at ${RECORD_FILE}"
    # init and the rootfs ship the state directory 0700; a loosened
    # directory means other users could traverse to (and replace
    # files beside) the private key, so verify fails closed on it
    # the same way it does on a loosened key file.
    dir_mode="$(file_mode "$STATE_DIR")"
    [ "$dir_mode" = "700" ] \
        || die "state directory permissions are '${dir_mode:-unknown}', expected 700; refusing to trust this identity"
    mode="$(file_mode "$KEY_FILE")"
    [ "$mode" = "600" ] \
        || die "private key permissions are '${mode:-unknown}', expected 600; refusing to trust this identity"
    openssl pkey -in "$KEY_FILE" -noout 2>/dev/null \
        || die "private key at ${KEY_FILE} is not a readable key"
    require_ed25519_key "$KEY_FILE"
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
    # Every other claim-bearing record field must match what init
    # writes: a record claiming approval:"approved", a different
    # algorithm/kind, or an unknown version must not verify, even
    # when identityId/publicKey happen to match the key, because
    # other tools and operators read those fields directly.
    record_version="$(json_num "$RECORD_FILE" version)"
    record_kind="$(json_field "$RECORD_FILE" kind)"
    record_algo="$(json_field "$RECORD_FILE" algorithm)"
    record_approval="$(json_field "$RECORD_FILE" approval)"
    [ "$record_version" = "1" ] \
        || die "unexpected identity record version '${record_version:-missing}'; only version 1 is supported"
    [ "$record_kind" = "aweos-device-identity" ] \
        || die "unexpected identity record kind '${record_kind}'"
    [ "$record_algo" = "Ed25519" ] \
        || die "unexpected identity algorithm '${record_algo}'; only Ed25519 is supported"
    [ "$record_approval" = "not-approved" ] \
        || die "unexpected identity approval '${record_approval}'; a local identity is never approved"
    if [ "$cmd" = "verify" ]; then
        echo "Device identity consistent: ${expected_id}"
        echo "Status: local-unapproved (keypair and permissions verified locally;"
        echo "this is NOT authentication and NOT device approval)."
        exit 0
    fi
    # announce: only a fully consistent local identity may announce.
    issued_epoch="$(date -u '+%s' 2>/dev/null)" || die "cannot read current time; no announcement emitted"
    case "$issued_epoch" in ''|*[!0-9]*) die "cannot read current time; no announcement emitted" ;; esac
    expires_epoch=$((issued_epoch + 3600))
    issued_iso="$(date -u -d "@${issued_epoch}" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" \
        || die "cannot format announcement timestamps; no announcement emitted"
    expires_iso="$(date -u -d "@${expires_epoch}" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" \
        || die "cannot format announcement timestamps; no announcement emitted"
    nonce="$(openssl rand 32 2>/dev/null | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
    [ "${#nonce}" -eq 43 ] || die "cannot generate announcement nonce; no announcement emitted"
    payload_file="$(mktemp 2>/dev/null)" || die "cannot create temporary payload file; no announcement emitted"
    trap 'rm -f "$payload_file"' EXIT INT TERM
    printf '33id-peer-announcement-v1\n%s\nAWEOS\naweos-device\nlocal-unapproved\n%s\naweos-device\n%s\n%s' \
        "$expected_id" "$nonce" "$issued_epoch" "$expires_epoch" > "$payload_file" \
        || die "cannot write announcement payload; no announcement emitted"
    signature="$(openssl pkeyutl -sign -inkey "$KEY_FILE" -rawin -in "$payload_file" 2>/dev/null \
        | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
    rm -f "$payload_file"; trap - EXIT INT TERM
    [ "${#signature}" -eq 86 ] || die "announcement signing failed; no announcement emitted"
    cat <<EOF
{
  "version": 1,
  "kind": "33id-peer-identity-announcement",
  "algorithm": "Ed25519",
  "identityId": "${expected_id}",
  "publicKey": "${expected_pub}",
  "project": "AWEOS",
  "subjectKind": "aweos-device",
  "status": "local-unapproved",
  "capabilities": ["aweos-device"],
  "nonce": "${nonce}",
  "issuedAt": "${issued_iso}",
  "expiresAt": "${expires_iso}",
  "issuedAtEpoch": ${issued_epoch},
  "expiresAtEpoch": ${expires_epoch},
  "signature": "${signature}",
  "note": "Self-signed identity announcement. local-unapproved: no party has approved this peer/device; this is not authentication of any account."
}
EOF
    ;;
verify-announcement)
    require_openssl
    [ -f "$announcement_file" ] && [ ! -L "$announcement_file" ] \
        || die "announcement file missing or a symlink; refusing (fail-closed)"
    f="$announcement_file"
    [ "$(json_num "$f" version)" = "1" ] || die "announcement version must be 1"
    [ "$(json_field "$f" kind)" = "33id-peer-identity-announcement" ] \
        || die "announcement kind mismatch"
    [ "$(json_field "$f" algorithm)" = "Ed25519" ] || die "announcement algorithm must be Ed25519"
    [ "$(json_field "$f" status)" = "local-unapproved" ] \
        || die "announcement status must be local-unapproved; it can never claim approval"
    project="$(json_field "$f" project)"
    subject="$(json_field "$f" subjectKind)"
    case "$project:$subject" in
        AWENET:awenet-peer|AWEOS:aweos-device|AWE_OS_Cellkernel:cellkernel-node|33ID-:33id-governance) ;;
        *) die "announcement project/subjectKind pair is outside the four-project contract" ;;
    esac
    identity_id_field="$(json_field "$f" identityId)"
    public_key="$(json_field "$f" publicKey)"
    nonce="$(json_field "$f" nonce)"
    signature="$(json_field "$f" signature)"
    issued_epoch="$(json_num "$f" issuedAtEpoch)"
    expires_epoch="$(json_num "$f" expiresAtEpoch)"
    for v in "$public_key" "$nonce"; do
        [ "${#v}" -eq 43 ] || die "announcement publicKey/nonce must be 43-char base64url"
        case "$v" in *[!A-Za-z0-9_-]*) die "announcement publicKey/nonce charset invalid" ;; esac
    done
    [ "${#signature}" -eq 86 ] || die "announcement signature must be 86-char base64url"
    case "$signature" in *[!A-Za-z0-9_-]*) die "announcement signature charset invalid" ;; esac
    case "$issued_epoch:$expires_epoch" in *[!0-9:]*) die "announcement epochs must be integers" ;; esac
    [ -n "$issued_epoch" ] && [ -n "$expires_epoch" ] || die "announcement epochs missing"
    now_epoch="$(date -u '+%s' 2>/dev/null)" || die "cannot read current time; refusing"
    case "$now_epoch" in ''|*[!0-9]*) die "cannot read current time; refusing" ;; esac
    [ "$expires_epoch" -gt "$issued_epoch" ] || die "announcement expiry must be after issue"
    [ $((expires_epoch - issued_epoch)) -le 604800 ] || die "announcement TTL exceeds 7 days"
    [ "$now_epoch" -lt "$expires_epoch" ] || die "announcement has expired"
    [ "$now_epoch" -ge "$issued_epoch" ] || die "announcement is not yet valid"
    note="$(json_field "$f" note)"
    if [ -n "$note" ] && [ "$note" != "Self-signed identity announcement. local-unapproved: no party has approved this peer/device; this is not authentication of any account." ]; then
        die "announcement note must be the canonical local-unapproved disclaimer"
    fi
    # Capabilities: strings inside the capabilities array, charset-
    # checked, joined exactly as signed.
    caps_raw="$(tr '\n' ' ' < "$f" | sed -n 's/.*"capabilities"[[:space:]]*:[[:space:]]*\[\([^]]*\)\].*/\1/p')"
    capabilities="$(printf '%s' "$caps_raw" | tr -d ' \t"' | tr ',' '\n' | sed '/^$/d' | paste -sd, -)"
    case "$capabilities" in *[!a-z0-9._/,-]*) die "announcement capabilities charset invalid" ;; esac
    b64url_decode() { # text -> binary on stdout
        printf '%s' "$1" | tr -- '-_' '+/' | awk '{ l=length($0)%4; if (l==2) $0=$0"=="; else if (l==3) $0=$0"="; print }' \
            | openssl base64 -d -A 2>/dev/null
    }
    tmpdir="$(mktemp -d 2>/dev/null)" || die "cannot create temporary directory; refusing"
    trap 'rm -rf "$tmpdir"' EXIT INT TERM
    b64url_decode "$public_key" > "$tmpdir/pub.raw" || die "announcement publicKey does not decode"
    [ "$(wc -c < "$tmpdir/pub.raw" | tr -d ' ')" = "32" ] || die "announcement publicKey must decode to 32 bytes"
    derived="33id:ed25519:$(openssl dgst -sha256 -binary "$tmpdir/pub.raw" | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
    [ "$derived" = "$identity_id_field" ] \
        || die "announcement identityId is not the SHA-256 derivation of publicKey"
    # SPKI DER = fixed Ed25519 prefix + raw key.
    printf '\060\052\060\005\006\003\053\145\160\003\041\000' > "$tmpdir/pub.der"
    cat "$tmpdir/pub.raw" >> "$tmpdir/pub.der"
    printf '33id-peer-announcement-v1\n%s\n%s\n%s\nlocal-unapproved\n%s\n%s\n%s\n%s' \
        "$identity_id_field" "$project" "$subject" "$nonce" "$capabilities" \
        "$issued_epoch" "$expires_epoch" > "$tmpdir/payload"
    b64url_decode "$signature" > "$tmpdir/sig.raw" || die "announcement signature does not decode"
    [ "$(wc -c < "$tmpdir/sig.raw" | tr -d ' ')" = "64" ] || die "announcement signature must decode to 64 bytes"
    openssl pkeyutl -verify -pubin -inkey "$tmpdir/pub.der" -keyform DER -rawin \
        -in "$tmpdir/payload" -sigfile "$tmpdir/sig.raw" >/dev/null 2>&1 \
        || die "announcement signature verification failed"
    rm -rf "$tmpdir"; trap - EXIT INT TERM
    echo "OK: announcement verified for ${identity_id_field} (${project}/${subject}, capabilities: ${capabilities:-none}, expires ${expires_epoch})."
    echo "Status: local-unapproved (key possession only; NOT approval, NOT authentication)."
    ;;
esac
exit 0
