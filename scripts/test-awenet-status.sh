#!/usr/bin/env bash
# Fixture tests for awe-awenet-status: never claims fake connectivity.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-awenet.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT
status="$repo_root/scripts/awe-awenet-status.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { # root -> sets rc, out
    set +e; out="$(sh "$status" --root "$1" 2>&1)"; rc=$?; set -e
}

# No config at all: honest NOT-CONNECTED, exit 3.
mkdir -p "$tmp_root/empty"
run "$tmp_root/empty"
[ "$rc" -eq 3 ] || fail "no-config exit $rc != 3"
case "$out" in *"NOT-CONNECTED"*"no AWENET client"*) ;; *) fail "no-config output: $out" ;; esac

# Shipped default config (disabled, no client): NOT-CONNECTED.
mkdir -p "$tmp_root/default/etc/aweos"
printf 'AWENET_ENABLED=false\nAWENET_CLIENT=none\n' > "$tmp_root/default/etc/aweos/awenet.conf"
run "$tmp_root/default"
[ "$rc" -eq 3 ] || fail "default-config exit $rc != 3"

# Enabled but client missing: MISCONFIGURED exit 4, no connectivity claim.
mkdir -p "$tmp_root/misconf/etc/aweos"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=awenetd\n' > "$tmp_root/misconf/etc/aweos/awenet.conf"
run "$tmp_root/misconf"
[ "$rc" -eq 4 ] || fail "misconfigured exit $rc != 4"
case "$out" in *MISCONFIGURED*) ;; *) fail "misconfigured output: $out" ;; esac
case "$out" in *CONNECTED*) fail "misconfigured state claimed connectivity" ;; esac

# Enabled with a client binary: only CONNECTED-UNVERIFIED, never proven.
mkdir -p "$tmp_root/withclient/etc/aweos" "$tmp_root/withclient/usr/bin"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=awenetd\n' > "$tmp_root/withclient/etc/aweos/awenet.conf"
printf '#!/bin/sh\nexit 0\n' > "$tmp_root/withclient/usr/bin/awenetd"
chmod 0755 "$tmp_root/withclient/usr/bin/awenetd"
run "$tmp_root/withclient"
[ "$rc" -eq 0 ] || fail "with-client exit $rc != 0"
case "$out" in *"CONNECTED-UNVERIFIED"*"NOT proven"*) ;; *) fail "with-client output overclaims: $out" ;; esac

# Client present but disabled: NOT-CONNECTED.
printf 'AWENET_ENABLED=false\nAWENET_CLIENT=awenetd\n' > "$tmp_root/withclient/etc/aweos/awenet.conf"
run "$tmp_root/withclient"
[ "$rc" -eq 3 ] || fail "disabled-with-client exit $rc != 3"

# Invalid config values are parse errors (exit 2).
mkdir -p "$tmp_root/bad/etc/aweos"
printf 'AWENET_ENABLED=maybe\n' > "$tmp_root/bad/etc/aweos/awenet.conf"
run "$tmp_root/bad"; [ "$rc" -eq 2 ] || fail "bad enabled value exit $rc != 2"
printf 'AWENET_CLIENT=/etc/passwd\n' > "$tmp_root/bad/etc/aweos/awenet.conf"
run "$tmp_root/bad"; [ "$rc" -eq 2 ] || fail "path client value exit $rc != 2"
printf 'AWENET_BOGUS=1\n' > "$tmp_root/bad/etc/aweos/awenet.conf"
run "$tmp_root/bad"; [ "$rc" -eq 2 ] || fail "unknown key exit $rc != 2"
# '.'/'..' contain no slash but resolve to directories: parse errors,
# never an installed client.
for dot in . ..; do
    printf 'AWENET_ENABLED=true\nAWENET_CLIENT=%s\n' "$dot" > "$tmp_root/bad/etc/aweos/awenet.conf"
    run "$tmp_root/bad"; [ "$rc" -eq 2 ] || fail "client '$dot' exit $rc != 2"
done

# A directory (or symlink to one, or a non-executable file) at the
# client path is NOT an installed client: bare [ -x ] is true for
# directories, which used to report CONNECTED-UNVERIFIED exit 0.
mkdir -p "$tmp_root/dirclient/etc/aweos" "$tmp_root/dirclient/usr/bin/awenetd"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=awenetd\n' > "$tmp_root/dirclient/etc/aweos/awenet.conf"
run "$tmp_root/dirclient"; [ "$rc" -eq 4 ] || fail "directory client exit $rc != 4: $out"
case "$out" in *MISCONFIGURED*) ;; *) fail "directory client output: $out" ;; esac
case "$out" in *CONNECTED*) fail "directory client claimed connectivity" ;; esac
set +e; out="$(sh "$status" --root "$tmp_root/dirclient" --json 2>&1)"; rc=$?; set -e
[ "$rc" -eq 4 ] || fail "directory client json exit $rc != 4"
case "$out" in *'"clientInstalled":false'*) ;; *) fail "directory client json claims installed: $out" ;; esac
# Disabled + directory client: NOT-CONNECTED, and not "installed".
printf 'AWENET_ENABLED=false\nAWENET_CLIENT=awenetd\n' > "$tmp_root/dirclient/etc/aweos/awenet.conf"
run "$tmp_root/dirclient"; [ "$rc" -eq 3 ] || fail "disabled directory client exit $rc != 3"
case "$out" in *"is installed but"*) fail "directory client reported installed while disabled" ;; esac
# Symlink to a directory and non-executable regular file: same.
mkdir -p "$tmp_root/linkclient/etc/aweos" "$tmp_root/linkclient/usr/bin" "$tmp_root/linkclient/elsewhere"
ln -s "$tmp_root/linkclient/elsewhere" "$tmp_root/linkclient/usr/bin/awenetd"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=awenetd\n' > "$tmp_root/linkclient/etc/aweos/awenet.conf"
run "$tmp_root/linkclient"; [ "$rc" -eq 4 ] || fail "symlink-to-directory client exit $rc != 4: $out"
rm "$tmp_root/linkclient/usr/bin/awenetd"
printf '#!/bin/sh\nexit 0\n' > "$tmp_root/linkclient/usr/bin/awenetd"; chmod 0644 "$tmp_root/linkclient/usr/bin/awenetd"
run "$tmp_root/linkclient"; [ "$rc" -eq 4 ] || fail "non-executable client exit $rc != 4: $out"
# Symlink to a real executable regular file stays a valid client.
printf '#!/bin/sh\nexit 0\n' > "$tmp_root/linkclient/elsewhere/awenetd-real"; chmod 0755 "$tmp_root/linkclient/elsewhere/awenetd-real"
rm "$tmp_root/linkclient/usr/bin/awenetd"
ln -s "$tmp_root/linkclient/elsewhere/awenetd-real" "$tmp_root/linkclient/usr/bin/awenetd"
run "$tmp_root/linkclient"; [ "$rc" -eq 0 ] || fail "symlink-to-executable client exit $rc != 0: $out"
case "$out" in *"CONNECTED-UNVERIFIED"*) ;; *) fail "symlink-to-executable output: $out" ;; esac

# --json: same states/exit codes, one parseable object, never proven.
run_json() { set +e; out="$(sh "$status" --root "$1" --json 2>&1)"; rc=$?; set -e; }
run_json "$tmp_root/empty"; [ "$rc" -eq 3 ] || fail "json no-config exit $rc != 3"
printf '%s' "$out" > "$tmp_root/j1.json"
run_json "$tmp_root/misconf"; [ "$rc" -eq 4 ] || fail "json misconf exit $rc != 4"
printf '%s' "$out" > "$tmp_root/j2.json"
printf 'AWENET_ENABLED=true\nAWENET_CLIENT=awenetd\n' > "$tmp_root/withclient/etc/aweos/awenet.conf"
run_json "$tmp_root/withclient"; [ "$rc" -eq 0 ] || fail "json with-client exit $rc != 0"
printf '%s' "$out" > "$tmp_root/j3.json"
printf 'AWENET_ENABLED=maybe\n' > "$tmp_root/bad/etc/aweos/awenet.conf"
run_json "$tmp_root/bad"; [ "$rc" -eq 2 ] || fail "json bad-config exit $rc != 2"
printf '%s' "$out" > "$tmp_root/j4.json"
if command -v python3 >/dev/null 2>&1; then
  python3 - "$tmp_root" <<'PYEOF' || fail "json content wrong"
import json,sys
j=[json.load(open(f"{sys.argv[1]}/j{i}.json")) for i in range(1,5)]
assert [x["status"] for x in j]==["NOT-CONNECTED","MISCONFIGURED","CONNECTED-UNVERIFIED","ERROR"], j
assert all(x["tool"]=="awe-awenet-status" and x["connectivityProven"] is False for x in j)
assert j[0]["enabled"] is False and j[0]["client"]=="none" and j[0]["clientInstalled"] is False
assert j[2]["enabled"] is True and j[2]["clientInstalled"] is True
PYEOF
fi

echo "PASS: AWENET status surface is honest (not-connected by default, misconfiguration fails, connectivity never faked)."
