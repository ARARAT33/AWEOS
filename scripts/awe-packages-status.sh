#!/bin/sh
# AWEOS packages system-backend status — honest, fail-closed reporting
# of the real awepkg package database. No package state is invented:
# every reported package comes from a validated metadata file on disk.
#
# Usage: awe-packages-status [--root DIR] [--json]
#   --root DIR   Inspect DIR as the system root (default: /, or
#                $AWEOS_AWEPKG_ROOT, the same override awepkg uses).
#   --json       Emit one JSON summary object instead of human lines;
#                exit status unchanged. This is the machine-readable
#                surface a UI/backend consumes.
#
# Database format (as written by awepkg install and the rootfs
# builders): <root>/var/lib/awepkg/<name>.meta, KEY=VALUE lines with
# PKG_NAME, PKG_VER and PKG_DESC (extra keys such as ARCH are legal),
# plus an optional <name>.files list of payload paths relative to the
# system root. Image-provisioned packages (base-system) legitimately
# have no .files list; that is reported as "no file list recorded",
# never as zero files.
#
# Exit status:
#   0  OK            database present and every entry validated
#                    (an empty database honestly reports 0 packages)
#   3  NO-DATABASE   /var/lib/awepkg absent; no package state can be
#                    confirmed (awepkg creates it on first install,
#                    the shipped rootfs always contains it)
#   4  CORRUPT       database present but failed validation; package
#                    state is NOT reported as authoritative
#   2  usage error
set -u

ROOT="${AWEOS_AWEPKG_ROOT:-/}"
JSON=0
while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "ERROR: --root requires a directory" >&2; exit 2; }
            ROOT="$2"; shift 2 ;;
        --root=*) ROOT="${1#--root=}"; shift ;;
        --json) JSON=1; shift ;;
        -h|--help) echo "Usage: awe-packages-status [--root DIR] [--json]"; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$ROOT" ] || { echo "ERROR: --root must not be empty" >&2; exit 2; }
# Strip a trailing slash (except for "/" itself) so paths join cleanly.
[ "$ROOT" != "/" ] && ROOT="${ROOT%/}"
prefix() { if [ "$ROOT" = "/" ]; then printf '%s' "$1"; else printf '%s%s' "$ROOT" "$1"; fi; }

DB="$(prefix /var/lib/awepkg)"

# Escape a string for inclusion in JSON (same contract as
# aweos-diagnostics: output is always one parseable JSON object).
json_tab=$(printf '\t'); json_cr=$(printf '\r')
json_escape() {
    printf '%s' "$1" \
        | tr '\n\001-\010\013\014\016-\037\177' ' ' \
        | sed "s/\\\\/\\\\\\\\/g; s/\"/\\\\\"/g; s/${json_tab}/\\\\t/g; s/${json_cr}/\\\\r/g"
}

problems=""
problem_count=0
add_problem() {
    problem_count=$((problem_count + 1))
    if [ -n "$problems" ]; then problems="${problems}
$1"; else problems="$1"; fi
}

# Same charset awepkg's safe_name enforces for package names/versions.
safe_token() {
    case "$1" in
        ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
    return 0
}

emit() { # status count-or-null packages-json
    if [ "$JSON" -eq 1 ]; then
        problems_json=""
        if [ -n "$problems" ]; then
            old_ifs="$IFS"; IFS='
'
            for p in $problems; do
                entry="\"$(json_escape "$p")\""
                if [ -n "$problems_json" ]; then
                    problems_json="${problems_json},${entry}"
                else
                    problems_json="$entry"
                fi
            done
            IFS="$old_ifs"
        fi
        printf '{"tool":"awe-packages-status","root":"%s","status":"%s","database":"%s","count":%s,"packages":[%s],"problems":[%s]}\n' \
            "$(json_escape "$ROOT")" "$1" "$(json_escape "$DB")" "$2" "$3" "$problems_json"
    fi
}

# --- Database presence ---------------------------------------------------
if [ -L "$DB" ]; then
    add_problem "package database ${DB} is a symlink; refusing to follow it"
elif [ ! -e "$DB" ]; then
    if [ "$JSON" -eq 1 ]; then
        emit NO-DATABASE null ""
    else
        echo "NO-DATABASE: package database ${DB} is absent; no installed packages can be confirmed. awepkg creates it on first install and the shipped AWEOS rootfs always contains it, so its absence means this root was never provisioned or the database was removed."
    fi
    exit 3
elif [ ! -d "$DB" ]; then
    add_problem "package database ${DB} exists but is not a directory"
elif [ ! -r "$DB" ] || [ ! -x "$DB" ]; then
    add_problem "package database ${DB} is not readable/searchable"
fi

packages_json=""
human_lines=""
count=0

if [ "$problem_count" -eq 0 ]; then
    # Unknown entries are corruption, not decoration: awepkg and the
    # rootfs builders only ever write <name>.meta / <name>.files.
    for entry in "$DB"/*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        case "$entry" in
            *.meta|*.files) ;;
            *) add_problem "unknown entry in package database: ${entry}" ;;
        esac
    done

    for meta in "$DB"/*.meta; do
        [ -e "$meta" ] || [ -L "$meta" ] || continue
        stem="${meta##*/}"; stem="${stem%.meta}"
        if [ -L "$meta" ] || [ ! -f "$meta" ]; then
            add_problem "${meta}: metadata is not a regular file"
            continue
        fi
        if [ ! -s "$meta" ]; then
            add_problem "${meta}: metadata file is empty"
            continue
        fi
        if [ ! -r "$meta" ]; then
            add_problem "${meta}: metadata file is not readable"
            continue
        fi

        pkg_name=""; pkg_ver=""; pkg_desc=""
        seen_name=0; seen_ver=0; seen_desc=0; meta_bad=0
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                ''|'#'*) continue ;;
                *=*) ;;
                *)
                    add_problem "${meta}: malformed line (not KEY=VALUE): ${line}"
                    meta_bad=1; continue ;;
            esac
            key="${line%%=*}"; value="${line#*=}"
            case "$key" in
                ''|*[!A-Za-z0-9_]*)
                    add_problem "${meta}: malformed key '${key}'"
                    meta_bad=1; continue ;;
            esac
            case "$value" in
                *[[:cntrl:]]*)
                    add_problem "${meta}: value of ${key} contains control characters"
                    meta_bad=1; continue ;;
            esac
            case "$key" in
                PKG_NAME)
                    seen_name=$((seen_name + 1)); pkg_name="$value" ;;
                PKG_VER)
                    seen_ver=$((seen_ver + 1)); pkg_ver="$value" ;;
                PKG_DESC)
                    seen_desc=$((seen_desc + 1)); pkg_desc="$value" ;;
                *) ;; # extra keys (e.g. ARCH) are legal manifest data
            esac
        done < "$meta"

        if [ "$seen_name" -ne 1 ]; then
            add_problem "${meta}: expected exactly one PKG_NAME, found ${seen_name}"
            meta_bad=1
        fi
        if [ "$seen_ver" -ne 1 ]; then
            add_problem "${meta}: expected exactly one PKG_VER, found ${seen_ver}"
            meta_bad=1
        fi
        if [ "$seen_desc" -gt 1 ]; then
            add_problem "${meta}: duplicate PKG_DESC lines"
            meta_bad=1
        fi
        if [ "$seen_name" -ge 1 ] && ! safe_token "$pkg_name"; then
            add_problem "${meta}: unsafe PKG_NAME '${pkg_name}' (allowed: A-Za-z0-9._-)"
            meta_bad=1
        elif [ "$seen_name" -eq 1 ] && [ "$pkg_name" != "$stem" ]; then
            add_problem "${meta}: PKG_NAME '${pkg_name}' does not match metadata filename '${stem}.meta'"
            meta_bad=1
        fi
        if [ "$seen_ver" -ge 1 ] && ! safe_token "$pkg_ver"; then
            add_problem "${meta}: unsafe PKG_VER '${pkg_ver}' (allowed: A-Za-z0-9._-)"
            meta_bad=1
        fi

        # Optional payload file list. Absent is legal (image-provisioned
        # base-system); present-but-broken is corruption, because
        # awepkg remove trusts these paths.
        files_list="${DB}/${stem}.files"
        files_count=""
        if [ -e "$files_list" ] || [ -L "$files_list" ]; then
            if [ -L "$files_list" ] || [ ! -f "$files_list" ]; then
                add_problem "${files_list}: file list is not a regular file"
                meta_bad=1
            elif [ ! -s "$files_list" ]; then
                add_problem "${files_list}: file list is empty (awepkg refuses empty payloads)"
                meta_bad=1
            elif [ ! -r "$files_list" ]; then
                add_problem "${files_list}: file list is not readable"
                meta_bad=1
            else
                files_count=0
                while IFS= read -r fpath || [ -n "$fpath" ]; do
                    files_count=$((files_count + 1))
                    case "/${fpath}/" in
                        '//'|'//'*|*/../*)
                            add_problem "${files_list}: unsafe payload path '${fpath}'"
                            meta_bad=1 ;;
                    esac
                    case "$fpath" in
                        *[[:cntrl:]]*)
                            add_problem "${files_list}: payload path contains control characters"
                            meta_bad=1 ;;
                    esac
                done < "$files_list"
            fi
        fi

        [ "$meta_bad" -eq 0 ] || continue
        count=$((count + 1))
        if [ -n "$files_count" ]; then
            files_json="$files_count"
            files_note="${files_count} file(s) recorded"
        else
            files_json="null"
            files_note="no file list recorded"
        fi
        entry="{\"name\":\"$(json_escape "$pkg_name")\",\"version\":\"$(json_escape "$pkg_ver")\",\"description\":\"$(json_escape "$pkg_desc")\",\"files\":${files_json}}"
        if [ -n "$packages_json" ]; then
            packages_json="${packages_json},${entry}"
        else
            packages_json="$entry"
        fi
        human_line="$(printf '  %-15s %-10s - %s (%s)' \
            "$pkg_name" "$pkg_ver" "${pkg_desc:-(no description)}" "$files_note")"
        if [ -n "$human_lines" ]; then
            human_lines="${human_lines}
${human_line}"
        else
            human_lines="$human_line"
        fi
    done

    # Orphan file lists: awepkg writes .files before .meta, so a .files
    # without its .meta is a partial install/removal, never a package.
    for files_list in "$DB"/*.files; do
        [ -e "$files_list" ] || [ -L "$files_list" ] || continue
        stem="${files_list##*/}"; stem="${stem%.files}"
        if [ ! -e "${DB}/${stem}.meta" ] && [ ! -L "${DB}/${stem}.meta" ]; then
            add_problem "${files_list}: orphan file list without ${stem}.meta (partial install or removal)"
        fi
    done
fi

if [ "$problem_count" -gt 0 ]; then
    if [ "$JSON" -eq 1 ]; then
        emit CORRUPT null ""
    else
        echo "CORRUPT: package database ${DB} failed validation (${problem_count} problem(s)); refusing to report package state as authoritative:"
        printf '%s\n' "$problems" | while IFS= read -r p; do
            printf '  - %s\n' "$p"
        done
    fi
    exit 4
fi

if [ "$JSON" -eq 1 ]; then
    emit OK "$count" "$packages_json"
else
    if [ "$count" -eq 0 ]; then
        echo "OK: 0 packages installed (database present and empty: ${DB})"
    else
        echo "OK: ${count} package(s) installed (database: ${DB})"
        printf '%s\n' "$human_lines"
    fi
fi
exit 0
