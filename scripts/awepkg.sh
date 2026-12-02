#!/bin/sh
# AWEOS Package Manager (awepkg)
#
# Security model (v1.1):
# - Package names are strictly validated: [A-Za-z0-9][A-Za-z0-9._-]* only.
# - Every payload path is validated to be a relative, normalized path with no
#   leading '/', no '..' component, and no member of a forbidden system set.
# - Installation is fail-closed: any invalid archive member, manifest field,
#   or copy failure aborts the install and leaves the package database
#   unchanged. Errors are no longer suppressed with '|| true'.
# - Removal deletes only the exact, validated recorded paths; it never
#   evaluates an arbitrary recorded path against '/'.
# - Packages remain unsigned: install is refused unless
#   AWEOS_PKG_ALLOW_UNSIGNED=1 is set explicitly. Signature verification is
#   future work; this gate makes the unsafe default path explicit.
#
# Test hooks (defaults preserve production behavior):
#   AWEOS_PKG_DB_DIR      database directory (default /var/lib/awepkg)
#   AWEOS_PKG_TARGET_ROOT payload target root (default /)
#   AWEOS_PKG_TAR         tar implementation (default tar)
#   AWEOS_PKG_TMPDIR      private extraction base (default /tmp)
#   AWEOS_PKG_ALLOW_UNSIGNED  must be 1 to permit unsigned installs

TAR="${AWEOS_PKG_TAR:-tar}"
DB_DIR="${AWEOS_PKG_DB_DIR:-/var/lib/awepkg}"
TARGET_ROOT="${AWEOS_PKG_TARGET_ROOT:-/}"
ALLOW_UNSIGNED="${AWEOS_PKG_ALLOW_UNSIGNED:-0}"

mkdir -p "$DB_DIR" 2>/dev/null || true

CMD="${1:-help}"
ARG="${2:-}"

# --- validation helpers -----------------------------------------------------

# Valid package name: no slashes, no leading dot-path tricks, bounded charset.
is_valid_pkg_name() {
    printf '%s\n' "$1" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'
}

# Valid payload path: relative, normalized, no '..' or '.' components.
is_valid_payload_path() {
    case "$1" in
        ""|"."|/*|*..*|*./*|*/.|*/..*|*//*) return 1 ;;
        *[!A-Za-z0-9._/-]*) return 1 ;;
    esac
    case "$1" in
        ..*) return 1 ;;
    esac
    return 0
}

# Refuse paths that must never be managed by packages even when relative.
is_forbidden_payload_path() {
    case "$1" in
        boot/*|dev/*|proc/*|sys/*|var/lib/awepkg/*|etc/awepkg/*|\
etc/passwd|etc/shadow|etc/group|etc/gshadow|etc/sudoers|etc/sudoers.*) return 0 ;;
    esac
    return 1
}

validate_payload_path() {
    if ! is_valid_payload_path "$1"; then
        echo "Error: rejected unsafe payload path: '$1'" >&2
        return 1
    fi
    if is_forbidden_payload_path "$1"; then
        echo "Error: rejected forbidden payload path: '$1'" >&2
        return 1
    fi
    return 0
}

# The package format has exactly two top-level entries: manifest.meta and root/.
# tar implementations may normalize leading ../ components while listing, so
# reject every normalized member outside this allowlisted package layout too.
validate_archive_member() {
    case "$1" in
        manifest.meta|root|root/*)
            validate_payload_path "$1"
            ;;
        *)
            echo "Error: rejected unexpected package archive member: '$1'" >&2
            return 1
            ;;
    esac
}

manifest_value() {
    # $1 = file, $2 = key. Prints the value or fails if missing/empty.
    _v=$(grep "^$2=" "$1" 2>/dev/null | head -n 1 | cut -d'=' -f2-)
    if [ -z "$_v" ]; then
        return 1
    fi
    printf '%s\n' "$_v"
}

# --- commands ----------------------------------------------------------------

case "$CMD" in
    list)
        echo "========================================"
        echo "        AWEOS Installed Packages        "
        echo "========================================"
        FOUND=0
        for meta in "$DB_DIR"/*.meta; do
            if [ -f "$meta" ]; then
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
        if [ -z "$ARG" ]; then
            echo "Usage: awepkg info <package_name>"
            exit 1
        fi
        META_FILE="$DB_DIR/${ARG}.meta"
        if [ -f "$META_FILE" ]; then
            cat "$META_FILE"
        else
            echo "Error: Package '$ARG' is not installed."
            exit 1
        fi
        ;;

    install)
        if [ -z "$ARG" ] || [ ! -f "$ARG" ]; then
            echo "Usage: awepkg install <package_file.awe>"
            exit 1
        fi

        if [ "$ALLOW_UNSIGNED" != "1" ]; then
            echo "Error: refusing unsigned package '$ARG'." >&2
            echo "       AWEOS packages are not yet signed. Set AWEOS_PKG_ALLOW_UNSIGNED=1" >&2
            echo "       to override explicitly. Signature verification is future work." >&2
            exit 1
        fi

        TMP_BASE="${AWEOS_PKG_TMPDIR:-/tmp}"
        if [ ! -d "$TMP_BASE" ]; then
            echo "Error: package temporary directory '$TMP_BASE' does not exist." >&2
            exit 1
        fi
        TMP_DIR=$(mktemp -d "${TMP_BASE%/}/awepkg_install.XXXXXX") || {
            echo "Error: could not create a private package temporary directory." >&2
            exit 1
        }
        if ! chmod 0700 "$TMP_DIR"; then
            echo "Error: could not secure package temporary directory." >&2
            rm -rf "$TMP_DIR"
            exit 1
        fi

        # Validate every archive member BEFORE extraction. Normalize the trailing
        # slash on directory entries instead of skipping them: ../ directories
        # are just as dangerous as ../ files. The allowlist also catches paths
        # that tar has normalized while listing the archive.
        if ! "$TAR" -tzf "$ARG" > "$TMP_DIR/members" 2>/dev/null; then
            echo "Error: Failed to read package archive $ARG"
            rm -rf "$TMP_DIR"
            exit 1
        fi
        INVALID_MEMBER=0
        while IFS= read -r member; do
            [ -n "$member" ] || continue
            case "$member" in
                */) member="${member%/}" ;;
            esac
            if [ -z "$member" ] || ! validate_archive_member "$member"; then
                INVALID_MEMBER=1
                break
            fi
        done < "$TMP_DIR/members"
        if [ "$INVALID_MEMBER" -ne 0 ]; then
            echo "Error: package $ARG contains unsafe archive paths; refused."
            rm -rf "$TMP_DIR"
            exit 1
        fi

        if ! "$TAR" -xzf "$ARG" -C "$TMP_DIR"; then
            echo "Error: Failed to unpack package $ARG"
            rm -rf "$TMP_DIR"
            exit 1
        fi

        # The package payload format supports only regular files and directories.
        # Reject symlinks and special files before inspecting root/; in particular,
        # root/ must never be a symlink that redirects the subsequent find/copy
        # operations outside the private extraction directory.
        SPECIAL_ENTRY=$(find "$TMP_DIR" ! -type d ! -type f -print 2>/dev/null | sed -n '1p')
        if [ -n "$SPECIAL_ENTRY" ]; then
            echo "Error: package contains a symlink or special file; refused." >&2
            rm -rf "$TMP_DIR"
            exit 1
        fi

        # BusyBox tar can create a hard link to an existing filesystem path
        # (for example /etc/passwd) even when that target is not an archive
        # member. Hard links are not part of the AWEOS package format; reject
        # every extracted regular file whose link count is not exactly one.
        if ! find "$TMP_DIR" -type f > "$TMP_DIR/files"; then
            echo "Error: could not enumerate extracted package files." >&2
            rm -rf "$TMP_DIR"
            exit 1
        fi
        HARDLINK_ENTRY=""
        while IFS= read -r extracted_file; do
            [ -n "$extracted_file" ] || continue
            link_count=$(stat -c '%h' "$extracted_file" 2>/dev/null) || {
                echo "Error: could not verify extracted file link count." >&2
                rm -rf "$TMP_DIR"
                exit 1
            }
            if [ "$link_count" != "1" ]; then
                HARDLINK_ENTRY="$extracted_file"
                break
            fi
        done < "$TMP_DIR/files"
        if [ -n "$HARDLINK_ENTRY" ]; then
            echo "Error: package contains an unsupported hard link; refused." >&2
            rm -rf "$TMP_DIR"
            exit 1
        fi

        if [ ! -f "$TMP_DIR/manifest.meta" ] || [ -L "$TMP_DIR/manifest.meta" ]; then
            echo "Error: Invalid .awe package: missing or unsafe manifest.meta"
            rm -rf "$TMP_DIR"
            exit 1
        fi

        if ! PKG_NAME=$(manifest_value "$TMP_DIR/manifest.meta" PKG_NAME); then
            echo "Error: Invalid .awe package: missing or empty PKG_NAME"
            rm -rf "$TMP_DIR"
            exit 1
        fi
        if ! PKG_VER=$(manifest_value "$TMP_DIR/manifest.meta" PKG_VER); then
            echo "Error: Invalid .awe package: missing or empty PKG_VER"
            rm -rf "$TMP_DIR"
            exit 1
        fi
        if ! is_valid_pkg_name "$PKG_NAME"; then
            echo "Error: Invalid package name '$PKG_NAME'; refused."
            rm -rf "$TMP_DIR"
            exit 1
        fi

        echo "Installing package '$PKG_NAME' version '$PKG_VER'..."

        # Copy payload files to the target root, fail closed on any copy error.
        if [ -d "$TMP_DIR/root" ]; then
            ( cd "$TMP_DIR/root" && find . -type f ) | sed 's|^\./||' > "$DB_DIR/${PKG_NAME}.files.pending"
            COPY_FAILED=0
            while IFS= read -r rel; do
                [ -n "$rel" ] || continue
                rel="${rel#./}"
                [ -n "$rel" ] || continue
                if ! validate_payload_path "$rel"; then
                    COPY_FAILED=1
                    break
                fi
                mkdir -p "${TARGET_ROOT%/}/$(dirname "$rel")" || { COPY_FAILED=1; break; }
                cp "$TMP_DIR/root/$rel" "${TARGET_ROOT%/}/$rel" || { COPY_FAILED=1; break; }
            done < "$DB_DIR/${PKG_NAME}.files.pending"
            if [ "$COPY_FAILED" -ne 0 ]; then
                echo "Error: payload copy failed; package '$PKG_NAME' was NOT installed." >&2
                rm -rf "$TMP_DIR"
                rm -f "$DB_DIR/${PKG_NAME}.files.pending"
                exit 1
            fi
            mv "$DB_DIR/${PKG_NAME}.files.pending" "$DB_DIR/${PKG_NAME}.files"
        fi

        cp "$TMP_DIR/manifest.meta" "$DB_DIR/${PKG_NAME}.meta" || {
            echo "Error: failed to record package metadata; install aborted." >&2
            rm -rf "$TMP_DIR"
            exit 1
        }
        rm -rf "$TMP_DIR"
        echo "Successfully installed $PKG_NAME v$PKG_VER."
        ;;

    remove)
        if [ -z "$ARG" ]; then
            echo "Usage: awepkg remove <package_name>"
            exit 1
        fi
        if ! is_valid_pkg_name "$ARG"; then
            echo "Error: Invalid package name '$ARG'; refused."
            exit 1
        fi

        META_FILE="$DB_DIR/${ARG}.meta"
        FILES_LIST="$DB_DIR/${ARG}.files"

        if [ ! -f "$META_FILE" ]; then
            echo "Error: Package '$ARG' is not installed."
            exit 1
        fi

        echo "Removing package '$ARG'..."

        if [ -f "$FILES_LIST" ]; then
            REMOVE_FAILED=0
            while IFS= read -r file; do
                [ -n "$file" ] || continue
                if ! validate_payload_path "$file"; then
                    REMOVE_FAILED=1
                    break
                fi
            done < "$FILES_LIST"
            if [ "$REMOVE_FAILED" -ne 0 ]; then
                echo "Error: recorded file list contains unsafe paths; removal aborted." >&2
                exit 1
            fi
            while IFS= read -r file; do
                [ -n "$file" ] || continue
                rm -f "${TARGET_ROOT%/}/$file" 2>/dev/null || true
            done < "$FILES_LIST"
            rm -f "$FILES_LIST"
        fi

        rm -f "$META_FILE"
        echo "Successfully removed package '$ARG'."
        ;;

    *)
        echo "AWEOS Package Manager (awepkg) v1.1.0"
        echo "Usage: awepkg {list|info|install|remove|help} [target]"
        ;;
esac
