#!/usr/bin/env bash
# Compile and exercise AOSIN package handling: no dummy payload, no fake
# hash/install/verify success, no path traversal via package names.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/aweos-aosin.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT
cd "$tmp_root"
mkdir -p build

cat > aosin_test.c <<'C_TEST'
#include "aosin_spec.h"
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
    if (check(aosin_pkg_create("build/t.asp", PKG_TYPE_ASP, "calculator", "1.0.0", NULL) == AWEOS_OK,
              "header-only create")) return 1;
    if (check(aosin_pkg_create("build/x.asp", PKG_TYPE_ASP, "../evil", "1.0.0", NULL) == AWEOS_ERR_INVALID_PARAM,
              "path-traversal name rejected at create")) return 1;
    if (check(aosin_pkg_create("build/x.asp", PKG_TYPE_ASP, "ok", "1.0.0", "/tmp") == AWEOS_ERR_STAGE,
              "payload packing refused instead of dummy payload")) return 1;

    aosin_pkg_info_t info;
    if (check(aosin_pkg_inspect("build/t.asp", &info) == AWEOS_OK, "inspect")) return 1;
    if (check(info.header.payload_size == 0, "no dummy payload bytes")) return 1;
    if (check(aosin_pkg_verify("build/t.asp") == AWEOS_OK, "empty-payload verify")) return 1;
    if (check(aosin_pkg_install("build/t.asp", "build/rootfs") == AWEOS_OK,
              "header-only register")) return 1;
    if (check(aosin_pkg_remove("../evil", "build/rootfs") == AWEOS_ERR_INVALID_PARAM,
              "path-traversal name rejected at remove")) return 1;
    if (check(aosin_pkg_remove("calculator", "build/rootfs") == AWEOS_OK, "remove")) return 1;

    /* Appended bytes make payload_size lie: inspect must refuse. */
    FILE *f = fopen("build/t.asp", "ab");
    if (check(f != NULL, "open for append")) return 1;
    fputs("PAYLOAD", f); fclose(f);
    if (check(aosin_pkg_inspect("build/t.asp", &info) == AWEOS_ERR_VERIFY,
              "payload_size/file-size mismatch rejected")) return 1;
    if (check(aosin_pkg_verify("build/t.asp") == AWEOS_ERR_VERIFY,
              "tampered package not verified")) return 1;
    if (check(aosin_pkg_install("build/t.asp", "build/rootfs") == AWEOS_ERR_VERIFY,
              "tampered package not installed")) return 1;

    puts("PASS: AOSIN refuses dummy payload, fake verify/install, and path-traversal names.");
    return 0;
}
C_TEST

cc -std=c11 -Wall -Wextra -Werror \
    -I"$repo_root/src/core" -I"$repo_root/src/aosin" \
    "$repo_root/src/aosin/aosin_core.c" aosin_test.c -o aosin_test
./aosin_test
