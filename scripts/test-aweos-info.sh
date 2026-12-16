#!/bin/bash
# Regression tests for scripts/aweos-info.sh.
# The old script hardcoded Version 1.0.0 / "AWEOS Init v1.0.0" /
# "x86_64 Processor", always printed "Status: Operational", exited 0
# on unknown commands, and ignored its aweos-status symlink name.
# These tests pin observed-values-only reporting with honest unknowns.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INFO="${ROOT}/scripts/aweos-info.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

bash -n "${INFO}" || fail "aweos-info has a bash syntax error"
sh -n "${INFO}" || fail "aweos-info has a POSIX sh syntax error"

# 1. Empty fixture root: everything unobservable is "unknown",
#    nothing is invented.
mkdir -p "${TMP}/empty"
out="$(sh "${INFO}" --root "${TMP}/empty" info)" || fail "info on empty root must exit 0"
grep -q '^OS Name: *unknown' <<<"${out}" || fail "missing os-release must be unknown: ${out}"
grep -q '^Version: *unknown' <<<"${out}" || fail "missing VERSION_ID must be unknown"
grep -q '^CPU: *unknown' <<<"${out}" || fail "missing cpuinfo must be unknown, not an invented model"
grep -q '^Hostname: *unknown' <<<"${out}" || fail "missing hostname must be unknown"
grep -q '^Init System: *unknown' <<<"${out}" || fail "missing /proc/1/comm must be unknown"
grep -q '1\.0\.0' <<<"${out}" && fail "hardcoded version 1.0.0 is back"
grep -q 'x86_64 Processor' <<<"${out}" && fail "invented CPU model is back"

# 2. Fixture values are reported as observed.
FIX="${TMP}/rootfs"
mkdir -p "${FIX}/etc" "${FIX}/proc/1" "${FIX}/proc/sys/kernel" "${FIX}/proc/42"
printf 'PRETTY_NAME="AWEOS Fixture"\nVERSION_ID="9.9-test"\n' > "${FIX}/etc/os-release"
printf 'fixture-init\n' > "${FIX}/proc/1/comm"
printf 'fixture-host\n' > "${FIX}/proc/sys/kernel/hostname"
printf '3600.00 7200.00\n' > "${FIX}/proc/uptime"
printf 'MemTotal:       2048000 kB\nMemAvailable:   1024000 kB\n' > "${FIX}/proc/meminfo"
printf 'model name\t: Fixture CPU 3000\n' > "${FIX}/proc/cpuinfo"
out="$(sh "${INFO}" --root "${FIX}" info)" || fail "info on fixture must exit 0"
grep -q '^OS Name: *AWEOS Fixture$' <<<"${out}" || fail "PRETTY_NAME not reported: ${out}"
grep -q '^Version: *9.9-test$' <<<"${out}" || fail "VERSION_ID not reported"
grep -q '^CPU: *Fixture CPU 3000$' <<<"${out}" || fail "CPU model not reported"
grep -q '^Hostname: *fixture-host$' <<<"${out}" || fail "hostname not reported"
grep -q '^Uptime: *60m 0s$' <<<"${out}" || fail "uptime not reported"
grep -q '^Memory: *1000MB / 2000MB$' <<<"${out}" || fail "memory not reported"
grep -q '^Init System: *fixture-init (PID 1, observed)$' <<<"${out}" \
    || fail "observed init not reported"

# 3. status never claims Operational; process count is observed.
out="$(sh "${INFO}" --root "${FIX}" status)" || fail "status must exit 0"
grep -q 'Operational' <<<"${out}" && fail "status must not claim Operational"
grep -q 'not verified by this tool' <<<"${out}" || fail "status must disclaim verification"
grep -q '^Process Count: 2$' <<<"${out}" || fail "process count must count numeric /proc entries: ${out}"
out="$(sh "${INFO}" --root "${TMP}/empty" status)" || fail "status on empty root must exit 0"
grep -q '^Process Count: unknown$' <<<"${out}" || fail "absent /proc must be unknown process count"

# 4. Invoked as aweos-status (the installed symlink name), the
#    default command is status, not info.
cp "${INFO}" "${TMP}/aweos-status"
out="$(sh "${TMP}/aweos-status" --root "${FIX}")" || fail "aweos-status must exit 0"
grep -q 'not verified by this tool' <<<"${out}" \
    || fail "aweos-status must default to status: ${out}"

# 5. Unknown commands/arguments and extra commands are rejected.
sh "${INFO}" bogus >/dev/null 2>&1 && fail "unknown command must exit nonzero"
sh "${INFO}" info status >/dev/null 2>&1 && fail "multiple commands must exit nonzero"
sh "${INFO}" --root >/dev/null 2>&1 && fail "--root without a directory must exit nonzero"
sh "${INFO}" help >/dev/null || fail "help must exit 0"

# 6. diagnostics delegates to the sibling aweos-diagnostics.sh and
#    propagates its fail-closed exit status on an incomplete root.
if out="$(sh "${INFO}" --root "${TMP}/empty" diagnostics)"; then
    fail "diagnostics on empty root must exit nonzero"
fi
grep -q 'AWEOS System Diagnostics' <<<"${out}" \
    || fail "diagnostics must run aweos-diagnostics: ${out}"

echo "PASS: aweos-info reports observed values only, never claims Operational, rejects bad usage."
