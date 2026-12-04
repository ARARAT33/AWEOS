#!/usr/bin/env bash
# Reproduce the index-tree verification used by the Linux-only sync workflow.
set -euo pipefail

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
UPSTREAM="$WORK/upstream"
REPO="$WORK/repo"

mkdir -p "$UPSTREAM/kernel" "$UPSTREAM/arch/x86"
git -C "$UPSTREAM" init -q -b master
git -C "$UPSTREAM" config user.name "AWEOS Test"
git -C "$UPSTREAM" config user.email "aweos-test@example.invalid"
printf 'upstream kernel\n' > "$UPSTREAM/Makefile"
printf 'upstream config\n' > "$UPSTREAM/Kconfig"
printf 'kernel source\n' > "$UPSTREAM/kernel/init.c"
printf 'arch source\n' > "$UPSTREAM/arch/x86/boot.S"
git -C "$UPSTREAM" add .
git -C "$UPSTREAM" commit -qm "upstream kernel fixture"

mkdir -p "$REPO/linux/kernel" "$REPO/linux/arch"
git -C "$REPO" init -q -b master
git -C "$REPO" config user.name "AWEOS Test"
git -C "$REPO" config user.email "aweos-test@example.invalid"
printf 'old kernel\n' > "$REPO/linux/Makefile"
printf 'keep this file\n' > "$REPO/README.md"
git -C "$REPO" add .
git -C "$REPO" commit -qm "initial repository fixture"
git -C "$REPO" remote add linux-upstream "$UPSTREAM"
git -C "$REPO" fetch -q --no-tags linux-upstream master

# Mirror the workflow's scoped replacement and corrected index-tree lookup.
git -C "$REPO" rm -r --quiet -- linux
git -C "$REPO" read-tree --prefix=linux/ -u linux-upstream/master
index_tree="$(git -C "$REPO" write-tree)"
indexed_linux_tree="$(git -C "$REPO" rev-parse "${index_tree}:linux")"
upstream_tree="$(git -C "$REPO" rev-parse 'linux-upstream/master^{tree}')"
test "$indexed_linux_tree" = "$upstream_tree"
test -f "$REPO/linux/Makefile"
test -f "$REPO/linux/Kconfig"
test -f "$REPO/linux/kernel/init.c"
test -f "$REPO/linux/arch/x86/boot.S"
test "$(cat "$REPO/README.md")" = "keep this file"
outside="$(git -C "$REPO" diff --cached --name-only -- . ':(exclude)linux/**')"
test -z "$outside"

echo "PASS: staged linux subtree matches upstream and no paths outside /linux are staged."
