#!/usr/bin/env bash
# CI diagnostics contract regression:
# 1. The Rust-workspace test step must run with --no-fail-fast and tee its log,
#    so a single early failure cannot hide the rest of the suite.
# 2. The cargo failure diagnostics must be fail-closed: when no known error
#    form matches, the raw log tail is annotated on the run page, so a red
#    cargo step can never stay anonymous.
# 3. Workflow files must never contain downloaded-file receipt metadata.
# 4. The cargo failure tail must be mirrored into a public commit comment on
#    the pushed SHA, so the concrete failure is readable without any
#    authenticated session.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "ERROR: $1" >&2; exit 1; }

for wf in .github/workflows/validate-userland.yml .github/workflows/build-aweos-x86_64.yml; do
  test -f "$wf" || fail "missing workflow file $wf"
  grep -q -- 'cargo test --workspace --no-fail-fast 2>&1 | tee build-cargo-test.log' "$wf" \
    || fail "$wf: cargo test must run --no-fail-fast and tee its log"
  grep -q 'no known error-form lines' "$wf" \
    || fail "$wf: cargo diagnostics lack the fail-closed anonymous-failure annotation"
  if grep -q 'successfully downloaded text file' "$wf"; then
    fail "$wf: downloaded-file receipt metadata committed as source text"
  fi
  grep -q -F 'repos/${GITHUB_REPOSITORY}/commits/${GITHUB_SHA}/comments' "$wf" \
    || fail "$wf: cargo failure tail is not mirrored to a public commit comment"
  grep -q -F 'make test-shell failed on ${GITHUB_SHA}' "$wf" \
    || fail "$wf: shell-test failure tail is not mirrored to a public commit comment"
  grep -q 'contents: write' "$wf" \
    || fail "$wf: cargo diagnostics step lacks contents: write for commit comments"
done

echo "test-ci-diagnostics: OK"
