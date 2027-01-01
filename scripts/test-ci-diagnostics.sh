#!/usr/bin/env bash
# CI diagnostics contract regression:
# 1. The Rust-workspace test step must run with --no-fail-fast and tee its log,
#    so a single early failure cannot hide the rest of the suite.
# 2. The cargo failure diagnostics must be fail-closed: when no known error
#    form matches, the raw log tail is annotated on the run page, so a red
#    cargo step can never stay anonymous.
# 3. Workflow files must never contain downloaded-file receipt metadata.
# 4. The cargo and shell-test failure tails must be mirrored into public
#    commit comments on the pushed SHA, so the concrete failure is readable
#    without any authenticated session.
# 5. Every critical step appends to a step-status ledger, and a catch-all
#    failure-attribution step mirrors the ledger and summary to the commit
#    page, so even failures in steps without their own diagnostics (apt,
#    limine, toolchain, checkout) are publicly attributed.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "ERROR: $1" >&2; exit 1; }

for wf in .github/workflows/validate-userland.yml .github/workflows/build-aweos-x86_64.yml .github/workflows/aweos-linux-sync.yml; do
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
  # GitHub Actions does not support step-level permissions: a workflow that
  # carries a permissions: block inside a step fails at startup before any
  # step runs (the red state of runs #985-#987 and #1055-#1057). Write
  # permission must therefore live at job level only.
  if grep -qE '^        permissions:' "$wf"; then
    fail "$wf: step-level permissions: block present (unsupported by Actions; run fails at startup)"
  fi
  grep -qE '^    permissions:' "$wf" \
    || fail "$wf: job-level permissions block is missing"
  grep -qE "cron: '" "$wf" \
    || fail "$wf: no schedule trigger (push-triggered runs startup-fail since 2026-12-23; scheduled runs execute, see docs/AI-DEVELOPMENT-LOG-2026-12-27-run.md)"
  grep -qE '^      contents: write' "$wf" \
    || fail "$wf: job lacks contents: write for commit comments"
  grep -q -F 'echo "ok: apt-setup" >> build-step-status.log' "$wf" \
    || fail "$wf: the apt setup step does not append to the step-status ledger"
  grep -q 'Publish failure attribution (catch-all)' "$wf" \
    || fail "$wf: the catch-all failure-attribution step is missing"
  grep -q -F 'tail -n 40 build-step-status.log' "$wf" \
    || fail "$wf: the attribution step does not publish the step-status ledger"
done


# 6. PIGGYBACK VALIDATION (2026-12-28): since 2026-12-23 push-triggered runs
#    and newly added schedule triggers never activate, so the hourly
#    branch-integration workflow (whose pre-existing schedule provably
#    executes) must carry the validate-userland job: shell + Rust tests on
#    the default-branch head, with the same fail-closed diagnostics contract.
test -f .github/workflows/branch-integration.yml \
  || fail "missing workflow file .github/workflows/branch-integration.yml"
biw=".github/workflows/branch-integration.yml"
grep -q 'validate-userland:' "$biw" \
  || fail "$biw: the piggyback validate-userland job is missing"
grep -q -- 'cargo test --workspace --no-fail-fast 2>&1 | tee build-cargo-test.log' "$biw" \
  || fail "$biw: piggyback cargo test must run --no-fail-fast and tee its log"
grep -q -- 'make test-shell 2>&1 | tee build-test-shell.log' "$biw" \
  || fail "$biw: piggyback shell tests must tee their log"
grep -q -F 'repos/${GITHUB_REPOSITORY}/commits/${GITHUB_SHA}/comments' "$biw" \
  || fail "$biw: piggyback failures must be mirrored to a public commit comment"
grep -q -F 'cron: "17 * * * *"' "$biw" \
  || fail "$biw: the hourly schedule trigger is missing (it is the only provably executing trigger)"


# 7. PIGGYBACK IMAGE BUILD (2026-12-29): the same provably executing hourly
#    workflow must also carry the full image/boot pipeline behind a daily
#    gate, because build-aweos-x86_64.yml's own triggers cannot activate
#    (new activation is broken in this repository since 2026-12-23).
grep -q 'build-image-piggyback:' "$biw" \
  || fail "$biw: the piggyback image-build job is missing"
grep -q 'Daily run gate' "$biw" \
  || fail "$biw: the piggyback image-build daily gate is missing"
grep -q "steps.gate.outputs.run == 'true'" "$biw" \
  || fail "$biw: piggyback heavy steps are not gated on the daily gate"
grep -q -- 'AWEOS_LIMINE_CONFIG=Bootloader/x86_64/limine-ci.conf make image 2>&1 | tee build-make-image.log' "$biw" \
  || fail "$biw: piggyback make image must run the CI limine config and tee its log"
grep -q 'make test-qemu' "$biw" \
  || fail "$biw: piggyback QEMU boot tests are missing"
grep -q 'AWEOS-x86_64.iso' "$biw" \
  || fail "$biw: piggyback release artifact verification is missing"

echo "test-ci-diagnostics: OK"


# 8. PIGGYBACK ON THE LINUX SYNC CARRIER (2027-01-01): branch-integration.yml
#    stopped executing entirely after 2026-12-28 (no scheduled run since #115;
#    every push-triggered run in the repository dies at startup before any
#    step), so the only provably executing workflow left is
#    aweos-linux-sync.yml (daily 03:23 UTC cron, proven by bot commits
#    2026-12-29..2027-01-01). It must carry the sync-carrier piggyback
#    validation job with the same fail-closed diagnostics contract (looped
#    checks above) and keep its daily schedule trigger.
swf=".github/workflows/aweos-linux-sync.yml"
grep -q 'validate-userland-piggyback:' "$swf" \
  || fail "$swf: the sync-carrier piggyback validation job is missing"
text/plain; charset=utf-8#!/usr/bin/env bash
# CI diagnostics contract regression:
# 1. The Rust-workspace test step must run with --no-fail-fast and tee its log,
#    so a single early failure cannot hide the rest of the suite.
# 2. The cargo failure diagnostics must be fail-closed: when no known error
#    form matches, the raw log tail is annotated on the run page, so a red
#    cargo step can never stay anonymous.
# 3. Workflow files must never contain downloaded-file receipt metadata.
# 4. The cargo and shell-test failure tails must be mirrored into public
#    commit comments on the pushed SHA, so the concrete failure is readable
#    without any authenticated session.
# 5. Every critical step appends to a step-status ledger, and a catch-all
#    failure-attribution step mirrors the ledger and summary to the commit
#    page, so even failures in steps without their own diagnostics (apt,
#    limine, toolchain, checkout) are publicly attributed.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "ERROR: $1" >&2; exit 1; }

for wf in .github/workflows/validate-userland.yml .github/workflows/build-aweos-x86_64.yml .github/workflows/aweos-linux-sync.yml; do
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
  # GitHub Actions does not support step-level permissions: a workflow that
  # carries a permissions: block inside a step fails at startup before any
  # step runs (the red state of runs #985-#987 and #1055-#1057). Write
  # permission must therefore live at job level only.
  if grep -qE '^        permissions:' "$wf"; then
    fail "$wf: step-level permissions: block present (unsupported by Actions; run fails at startup)"
  fi
  grep -qE '^    permissions:' "$wf" \
    || fail "$wf: job-level permissions block is missing"
  grep -qE "cron: '" "$wf" \
    || fail "$wf: no schedule trigger (push-triggered runs startup-fail since 2026-12-23; scheduled runs execute, see docs/AI-DEVELOPMENT-LOG-2026-12-27-run.md)"
  grep -qE '^      contents: write' "$wf" \
    || fail "$wf: job lacks contents: write for commit comments"
  grep -q -F 'echo "ok: apt-setup" >> build-step-status.log' "$wf" \
    || fail "$wf: the apt setup step does not append to the step-status ledger"
  grep -q 'Publish failure attribution (catch-all)' "$wf" \
    || fail "$wf: the catch-all failure-attribution step is missing"
  grep -q -F 'tail -n 40 build-step-status.log' "$wf" \
    || fail "$wf: the attribution step does not publish the step-status ledger"
done


# 6. PIGGYBACK VALIDATION (2026-12-28): since 2026-12-23 push-triggered runs
#    and newly added schedule triggers never activate, so the hourly
#    branch-integration workflow (whose pre-existing schedule provably
#    executes) must carry the validate-userland job: shell + Rust tests on
#    the default-branch head, with the same fail-closed diagnostics contract.
test -f .github/workflows/branch-integration.yml \
  || fail "missing workflow file .github/workflows/branch-integration.yml"
biw=".github/workflows/branch-integration.yml"
grep -q 'validate-userland:' "$biw" \
  || fail "$biw: the piggyback validate-userland job is missing"
grep -q -- 'cargo test --workspace --no-fail-fast 2>&1 | tee build-cargo-test.log' "$biw" \
  || fail "$biw: piggyback cargo test must run --no-fail-fast and tee its log"
grep -q -- 'make test-shell 2>&1 | tee build-test-shell.log' "$biw" \
  || fail "$biw: piggyback shell tests must tee their log"
grep -q -F 'repos/${GITHUB_REPOSITORY}/commits/${GITHUB_SHA}/comments' "$biw" \
  || fail "$biw: piggyback failures must be mirrored to a public commit comment"
grep -q -F 'cron: "17 * * * *"' "$biw" \
  || fail "$biw: the hourly schedule trigger is missing (it is the only provably executing trigger)"


# 7. PIGGYBACK IMAGE BUILD (2026-12-29): the same provably executing hourly
#    workflow must also carry the full image/boot pipeline behind a daily
#    gate, because build-aweos-x86_64.yml's own triggers cannot activate
#    (new activation is broken in this repository since 2026-12-23).
grep -q 'build-image-piggyback:' "$biw" \
  || fail "$biw: the piggyback image-build job is missing"
grep -q 'Daily run gate' "$biw" \
  || fail "$biw: the piggyback image-build daily gate is missing"
grep -q "steps.gate.outputs.run == 'true'" "$biw" \
  || fail "$biw: piggyback heavy steps are not gated on the daily gate"
grep -q -- 'AWEOS_LIMINE_CONFIG=Bootloader/x86_64/limine-ci.conf make image 2>&1 | tee build-make-image.log' "$biw" \
  || fail "$biw: piggyback make image must run the CI limine config and tee its log"
grep -q 'make test-qemu' "$biw" \
  || fail "$biw: piggyback QEMU boot tests are missing"
grep -q 'AWEOS-x86_64.iso' "$biw" \
  || fail "$biw: piggyback release artifact verification is missing"

echo "test-ci-diagnostics: OK"


# 8. PIGGYBACK ON THE LINUX SYNC CARRIER (2027-01-01): branch-integration.yml
#    stopped executing entirely after 2026-12-28 (no scheduled run since #115;
#    every push-triggered run in the repository dies at startup before any
#    step), so the only provably executing workflow left is
#    aweos-linux-sync.yml (daily 03:23 UTC cron, proven by bot commits
#    2026-12-29..2027-01-01). It must carry the sync-carrier piggyback
#    validation job with the same fail-closed diagnostics contract (looped
#    checks above) and keep its daily schedule trigger.
grep -q 'validate-userland-piggyback:' "$swf" \
  || fail "$swf: the sync-carrier piggyback validation job is missing"
repo://ARARAT33/AWEOS/sha/8682d6eed6810a561492a331b63d44cba08e42e8/contents/scripts/test-ci-diagnostics.shresource