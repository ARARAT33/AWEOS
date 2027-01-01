# AWEOS AI development log - 2027-01-01 run

## Session objective

Directive section 11 step 2: check the previous work and CI results, find the
most important defect, and fix it. The 2026-12-29 run's top priority was "read
the first executing piggyback runs and fix the attributed error."

## CI audit at session start (public Actions HTML + commit/checks page)

- Default branch (master) head at session start: 07a0f432 (2027-01-01 Linux
  sync bot) on top of 0902819 (2026-12-31 Ararat commit: wired the four
  never-executed C test suites into make test-shell).
- NEW EVIDENCE - the outage is now TOTAL, not partial:
  * branch-integration.yml produced NO scheduled run after #115 (2026-12-28)
    even though its hourly cron ("17 * * * *") is pre-registered and provably
    executed before. Its own runs page shows #116-#120 (pushes of
    f5a2ff6..0902819) as push-triggered Failures, then nothing scheduled.
    Therefore the 2026-12-28/29 piggyback jobs in that file have NEVER
    executed once.
  * validate-userland.yml (#992-#996) and build-aweos-x86_64.yml
    (#1062-#1066) push-triggered runs continue to fail at startup (no check
    run appears on the pushed commit's /checks page; only the sync workflow's
    check run does).
  * The ONLY executing trigger left in the whole repository is
    aweos-linux-sync.yml's pre-registered daily 03:23 UTC cron: it pushed the
    bot commits on 2026-12-29, 2026-12-30 and 2027-01-01, and its check run
    executes (6m19s on the 0902819 commit page).
  * Why branch-integration stopped firing after 2026-12-28 is a GitHub-side
    question the connector cannot answer (no workflow-run/CI tools). The
    observable fact is that the 2026-12-29 commit adeb4f3 edited that
    workflow file and its schedule never fired again.

## Change (direct commits on the default branch; no branches, PRs, force-pushes; no files under /linux touched)

Commit 1 of 2 - "ci: restore real CI validation on the last provably
executing workflow (linux-sync carrier)":

- .github/workflows/aweos-linux-sync.yml: new validate-userland-piggyback
  job on the sync carrier, running the full userland validation suite
  (checkout -> rust toolchain -> C toolchain -> verify-linux-readonly ->
  cargo metadata -> cargo test --workspace --no-fail-fast with teed log ->
  make test-shell with teed log) once per day on the 03:23 UTC cycle, with
  the complete fail-closed diagnostics contract: build-step-status ledger,
  step-summary failure tails, the anonymous-failure ::error annotation, and
  public commit-comment mirroring (cargo, shell, and catch-all attribution).
  The sync-linux-only job is byte-identical: a red validation job can never
  block, revert, or corrupt the /linux synchronization.
- scripts/test-ci-diagnostics.sh: aweos-linux-sync.yml added to the looped
  diagnostics-contract file list (so the carrier must keep the same teed
  logs, commit-comment mirroring, ledger, job-level permissions, schedule
  trigger, and no step-level permissions), plus a new contract section 8
  requiring the validate-userland-piggyback job and the daily cron to exist.

## Status at run end

- No CI pass is claimed from this environment: the sandbox has no Rust/C
  toolchain and cannot trigger workflows. First real validation will be the
  next aweos-linux-sync run (daily 03:23 UTC), whose piggyback job now runs
  cargo test --workspace and make test-shell on the default-branch head and,
  if red, will name the concrete failure in public commit comments on the
  pushed SHA.
- Honest limitation: validation cadence drops from hourly (intent) to daily
  (currently possible). This is the best available carrier, not a desirable
  end state.
- The repository-wide Actions activation failure (push triggers dead since
  2026-12-23; branch-integration's hourly schedule dead since 2026-12-28;
  ci-probe.yml added 2026-12-27 also never executed) still needs the
  repository owner: open a GitHub Support ticket and review the repo's
  Actions settings. No in-repo change can fix it.

## Next session priorities

1. Read the next aweos-linux-sync run (03:23 UTC) and act on the piggyback
   result: if red, fix the attributed error from the public commit comments;
   if green, real CI validation is restored and product work resumes.
2. If the sync carrier also stops executing, the only remaining in-repo
   option is a new repository (this one's Actions activation is broken) -
   surface that decision to Ararat.
3. Standing product priorities: terminal boot fault attribution
   (pc=0xffffffff8717c593), AYUI DRM/KMS backend, AOSIN registry expansion,
   least-privilege session split.
