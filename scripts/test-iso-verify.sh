#!/usr/bin/env bash
# ISO validation must be structural and honest: a big non-ISO file fails,
# a real ISO9660 PVD passes, and no version/checksum is invented.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-iso.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT
cd "$tmp_root"

# Fixtures: 2 MiB of zeros (not an ISO) and the same with a valid PVD.
dd if=/dev/zero of=not-iso.bin bs=1M count=2 status=none
cp not-iso.bin real.iso
printf '\001CD001\001' | dd of=real.iso bs=1 seek=32768 conv=notrunc status=none
printf 'tiny' > tiny.iso

cat > iso_test.c <<'C_TEST'
#include "iso_verify.h"
#include "logging.h"
#include <stdio.h>
#include <string.h>
void aweos_log(aweos_log_level_t level, const char *fmt, ...) {
    (void)level; (void)fmt;
}
static int check(int ok, const char *what) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", what); return 1; }
    return 0;
}
int main(void) {
    aweos_iso_manifest_t m;
    if (check(aweos_iso_validate("not-iso.bin", &m) == AWEOS_ERR_VERIFY,
              "large non-ISO file must not pass")) return 1;
    if (check(!m.is_valid, "non-ISO must not be marked valid")) return 1;
    if (check(aweos_iso_validate("tiny.iso", &m) == AWEOS_ERR_VERIFY,
              "tiny file must not pass")) return 1;
    if (check(aweos_iso_validate("missing.iso", &m) == AWEOS_ERR_IO,
              "missing file is an I/O error")) return 1;
    if (check(aweos_iso_validate("real.iso", &m) == AWEOS_OK,
              "ISO9660 PVD image passes structural validation")) return 1;
    if (check(m.is_valid && m.size_bytes == 2u * 1024u * 1024u, "size recorded")) return 1;
    if (check(strcmp(m.version, "unknown") == 0, "version not invented")) return 1;
    if (check(m.checksum_sha256[0] == '\0', "checksum not fabricated")) return 1;
    puts("PASS: ISO validation is structural (CD001 PVD) and invents no version/checksum.");
    return 0;
}
C_TEST

cc -std=c11 -Wall -Wextra -Werror \
    -I"$repo_root/src/core" \
    "$repo_root/src/core/iso_verify.c" iso_test.c -o iso_test
./iso_test
