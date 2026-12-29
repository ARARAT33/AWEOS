# AWEOS AI Development Log - 2026-12-29 run

## Session objective

Directive section 11 step 2: check the previous work and CI results for the
2026-12-28 piggyback validation (f5a2ff6) and act on the result.

## CI audit at session start

- Default branch (master) head was 3a0ea512 (2026-12-29 Linux sync bot, on top
  of f5a2ff6). The commit /checks page for 3a0ea512 reports "no checks for this
  commit" (bot pushes do not trigger workflows; GITHUB_TOKEN).
- The piggyback validate-userland job added by f5a2ff6 has STILL never
  executed: the branch-integration.yml runs listing shows nothing newer than
  #116 (push of f5a2ff6, 2026-12-28, Failure) and #115/#114 (scheduled,
  2026-12-28, both ~1 m, i.e. before the push landed, without the piggyback
  job). The hourly cron fired no run after the push landed on 2026-12-28.
- Push-triggered runs remain dead with the startup signature:
  validate-userland #992 on f5a2ff6 and branch-integration #116 both show
  Failure with no duration and no executed steps. The scheduled Linux sync
  workflow executed normally (the bot commit itself proves it).
- Diagnosis unchanged and now independently re-confirmed: NEW activation
  (push triggers, newly registered schedules) fails at the repository level
  since 2026-12-23; only pre-registered triggers execute. No in-repo change
  can fix the root cause; this needs the repository owner (GitHub Support
  ticket / repo Actions settings review).

## Change (direct commit on master; no branches, PRs, force-pushes; no files under /linux touched)

Commit adeb4f3a: the image/boot pipeline is restored through the same
provably executing hourly workflow that already carries the userland
piggyback.

- .github/workflows/branch-integration.yml: new gated `build-image-piggyback`
  job carrying the full build-and-boot-test step chain from
  build-aweos-x86_64.yml (rust toolchain, apt build deps, Limine host
  utility, verify-linux-readonly before/after build and QEMU, cargo test
  --workspace --no-fail-fast, make test-shell, make image with the CI limine
  config, make test-qemu BIOS+UEFI, diagnostics and release-artifact
  uploads, sha256 artifact verification, step ledger and the fail-closed
  commit-comment attribution contract). A daily gate runs the heavy pipeline
  only when (UTC hour % 6 == 5) on schedule triggers, plus every
  workflow_dispatch trigger; all other cycles skip the heavy steps in
  seconds so the cheap hourly validation is not starved by the workflow's
  concurrency group.
- scripts/test-ci-diagnostics.sh: contract assertions pin the piggyback image
  job, its gate, the tee'd make image invocation, the QEMU boot tests and the
  release artifact verification, so the workaround cannot silently regress.

## Status at run end

- No CI pass is claimed from this environment: the sandbox has no Rust/C
  toolchain and no network-capable workflow trigger, so validation is
  deferred to the next executing branch-integration cycle (cargo/shell
  hourly; image/boot on gated cycles). The commit-comment attribution
  contract will name the long-standing anonymous cargo exit-101 if it
  reproduces.
- Honest limitation: scheduled branch-integration runs fired only ~2-4x/day
  on 2026-12-26..28 despite the hourly cron, so the first gated image cycle
  may take up to a few days to land. The gate is intentionally tolerant
  (four candidate hours per day: 05, 11, 17, 23 UTC).
- Next session: (1) read the first executing piggyback runs; if red, fix the
  attributed error from the mirrored commit comments; (2) if the piggyback
  jobs are green, the standing product priorities resume: terminal boot
  fault attribution, AYUI DRM/KMS backend, AOSIN registry, least-privilege
  session split; (3) the GitHub-side activation failure still needs the
  repository owner's action.
