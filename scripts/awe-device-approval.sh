#!/bin/sh
# AWEOS local device approval — local-only slice, honestly labeled.
#
# Usage: awe-device-approval <request|grant|verify|show>
#          [--state-dir DIR] [--root DIR] [--scope SCOPE]
#          [--ttl-minutes N]
#
# Flow: `request` creates a signed approval request following the 33ID
# identity-proof format (version/algorithm/identityId/challenge/
# audience/issuedAt/expiresAt/publicKey/signature, Ed25519). `grant`
# is a LOCAL operator action: it verifies the request proof and expiry,
# then writes a signed local grant record. `verify` re-checks the grant
# signature, identity binding and expiry, fail-closed.
#
# What this is NOT: remote authentication, account approval, or proof
# that any other party approved this device. The grant is signed by the
# device's own key and only records a local operator decision
# ("approved-local-only"). A remote approver flow remains unimplemented.
set -u

cmd=""; SCOPE="local-device-use"; TTL_MIN=""
STATE_DIR="${AWEOS_33ID_STATE_DIR:-/var/lib/33id/device}"
while [ $# -gt 0 ]; do
    case "$1" in
        request|grant|verify|show)
            [ -z "$cmd" ] || { echo "ERROR: multiple commands given" >&2; exit 2; }
            cmd="$1"; shift ;;
        --state-dir) [ $# -ge 2 ] || exit 2; STATE_DIR="$2"; shift 2 ;;
        --state-dir=*) STATE_DIR="${1#--state-dir=}"; shift ;;
        --root) [ $# -ge 2 ] || exit 2; STATE_DIR="${2%/}/var/lib/33id/device"; shift 2 ;;
        --root=*) r="${1#--root=}"; STATE_DIR="${r%/}/var/lib/33id/device"; shift ;;
        --scope) [ $# -ge 2 ] || exit 2; SCOPE="$2"; shift 2 ;;
        --ttl-minutes) [ $# -ge 2 ] || exit 2; TTL_MIN="$2"; shift 2 ;;
        -h|--help) echo "Usage: awe-device-approval <request|grant|verify|show> [--state-dir DIR] [--root DIR] [--scope SCOPE] [--ttl-minutes N]"; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$cmd" ] || { echo "ERROR: command required: request, grant, verify, or show" >&2; exit 2; }

KEY_FILE="${STATE_DIR}/device.key.pem"
RECORD_FILE="${STATE_DIR}/device-identity.json"
REQUEST_FILE="${STATE_DIR}/approval-request.json"
GRANT_FILE="${STATE_DIR}/approval-grant.json"
AUDIENCE="https://33id.awe/local-device-approval"

die() { echo "ERROR: $*" >&2; exit 1; }
command -v openssl >/dev/null 2>&1 || die "openssl not found; approval flow fails closed without it"
# The clock override is a test hook; a malformed or absurd value must
# fail closed rather than wrap shell arithmetic in expiry checks.
if [ -n "${AWEOS_NOW_EPOCH:-}" ]; then
    case "$AWEOS_NOW_EPOCH" in
        *[!0-9]*) die "AWEOS_NOW_EPOCH must be a Unix epoch integer" ;;
    esac
    [ "${#AWEOS_NOW_EPOCH}" -le 10 ] || die "AWEOS_NOW_EPOCH is out of range"
fi
now_epoch() { printf '%s' "${AWEOS_NOW_EPOCH:-$(date -u +%s)}"; }
# Epoch fields read from request/grant JSON: digits, at most 10, so
# duration arithmetic can never overflow into a passing value.
valid_epoch() { # value label
    case "$1" in ''|*[!0-9]*) die "$2 is not a valid epoch" ;; esac
    [ "${#1}" -le 10 ] || die "$2 is out of range"
}
valid_scope() { # value
    case "$1" in *[!A-Za-z0-9._:/-]*|'') return 1 ;; esac
    [ "${#1}" -le 64 ]
}
iso_of() { date -u -d "@$1" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -r "$1" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || die "cannot format timestamp"; }
json_field() { sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$1" | head -n 1; }
json_num() { sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\\([0-9][0-9]*\\).*/\\1/p" "$1" | head -n 1; }
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
valid_ttl() { # value default max
    v="${1:-$2}"
    case "$v" in ''|*[!0-9]*) die "ttl-minutes must be a positive integer" ;; esac
    [ "$v" -ge 1 ] && [ "$v" -le "$3" ] || die "ttl-minutes must be between 1 and $3"
    printf '%s' "$v"
}
sign_payload() { # payload -> base64url signature with device key
    # Ed25519 one-shot signing needs a seekable input file, not a pipe.
    # Check openssl's own exit status: piping straight into b64url
    # would mask a signing failure behind the encoder's success.
    tmpf="$(mktemp)" || return 1
    printf '%s' "$1" > "$tmpf" || { rm -f "$tmpf"; return 1; }
    if ! openssl pkeyutl -sign -inkey "$KEY_FILE" -rawin -in "$tmpf" \
            > "$tmpf.sig" 2>/dev/null; then
        rm -f "$tmpf" "$tmpf.sig"; return 1
    fi
    b64url < "$tmpf.sig"
    rm -f "$tmpf" "$tmpf.sig"
}
pubkey_pem() { # raw-public-key-b64url outfile
    # DER SubjectPublicKeyInfo prefix for Ed25519 + 32 raw bytes.
    { printf '\060\052\060\005\006\003\053\145\160\003\041\000'
      printf '%s' "$1" | tr -- '-_' '+/' | awk '{ l=length($0)%4; if (l==2) $0=$0"=="; else if (l==3) $0=$0"="; print }' \
        | openssl base64 -d -A 2>/dev/null
    } > "$2.der" || return 1
    { echo "-----BEGIN PUBLIC KEY-----"
      openssl base64 -in "$2.der" 2>/dev/null
      echo "-----END PUBLIC KEY-----"
    } > "$2" || return 1
    rm -f "$2.der"
}
verify_sig() { # payload signature-b64url publickey-b64url
    tmpd="$(mktemp -d)" || return 1
    printf '%s' "$1" > "$tmpd/payload" || { rm -rf "$tmpd"; return 1; }
    printf '%s' "$2" | tr -- '-_' '+/' | awk '{ l=length($0)%4; if (l==2) $0=$0"=="; else if (l==3) $0=$0"="; print }' \
        | openssl base64 -d -A > "$tmpd/sig" 2>/dev/null \
        || { rm -rf "$tmpd"; return 1; }
    # Ed25519 signatures are exactly 64 bytes; anything else is not
    # a signature this flow could have produced.
    [ "$(wc -c < "$tmpd/sig" | tr -d ' ')" = "64" ] \
        || { rm -rf "$tmpd"; return 1; }
    pubkey_pem "$3" "$tmpd/pub.pem" || { rm -rf "$tmpd"; return 1; }
    openssl pkeyutl -verify -pubin -inkey "$tmpd/pub.pem" -rawin \
        -in "$tmpd/payload" -sigfile "$tmpd/sig" >/dev/null 2>&1
    rc=$?; rm -rf "$tmpd"; return $rc
}
require_identity() {
    # Symlinked state dir/key/record are never trusted: they would
    # make signing use, and grants bind to, files outside the state
    # directory (same rule as awe-device-identity/awe-firstboot).
    [ ! -L "$STATE_DIR" ] && [ ! -L "$KEY_FILE" ] && [ ! -L "$RECORD_FILE" ] \
        || die "identity state directory, key, or record is a symlink in ${STATE_DIR}; refusing (fail-closed)"
    [ -f "$KEY_FILE" ] && [ -s "$KEY_FILE" ] && [ -f "$RECORD_FILE" ] && [ -s "$RECORD_FILE" ] \
        || die "no local device identity in ${STATE_DIR} (run awe-device-identity init first)"
    mode="$(stat -c '%a' "$KEY_FILE" 2>/dev/null || echo "")"
    [ "$mode" = "600" ] || die "private key permissions are '${mode:-unknown}', expected 600; refusing"
    REC_ID="$(json_field "$RECORD_FILE" identityId)"
    REC_PUB="$(json_field "$RECORD_FILE" publicKey)"
    rec_status="$(json_field "$RECORD_FILE" status)"
    rec_algo="$(json_field "$RECORD_FILE" algorithm)"
    rec_kind="$(json_field "$RECORD_FILE" kind)"
    rec_approval="$(json_field "$RECORD_FILE" approval)"
    [ -n "$REC_ID" ] && [ -n "$REC_PUB" ] || die "identity record is incomplete"
    [ "$rec_status" = "local-unapproved" ] \
        || die "unexpected identity status '${rec_status}'; only local-unapproved is supported"
    [ "$rec_algo" = "Ed25519" ] || die "unexpected identity algorithm '${rec_algo}'"
    [ "$rec_kind" = "aweos-device-identity" ] \
        || die "unexpected identity record kind '${rec_kind}'"
    [ "$rec_approval" = "not-approved" ] \
        || die "unexpected identity approval '${rec_approval}'; a local identity is never approved"
    case "$REC_ID" in
        33id:ed25519:*) [ "${#REC_ID}" -eq 56 ] || die "identityId has unexpected length" ;;
        *) die "identityId is not a 33id:ed25519: identifier" ;;
    esac
    case "$REC_PUB" in *[!A-Za-z0-9_-]*) die "publicKey is not base64url" ;; esac
    [ "${#REC_PUB}" -eq 43 ] || die "publicKey has unexpected length"
    # Bind the record to the actual private key before signing
    # anything with it: the key must really be Ed25519 (44-byte
    # SPKI; X25519 is also 44 bytes, hence the header check) and
    # the record's identityId/publicKey must derive from it. A
    # swapped key or forged record must fail here, not produce a
    # request/grant that binds one identity to another's key.
    header="$(openssl pkey -in "$KEY_FILE" -text -noout 2>/dev/null | head -n 1)"
    case "$header" in
        "ED25519 Private-Key:"*) ;;
        *) die "private key at ${KEY_FILE} is not an Ed25519 key; refusing" ;;
    esac
    der_len="$(openssl pkey -in "$KEY_FILE" -pubout -outform DER 2>/dev/null | wc -c | tr -d ' ')"
    [ "$der_len" = "44" ] \
        || die "private key at ${KEY_FILE} does not have the 44-byte Ed25519 public-key form; refusing"
    key_pub="$(openssl pkey -in "$KEY_FILE" -pubout -outform DER 2>/dev/null \
        | tail -c 32 | b64url)"
    key_id="33id:ed25519:$(openssl pkey -in "$KEY_FILE" -pubout -outform DER 2>/dev/null \
        | tail -c 32 | openssl dgst -sha256 -binary | b64url)"
    [ "$REC_PUB" = "$key_pub" ] \
        || die "identity record publicKey does not match the private key; refusing"
    [ "$REC_ID" = "$key_id" ] \
        || die "identity record identityId does not match the private key; refusing"
}
request_payload() { # id challenge issued_epoch expires_epoch
    printf '33id-proof-v1\n%s\n%s\n%s\n%s\n%s' "$1" "$2" "$AUDIENCE" "$3" "$4"
}
grant_payload() { # id challenge scope granted_epoch expires_epoch
    printf '33id-local-grant-v1\n%s\n%s\n%s\n%s\n%s' "$1" "$2" "$3" "$4" "$5"
}
check_request() { # sets REQ_* ; fail-closed
    [ ! -L "$REQUEST_FILE" ] \
        || die "approval request is a symlink (${REQUEST_FILE}); refusing to trust it (fail-closed)"
    { [ -f "$REQUEST_FILE" ] && [ -s "$REQUEST_FILE" ]; } || die "no approval request at ${REQUEST_FILE} (run: awe-device-approval request)"
    REQ_ID="$(json_field "$REQUEST_FILE" identityId)"
    REQ_PUB="$(json_field "$REQUEST_FILE" publicKey)"
    REQ_CHALLENGE="$(json_field "$REQUEST_FILE" challenge)"
    REQ_SCOPE="$(json_field "$REQUEST_FILE" scope)"
    REQ_ISSUED="$(json_num "$REQUEST_FILE" issuedAtEpoch)"
    REQ_EXPIRES="$(json_num "$REQUEST_FILE" expiresAtEpoch)"
    REQ_SIG="$(json_field "$REQUEST_FILE" signature)"
    [ "$REQ_ID" = "$REC_ID" ] || die "request identityId does not match local device identity"
    [ "$REQ_PUB" = "$REC_PUB" ] || die "request publicKey does not match local device identity"
    [ -n "$REQ_CHALLENGE" ] && [ -n "$REQ_ISSUED" ] && [ -n "$REQ_EXPIRES" ] && [ -n "$REQ_SIG" ] \
        || die "approval request is incomplete"
    valid_scope "$REQ_SCOPE" || die "approval request scope is invalid"
    case "$REQ_CHALLENGE" in *[!A-Za-z0-9_-]*) die "approval request challenge is not base64url" ;; esac
    [ "${#REQ_CHALLENGE}" -eq 43 ] || die "approval request challenge has unexpected length"
    [ "${#REQ_SIG}" -eq 86 ] || die "approval request signature has unexpected length"
    valid_epoch "$REQ_ISSUED" "approval request issuedAtEpoch"
    valid_epoch "$REQ_EXPIRES" "approval request expiresAtEpoch"
    # A request is only grantable inside the window it was issued
    # for: not from the future (beyond small clock skew), not
    # already expired, and never longer than the 24h creation cap.
    req_now="$(now_epoch)"
    [ "$REQ_ISSUED" -le $((req_now + 300)) ] \
        || die "approval request was issued in the future; refusing to grant"
    [ "$REQ_EXPIRES" -gt "$REQ_ISSUED" ] \
        || die "approval request expiry is not after its issue time"
    [ $((REQ_EXPIRES - REQ_ISSUED)) -le $((1440 * 60)) ] \
        || die "approval request lifetime exceeds the 24h maximum; refusing to grant"
    [ "$req_now" -lt "$REQ_EXPIRES" ] || die "approval request has expired; create a new one"
    verify_sig "$(request_payload "$REQ_ID" "$REQ_CHALLENGE" "$REQ_ISSUED" "$REQ_EXPIRES")" "$REQ_SIG" "$REQ_PUB" \
        || die "approval request signature verification failed"
}

case "$cmd" in
request)
    require_identity
    valid_scope "$SCOPE" || die "invalid scope (allowed: letters, digits, . _ : / -, max 64 chars)"
    ttl="$(valid_ttl "$TTL_MIN" 60 1440)"
    issued="$(now_epoch)"; expires=$((issued + ttl * 60))
    challenge="$(openssl rand 32 2>/dev/null | b64url)"
    [ "${#challenge}" -eq 43 ] || die "challenge generation failed (entropy unavailable); no request created"
    sig="$(sign_payload "$(request_payload "$REC_ID" "$challenge" "$issued" "$expires")")"
    [ "${#sig}" -eq 86 ] || die "request signing failed; no request created"
    # Unpredictable mktemp staging: a predictable $$-suffixed name
    # could be pre-planted as a symlink redirecting this write.
    tmp="$(mktemp "${STATE_DIR}/.approval-request.XXXXXX" 2>/dev/null)" \
        || die "cannot create a safe temporary file in ${STATE_DIR}; no request created"
    trap 'rm -f "$tmp"' EXIT INT TERM
    cat > "$tmp" <<EOF || die "cannot write approval request; no request created"
{
  "version": 1,
  "kind": "aweos-device-approval-request",
  "algorithm": "Ed25519",
  "identityId": "${REC_ID}",
  "challenge": "${challenge}",
  "audience": "${AUDIENCE}",
  "scope": "${SCOPE}",
  "issuedAt": "$(iso_of "$issued")",
  "expiresAt": "$(iso_of "$expires")",
  "issuedAtEpoch": ${issued},
  "expiresAtEpoch": ${expires},
  "publicKey": "${REC_PUB}",
  "signature": "${sig}",
  "status": "pending-local",
  "note": "Signed local approval request. No remote party has seen or approved this request."
}
EOF
    chmod 0644 "$tmp" || die "cannot set approval request permissions; no request created"
    mv "$tmp" "$REQUEST_FILE" || die "cannot install approval request"
    trap - EXIT INT TERM
    echo "Approval request created (pending-local; expires $(iso_of "$expires"))."
    echo "This is a local record only — nothing was sent anywhere."
    ;;
grant)
    require_identity
    check_request
    [ ! -e "$GRANT_FILE" ] && [ ! -L "$GRANT_FILE" ] || die "a local grant already exists at ${GRANT_FILE}; refusing to overwrite (verify it, or remove it manually after expiry)"
    ttl="$(valid_ttl "$TTL_MIN" 1440 10080)"
    granted="$(now_epoch)"; expires=$((granted + ttl * 60))
    sig="$(sign_payload "$(grant_payload "$REQ_ID" "$REQ_CHALLENGE" "$REQ_SCOPE" "$granted" "$expires")")"
    [ "${#sig}" -eq 86 ] || die "grant signing failed; no grant created"
    tmp="$(mktemp "${STATE_DIR}/.approval-grant.XXXXXX" 2>/dev/null)" \
        || die "cannot create a safe temporary file in ${STATE_DIR}; no grant created"
    trap 'rm -f "$tmp"' EXIT INT TERM
    cat > "$tmp" <<EOF || die "cannot write approval grant; no grant created"
{
  "version": 1,
  "kind": "aweos-device-approval-grant",
  "algorithm": "Ed25519",
  "identityId": "${REQ_ID}",
  "challenge": "${REQ_CHALLENGE}",
  "scope": "${REQ_SCOPE}",
  "grantedAt": "$(iso_of "$granted")",
  "expiresAt": "$(iso_of "$expires")",
  "grantedAtEpoch": ${granted},
  "expiresAtEpoch": ${expires},
  "publicKey": "${REC_PUB}",
  "signature": "${sig}",
  "status": "approved-local-only",
  "note": "Local operator grant signed by the device key. This is NOT remote authentication or account approval."
}
EOF
    chmod 0644 "$tmp" || die "cannot set approval grant permissions; no grant created"
    # Hardlink install: fails rather than overwriting a grant that
    # appeared since the existence check above.
    ln "$tmp" "$GRANT_FILE" 2>/dev/null \
        || die "cannot install approval grant (one may already exist); no grant created"
    rm -f "$tmp"
    trap - EXIT INT TERM
    echo "Local grant recorded for scope '${REQ_SCOPE}' (approved-local-only; expires $(iso_of "$expires"))."
    echo "No remote party approved this device."
    ;;
verify)
    require_identity
    [ ! -L "$GRANT_FILE" ] \
        || die "approval grant is a symlink (${GRANT_FILE}); refusing to trust it (fail-closed)"
    { [ -f "$GRANT_FILE" ] && [ -s "$GRANT_FILE" ]; } || die "no local grant at ${GRANT_FILE} (device is local-unapproved)"
    g_id="$(json_field "$GRANT_FILE" identityId)"
    g_challenge="$(json_field "$GRANT_FILE" challenge)"
    g_scope="$(json_field "$GRANT_FILE" scope)"
    g_status="$(json_field "$GRANT_FILE" status)"
    g_granted="$(json_num "$GRANT_FILE" grantedAtEpoch)"
    g_expires="$(json_num "$GRANT_FILE" expiresAtEpoch)"
    g_pub="$(json_field "$GRANT_FILE" publicKey)"
    g_sig="$(json_field "$GRANT_FILE" signature)"
    [ "$g_status" = "approved-local-only" ] || die "unexpected grant status '${g_status}'"
    [ "$g_id" = "$REC_ID" ] || die "grant identityId does not match local device identity"
    [ "$g_pub" = "$REC_PUB" ] || die "grant publicKey does not match local device identity"
    [ -n "$g_challenge" ] && [ -n "$g_granted" ] && [ -n "$g_expires" ] && [ -n "$g_sig" ] \
        || die "grant record is incomplete"
    valid_scope "$g_scope" || die "grant scope is invalid"
    case "$g_challenge" in *[!A-Za-z0-9_-]*) die "grant challenge is not base64url" ;; esac
    [ "${#g_challenge}" -eq 43 ] || die "grant challenge has unexpected length"
    [ "${#g_sig}" -eq 86 ] || die "grant signature has unexpected length"
    valid_epoch "$g_granted" "grant grantedAtEpoch"
    valid_epoch "$g_expires" "grant expiresAtEpoch"
    # Same window discipline as requests: a grant is valid only
    # inside the window it was issued for (not future-dated beyond
    # small clock skew, expiry after grant, at most the 7-day cap).
    g_now="$(now_epoch)"
    [ "$g_granted" -le $((g_now + 300)) ] \
        || die "local grant was granted in the future; device is local-unapproved"
    [ "$g_expires" -gt "$g_granted" ] \
        || die "grant expiry is not after its grant time"
    [ $((g_expires - g_granted)) -le $((10080 * 60)) ] \
        || die "grant lifetime exceeds the 7-day maximum; device is local-unapproved"
    [ "$g_now" -lt "$g_expires" ] || die "local grant has expired; device is local-unapproved again"
    verify_sig "$(grant_payload "$g_id" "$g_challenge" "$g_scope" "$g_granted" "$g_expires")" "$g_sig" "$REC_PUB" \
        || die "grant signature verification failed"
    echo "Local grant valid: scope '${g_scope}', expires $(iso_of "$g_expires") (approved-local-only; NOT remote authentication)."
    ;;
show)
    [ ! -L "$GRANT_FILE" ] && [ ! -L "$REQUEST_FILE" ] \
        || die "approval request/grant is a symlink in ${STATE_DIR}; refusing to trust it (fail-closed)"
    { [ -f "$GRANT_FILE" ] && [ -s "$GRANT_FILE" ]; } && cat "$GRANT_FILE" \
        || { { [ -f "$REQUEST_FILE" ] && [ -s "$REQUEST_FILE" ]; } && cat "$REQUEST_FILE" || die "no approval request or grant in ${STATE_DIR}"; }
    ;;
esac
exit 0
