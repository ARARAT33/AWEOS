# AWEOS AI Development Log - 2026-12-28 run

## Session objective

Directive section 11 step 2: check previous work and CI results for the
2026-12-27 schedule workaround (cfd1abe) and act on the result.

## New decisive evidence: the schedule workaround is ineffective

The 2026-12-27 session concluded that schedule-triggered runs execute while
push-triggered runs fail at startup, and added cron schedules to
validate-userland.yml (every 2 h) and build-aweos-x86_64.yml (daily) as a
workaround. This session checked the actual outcome on the public Actions
surfaces:

- As of 2026-12-28, NEITHER workflow has produced a single scheduled run.
  validate-userland shows no run newer than #991 (push, 2026-12-27);
  build-aweos-x86_64 shows no run newer than #1061 (push). The crons
  (37 */2 * * * and 11 5 * * *) should have fired at 16:37/18:37/... on
  2026-12-27 and at 05:11 on 2026-12-28. They did not.
- Meanwhile the LONG-EXISTING scheduled workflows keep executing normally on
  the same days: AWEOS Linux Kernel Sync #130/#131 and Safe branch
  integration #105-#115 all completed successfully, including on 2026-12-28.

## Refined diagnosis

The distinction is not push vs schedule; it is NEW ACTIVATION vs ALREADY
REGISTERED. Since 2026-12-23, nothing new activates in this repository:
- every push-triggered run fails at startup with the no-duration/no-steps
  signature (including the minimal ci-probe.yml), and
- newly added schedule triggers never register and never fire,
while workflows whose triggers were registered BEFORE 2026-12-23
(aweos-linux-sync.yml, branch-integration.yml) keep executing on schedule.
This is consistent with a repository/account-level activation failure at
GitHub, not with anything in the workflow files' content. The previous
sessions' bisect evidence (probe failure, clean YAML diff) supports this.

Consequence: the schedule workaround in cfd1abe cannot work, because
registering a new schedule requires the same broken activation. No fix is
possible from inside the repository; this needs GitHub Support / a
repository Actions settings review by the owner. Until then, master has no
CI.

## What was changed (this commit)

- .github/workflows/branch-integration.yml: new validate-userland job in the
  hourly Safe branch integration workflow - the one workflow whose
  pre-existing schedule provably executes. It runs on the default-branch
  head: verify-linux-readonly, cargo metadata, cargo test --workspace
  --no-fail-fast (tee'd), make test-shell (tee'd), with the same fail-closed
  diagnostics contract as validate-userland.yml (step ledger, error
  annotations, commit-comment mirroring, catch-all attribution; job-level
  contents: write only). This restores real CI validation of master while
  the activation failure persists.
- scripts/test-ci-diagnostics.sh: new contract assertions pin the piggyback
  job, its tee'd test invocations, the commit-comment mirror and the hourly
  schedule, so the workaround cannot silently regress.
- docs/AI-DEVELOPMENT-LOG-2026-12-28-run.md: this entry.
- No product code, kernel, /linux or build behavior changed. No files under
  /linux touched.

## Status at run end

- CI red state on master: unchanged and unattributable from public surfaces;
  the anonymous cargo failure (last executing run #984, 2026-12-22) still
  needs one real execution to be named. With the piggyback job the next
  hourly branch-integration run should finally provide it.
- Next session: read the first piggyback validation run; if red, attribute
  the cargo/shell failure from the mirrored diagnostics and fix the product
  code. Separately, the GitHub-side activation failure needs the repository
  owner's action (GitHub Support ticket / repo Actions settings review);
  no in-repo change can fix it.
