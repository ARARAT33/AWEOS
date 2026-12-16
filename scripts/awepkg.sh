#!/bin/sh
# AWEOS Package Manager (awepkg)
#
# Security model (fail-closed):
#   - A .awe package contains manifest.meta, payload.tar.gz and manifest.sig.
#   - payload.tar.gz must verify against the system trust anchor
#     /etc/awepkg/trusted.pub (override with AWEOS_AWEPKG_ROOT) using
#     OpenSSL RSA-SHA256. Unsigned or unverifiable packages are refused.
#   - AWEOS_AWEPKG_ALLOW_UNSIGNED=1 is an explicit administrator override;
#     it skips ONLY the signature check, never path safety validation.
#   - Payloads must not contain symlinks, special files (device nodes,
#     fifos, sockets) or '..' path components, and must contain a
#     non-empty root/ tree: an install that copies nothing is a
#     failure, never a success.
#   - Installation is staged; package metadata is written only after the
#     payload copy succeeded.
set -u

SYS_ROOT="${AWEOS_AWEPKG_ROOT:-/}"
DB_DIR="${SYS_ROOT}/var/lib/awepkg"
TRUST_ANCHOR="${SYS_ROOT}/etc/awepkg/trusted.pub"

CMD="${1:-help}"
ARG="${2:-}"

die() {
    echo "Error: $1" >&2
    [ -n "${2:-}" ] && rm -rf "$2"
    exit 1
}

# Reject a package name that could escape the metadata directory.
safe_name() {
    case "$1" in
        ''|.|..|*[/]*)
            echo "Error: unsafe package name '$1' (allowed: A-Za-z0-9._-)" >&2
            return 1
            ;;
    esac
    if ! printf '%s' "$1" | grep -Eq '^[A-Za-z0-9._-]+$' 2>/dev/null; then
        echo "Error: unsafe package name '$1' (allowed: A-Za-z0-9._-)" >&2
        return 1
    fi
    return 0
}

# Verify payload.tar.gz against the trust anchor. Fails closed when
# OpenSSL, the trust anchor or the signature is missing/invalid.
verify_signature() {
    pkg_dir="$1"
    if ! command -v openssl >/dev/null 2>&1; then
        echo "Error: openssl is not available; cannot verify package signatures. Refusing to install." >&2
        return 1
    fi
    if [ ! -f "$pkg_dir/payload.tar.gz" ] || [ ! -s "$pkg_dir/payload.tar.gz" ]; then
        echo "Error: package is missing payload.tar.gz" >&2
        return 1
    fi
    if [ ! -f "$pkg_dir/manifest.sig" ] || [ ! -s "$pkg_dir/manifest.sig" ]; then
        echo "Error: package is missing manifest.sig (refusing unsigned package)" >&2
        return 1
    fi
    if [ ! -f "$TRUST_ANCHOR" ] || [ ! -s "$TRUST_ANCHOR" ]; then
        echo "Error: trust anchor $TRUST_ANCHOR is missing or empty; refusing to install." >&2
        return 1
    fi
    if ! openssl dgst -sha256 -verify "$TRUST_ANCHOR" -signature "$pkg_dir/manifest.sig" "$pkg_dir/payload.tar.gz" >/dev/null 2>&1; then
        echo "Error: signature verification FAILED for $pkg_dir/payload.tar.gz against $TRUST_ANCHOR." >&2
        return 1
    fi
    return 0
}

# Validate a tar.gz member list BEFORE extraction: reject absolute paths
# and '..' components. GNU tar refuses such members on extract, but
# BusyBox tar (used in the AWEOS rootfs) does not, so the archive itself
# must be screened before any tar -x runs.
validate_payload_archive() {
    archive="$1"
    if ! tar -tzf "$archive" >/dev/null 2>&1; then
        echo "Error: payload archive is unreadable: $archive" >&2
        return 1
    fi
    if tar -tzf "$archive" 2>/dev/null | grep -E '^/|(^|/)\.\.(/|$)' | grep -q .; then
        echo "Error: payload archive contains absolute or '..' member paths; refusing to install." >&2
        return 1
    fi
    return 0
}

# Validate the extracted payload tree: no symlinks, no special files
# (device nodes/fifos/sockets a tar could plant and cp -a would copy
# into the system), no '..' components.
validate_payload_tree() {
    payload_dir="$1"
    if [ ! -d "$payload_dir" ]; then
        echo "Error: payload has no root/ directory" >&2
        return 1
    fi
    if find "$payload_dir" -type l -print -quit 2>/dev/null | grep -q .; then
        echo "Error: payload contains symlinks; refusing to install." >&2
        return 1
    fi
    if find "$payload_dir" ! -type f ! -type d -print -quit 2>/dev/null | grep -q .; then
        echo "Error: payload contains special files (device/fifo/socket); refusing to install." >&2
        return 1
    fi
    if find "$payload_dir" \( -name '..' -o -path '*/../*' \) -print -quit 2>/dev/null | grep -q .; then
        echo "Error: payload contains '..' path components; refusing to install." >&2
        return 1
    fi
    return 0
}

# Generate a new RSA-3072 awepkg signing keypair. Refuses to overwrite an
# existing output directory; the private key is written with mode 0600 and
# must be kept offline. Only the public key is ever provisioned into a
# rootfs trust anchor. See docs/AOSIN-PACKAGE-SIGNING.md.
keygen_keys() {
    out_dir="$1"
    if [ -z "$out_dir" ]; then
        echo "Usage: awepkg keygen <output_dir>" >&2
        return 1
    fi
    if ! command -v openssl >/dev/null 2>&1; then
        echo "Error: openssl is not available; cannot generate signing keys." >&2
        return 1
    fi
    if [ -e "$out_dir" ] || [ -L "$out_dir" ]; then
        echo "Error: '$out_dir' already exists; refusing to overwrite signing keys." >&2
        return 1
    fi
    # Create parents, then the output directory itself without -p so a
    # pre-planted symlink at $out_dir can never redirect key material.
    if ! mkdir -p "$(dirname "$out_dir")" || ! mkdir "$out_dir"; then
        echo "Error: cannot create $out_dir" >&2
        return 1
    fi
    if ! chmod 0700 "$out_dir"; then
        rm -rf "$out_dir"
        echo "Error: cannot restrict permissions on $out_dir; no keys generated." >&2
        return 1
    fi
    priv="$out_dir/awepkg-signing-private.pem"
    pub="$out_dir/awepkg-signing-public.pem"
    # umask 077 so the private key is never briefly world-readable
    # between openssl creating it and a later chmod.
    if ! ( umask 077; openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out "$priv" ) >/dev/null 2>&1; then
        rm -rf "$out_dir"
        echo "Error: key generation failed." >&2
        return 1
    fi
    if ! openssl pkey -in "$priv" -pubout -out "$pub" >/dev/null 2>&1; then
        rm -rf "$out_dir"
        echo "Error: public key derivation failed." >&2
        return 1
    fi
    if ! chmod 0600 "$priv" || ! chmod 0644 "$pub"; then
        rm -rf "$out_dir"
        echo "Error: cannot set key file permissions; keys removed." >&2
        return 1
    fi
    echo "AWEOS awepkg signing keypair generated:"
    echo "  private (keep offline, mode 0600): $priv"
    echo "  public  (provision as trust anchor): $pub"
    return 0
}

# Sign a payload.tar.gz with an awepkg private key, producing manifest.sig.
# The result is verified against the public half of the same key before
# success, so a broken signing setup can never ship a package that later
# fails trust-anchor verification.
sign_payload() {
    payload="$1"
    key="$2"
    sig_out="$3"
    if [ -z "$payload" ] || [ -z "$key" ] || [ -z "$sig_out" ]; then
        echo "Usage: awepkg sign <payload.tar.gz> <private.pem> <manifest.sig>" >&2
        return 1
    fi
    if ! command -v openssl >/dev/null 2>&1; then
        echo "Error: openssl is not available; cannot sign packages." >&2
        return 1
    fi
    if [ ! -f "$payload" ] || [ ! -s "$payload" ]; then
        echo "Error: payload not found or empty: $payload" >&2
        return 1
    fi
    if [ ! -f "$key" ] || [ ! -s "$key" ]; then
        echo "Error: signing key not found or empty: $key" >&2
        return 1
    fi
    if ! openssl dgst -sha256 -sign "$key" -out "$sig_out" "$payload" >/dev/null 2>&1; then
        rm -f "$sig_out"
        echo "Error: signing failed." >&2
        return 1
    fi
    # No predictable-name fallback: a pre-planted symlink at
    # /tmp/awepkg_vpub.$$ would redirect the openssl write. Fail
    # closed (and remove the unverified signature) without mktemp.
    verify_key="$(mktemp "${TMPDIR:-/tmp}/awepkg_vpub.XXXXXX" 2>/dev/null)"
    if [ -z "$verify_key" ] || [ ! -f "$verify_key" ]; then
        rm -f "$sig_out"
        echo "Error: cannot create a safe temporary file for signature verification; signature file removed." >&2
        return 1
    fi
    if ! openssl pkey -in "$key" -pubout -out "$verify_key" >/dev/null 2>&1 \
        || ! openssl dgst -sha256 -verify "$verify_key" -signature "$sig_out" "$payload" >/dev/null 2>&1; then
        rm -f "$verify_key" "$sig_out"
        echo "Error: signature round-trip verification failed; signature file removed." >&2
        return 1
    fi
    rm -f "$verify_key"
    echo "Signed $payload -> $sig_out (RSA-SHA256)."
    return 0
}

case "$CMD" in
    list)
        [ $# -le 1 ] || { echo "Usage: awepkg list" >&2; exit 2; }
        echo "========================================"
        echo "        AWEOS Installed Packages        "
        echo "========================================"
        FOUND=0
        for meta in "$DB_DIR"/*.meta; do
            if [ -f "$meta" ] && [ -s "$meta" ]; then
                PKG_NAME=$(grep "^PKG_NAME=" "$meta" | cut -d'=' -f2)
                PKG_VER=$(grep "^PKG_VER=" "$meta" | cut -d'=' -f2)
                PKG_DESC=$(grep "^PKG_DESC=" "$meta" | cut -d'=' -f2)
                printf "  %-15s %-10s - %s\n" "$PKG_NAME" "$PKG_VER" "$PKG_DESC"
                FOUND=1
            fi
        done
        if [ "$FOUND" -eq 0 ]; then
            echo "No packages currently installed."
        fi
        echo "========================================"
        ;;

    info)
        if [ -z "$ARG" ] || [ $# -gt 2 ]; then
            echo "Usage: awepkg info <package_name>" >&2
            exit 2
        fi
        safe_name "$ARG" || exit 1
        META_FILE="$DB_DIR/${ARG}.meta"
        if [ -f "$META_FILE" ] && [ -s "$META_FILE" ]; then
            cat "$META_FILE"
        else
            echo "Error: Package '$ARG' is not installed."
            exit 1
        fi
        ;;

    install)
        if [ -z "$ARG" ] || [ $# -gt 2 ]; then
            echo "Usage: awepkg install <package_file.awe>" >&2
            exit 2
        fi
        if [ ! -f "$ARG" ] || [ ! -s "$ARG" ]; then
            echo "Error: package file not found or empty: $ARG" >&2
            exit 1
        fi

        # Staging must be a fresh mktemp directory. No predictable
        # $$-named fallback: a pre-planted symlink there would let a
        # package unpack (and rm -rf) outside the staging area.
        TMP_DIR=""
        if command -v mktemp >/dev/null 2>&1; then
            TMP_DIR="$(mktemp -d "${SYS_ROOT}/tmp/awepkg_install_XXXXXX" 2>/dev/null || mktemp -d 2>/dev/null)"
        fi
        if [ -z "$TMP_DIR" ] || [ ! -d "$TMP_DIR" ] || [ -L "$TMP_DIR" ]; then
            echo "Error: cannot create a safe staging directory (mktemp required); refusing to install." >&2
            exit 1
        fi

        if ! validate_payload_archive "$ARG"; then rm -rf "$TMP_DIR"; exit 1; fi
        if ! tar -xzf "$ARG" -C "$TMP_DIR" 2>/dev/null; then
            die "Failed to unpack package $ARG" "$TMP_DIR"
        fi

        if [ ! -f "$TMP_DIR/manifest.meta" ] || [ ! -s "$TMP_DIR/manifest.meta" ]; then
            die "Invalid .awe package: missing manifest.meta" "$TMP_DIR"
        fi

        PKG_NAME=$(grep "^PKG_NAME=" "$TMP_DIR/manifest.meta" | head -n 1 | cut -d'=' -f2)
        PKG_VER=$(grep "^PKG_VER=" "$TMP_DIR/manifest.meta" | head -n 1 | cut -d'=' -f2)
        if ! safe_name "$PKG_NAME"; then rm -rf "$TMP_DIR"; exit 1; fi
        if ! safe_name "$PKG_VER"; then rm -rf "$TMP_DIR"; exit 1; fi

        if [ "${AWEOS_AWEPKG_ALLOW_UNSIGNED:-0}" = "1" ]; then
            echo "WARNING: signature check skipped by AWEOS_AWEPKG_ALLOW_UNSIGNED=1." >&2
        else
            verify_signature "$TMP_DIR" || { rm -rf "$TMP_DIR"; exit 1; }
        fi

        if [ -f "$TMP_DIR/payload.tar.gz" ]; then
            PAYLOAD_DIR="$TMP_DIR/payload"
            mkdir -p "$PAYLOAD_DIR" || die "Cannot create payload staging directory" "$TMP_DIR"
            if ! validate_payload_archive "$TMP_DIR/payload.tar.gz"; then rm -rf "$TMP_DIR"; exit 1; fi
            if ! tar -xzf "$TMP_DIR/payload.tar.gz" -C "$PAYLOAD_DIR" 2>/dev/null; then
                die "Failed to unpack payload of $PKG_NAME" "$TMP_DIR"
            fi
            validate_payload_tree "$PAYLOAD_DIR" || { rm -rf "$TMP_DIR"; exit 1; }
            SRC_ROOT="$PAYLOAD_DIR/root"
            # A payload without root/ installs nothing; that is a
            # malformed package, not a successful install.
            if [ ! -d "$SRC_ROOT" ]; then
                die "Invalid package: payload.tar.gz contains no root/ tree; nothing installed." "$TMP_DIR"
            fi
        else
            # Explicit administrator-only legacy layout support (unsigned mode).
            if [ "${AWEOS_AWEPKG_ALLOW_UNSIGNED:-0}" != "1" ]; then
                die "Package has no payload.tar.gz; legacy layouts require AWEOS_AWEPKG_ALLOW_UNSIGNED=1" "$TMP_DIR"
            fi
            SRC_ROOT="$TMP_DIR/root"
            validate_payload_tree "$SRC_ROOT" || { rm -rf "$TMP_DIR"; exit 1; }
        fi

        echo "Installing package '$PKG_NAME' version '$PKG_VER'..."

        # Record the file list BEFORE any copy; metadata is written only
        # after the payload copy fully succeeds. An empty root/ tree
        # installs nothing and is refused, never reported as success.
        if ! ( cd "$SRC_ROOT" && find . -type f ) > "$TMP_DIR/.files.raw"; then
            die "Cannot list payload files of $PKG_NAME; nothing installed." "$TMP_DIR"
        fi
        sed 's|^\./||' "$TMP_DIR/.files.raw" > "$TMP_DIR/${PKG_NAME}.files" \
            || die "Cannot record payload file list of $PKG_NAME; nothing installed." "$TMP_DIR"
        if [ ! -s "$TMP_DIR/${PKG_NAME}.files" ]; then
            die "Invalid package: payload root/ tree is empty; nothing installed." "$TMP_DIR"
        fi
        mkdir -p "$SYS_ROOT" "$DB_DIR" \
            || die "Cannot create $SYS_ROOT or package database $DB_DIR; nothing installed." "$TMP_DIR"
        if ! cp -a "$SRC_ROOT/." "$SYS_ROOT/"; then
            die "Payload copy failed; package $PKG_NAME was NOT registered." "$TMP_DIR"
        fi
        cp "$TMP_DIR/${PKG_NAME}.files" "$DB_DIR/${PKG_NAME}.files" || { rm -rf "$TMP_DIR"; exit 1; }

        cp "$TMP_DIR/manifest.meta" "$DB_DIR/${PKG_NAME}.meta" || { rm -rf "$TMP_DIR"; exit 1; }
        rm -rf "$TMP_DIR"
        echo "Successfully installed $PKG_NAME v$PKG_VER."
        ;;

    remove)
        if [ -z "$ARG" ] || [ $# -gt 2 ]; then
            echo "Usage: awepkg remove <package_name>" >&2
            exit 2
        fi
        safe_name "$ARG" || exit 1

        META_FILE="$DB_DIR/${ARG}.meta"
        FILES_LIST="$DB_DIR/${ARG}.files"

        if [ ! -f "$META_FILE" ] || [ ! -s "$META_FILE" ]; then
            echo "Error: Package '$ARG' is not installed."
            exit 1
        fi

        echo "Removing package '$ARG'..."

        if [ ! -f "$FILES_LIST" ] || [ ! -s "$FILES_LIST" ]; then
            echo "Error: package '$ARG' file list is missing or empty; refusing to claim removal while payload files may remain (metadata kept)." >&2
            exit 1
        fi
        remove_failed=0
        if [ -f "$FILES_LIST" ]; then
            while read -r file; do
                # Validate every stored path: relative, no '..'
                # components (a name merely containing ".." as a
                # substring, e.g. foo..bar, is a legitimate file).
                case "/$file/" in
                    '//'|'//'*|*/../*) continue ;;
                esac
                # Refuse to follow a symlinked parent directory out
                # of the system root.
                parent_dir="$(dirname "$file")"
                walk="$SYS_ROOT"; rest="$parent_dir"; escaped=0
                while [ "$rest" != "." ] && [ -n "$rest" ]; do
                    comp="${rest%%/*}"
                    if [ "$comp" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
                    [ -n "$comp" ] || continue
                    if [ -L "$walk/$comp" ]; then escaped=1; break; fi
                    walk="$walk/$comp"
                done
                if [ "$escaped" -eq 1 ]; then
                    echo "Warning: skipping '$file': a parent directory is a symlink out of $SYS_ROOT" >&2
                    continue
                fi
                if ! rm -f "$SYS_ROOT/$file" 2>/dev/null; then
                    echo "Error: could not remove $SYS_ROOT/$file" >&2
                    remove_failed=1
                fi
            done < "$FILES_LIST"
        fi

        if [ "$remove_failed" -ne 0 ]; then
            echo "Error: package '$ARG' was only partially removed; metadata kept so removal can be retried." >&2
            exit 1
        fi
        rm -f "$FILES_LIST" "$META_FILE" || {
            echo "Error: payload files removed but package metadata could not be removed." >&2
            exit 1
        }
        echo "Successfully removed package '$ARG'."
        ;;

    keygen)
        [ $# -le 2 ] || { echo "Usage: awepkg keygen <output_dir>" >&2; exit 2; }
        keygen_keys "$ARG" || exit 1
        ;;

    sign)
        # awepkg sign <payload.tar.gz> <private.pem> <output.sig>
        [ $# -le 4 ] || { echo "Usage: awepkg sign <payload.tar.gz> <private.pem> <manifest.sig>" >&2; exit 2; }
        sign_payload "$ARG" "${3:-}" "${4:-}" || exit 1
        ;;

    help)
        echo "AWEOS Package Manager (awepkg) v2.1.0"
        echo "Usage: awepkg {list|info|install|remove|keygen|sign|help} [args]"
        echo ""
        echo "install requires a signed .awe package (manifest.meta + payload.tar.gz +"
        echo "manifest.sig) and the trust anchor $TRUST_ANCHOR."
        echo "keygen <dir>  generate an RSA-3072 signing keypair (private 0600, keep offline)"
        echo "sign <payload.tar.gz> <private.pem> <manifest.sig>  sign a payload for a .awe package"
        ;;

    *)
        echo "Error: unknown command '$CMD'" >&2
        echo "Usage: awepkg {list|info|install|remove|keygen|sign|help} [args]" >&2
        exit 2
        ;;
esac
