# AWEOS AI Development Log - 2026-12-27 run

## Session objective

Directive section 11 step 2 (check previous work and CI results) and the
2026-12-26 session's next step: read exact-head CI on 66be5a1 and, if the
red state persists, attribute it.

## What was found

- The 66be5a11 fix (step-level permissions moved to job level in
  validate-userland.yml and build-aweos-x86_64.yml) is present on master:
  both files fetched from refs/heads/master contain no step-level
  permissions block and carry the job-level contents: write grant.
- Both files were diffed line by line against the last version that
  actually executed (validate-userland.yml at 41cea19, run #984, 2m10s):
  the only deltas are the ledger steps, the per-step and catch-all
  failure-attribution steps and the permission scope changes. No tab
  characters, no non-ASCII bytes, no structural YAML problem found.
- Public CI evidence read from the unauthenticated HTML surfaces:
  - validate-userland runs #985-#989 all report Failure with NO duration,
    the same signature as the confirmed startup failures #985-#987, while
    every executed run (#979-#984) shows a duration (1m06s-3m36s).
  - build-aweos-x86_64 runs #1055-#1059 show the same signature.
  - The commit checks page for 66be5a1 lists only the sync-linux-only
    job; no executed userland/image check-run steps are rendered for it,
    consistent with a startup failure rather than a step failure.
  - The commit page for 66be5a1 has 0 commit comments: none of the
    diagnostics steps (ledger mirror, catch-all attribution) executed,
    which they would have on any real step failure.
- Conclusion: the red state on 66be5a1 is still a startup failure, not
  the previously suspected cargo exit-101. The step-level permissions
  root cause is gone, and no file-level YAML problem was found, so the
  remaining cause is either environment-level (runner/repository/account)
  or a subtle file-level invalidity that the diff could not expose.

## What was changed (this commit)

- .github/workflows/ci-probe.yml: new diagnostic workflow with two
  minimal jobs (probe-echo: bare shell step; probe-checkout:
  actions/checkout@v5 + shell step). If probe-echo fails, the cause is
  runner/repository-level; if only probe-checkout fails, the cause is an
  action dependency; if both pass, the cause lives inside the two real
  workflow files.
- scripts/ci-startup-probe.sh: new file under scripts/** so this commit
  also retriggers validate-userland.yml and build-aweos-x86_64.yml on an
  exact head (they do not trigger on unrelated workflow-file additions).
  The script is a documented no-op marker; it must never itself turn a
  run red.
- No product code, kernel, /linux, test or build behavior changed.
  No files under /linux touched.

## Status at run end

- CI on this head: pending; no pass claimed.
- Next run: read ci-probe results (both jobs) and the retriggers of the
  two real workflows on this exact head, and conclude the bisect.

## Follow-up in the same run: probe result and the schedule workaround

- The bisect answered definitively: .github/workflows/ci-probe.yml run #1
  on 6714833 (commit 6714833c) FAILED with the same no-duration,
  no-executed-step signature. That workflow contains two trivial jobs
  (a bare echo step and actions/checkout@v5 + echo), has no step-level
  permissions, no custom runners and no expressions beyond
  GH-less defaults, and its YAML is minimal by construction.
  Therefore the startup failure is NOT caused by the contents of
  validate-userland.yml or build-aweos-x86_64.yml.
- The same repository's scheduled workflow (aweos-linux-sync.yml,
  sync-linux-only, ubuntu-latest, actions/checkout@v5, workflow-level
  contents: write) executed and succeeded on the same days (for example
  the Dec 27 run, 9m23s). Runners, the ubuntu-latest label, checkout@v5
  and the account all work for schedule-triggered events.
- Conclusion of the bisect: since 2026-12-23, push-triggered workflow
  runs in this repository fail at startup regardless of workflow
  content, while schedule-triggered runs execute. The failing push runs
  were all created by pushes of ARARAT33; every executed run (#979-#984,
  userland) predates 2026-12-23.
- Workaround implemented in this commit: schedule triggers added to
  validate-userland.yml (every 2 hours, cron 37 */2 * * *) and
  build-aweos-x86_64.yml (daily, cron 11 5 * * *), with an explanatory
  comment. Scheduled runs execute on the default branch head, so master
  regains real CI validation (cargo/shell tests, image build, QEMU boot
  matrix and the full diagnostics apparatus) even while push triggers
  remain broken.
- scripts/test-ci-diagnostics.sh: new contract assertion requires a
  schedule trigger in both workflows, so the workaround cannot silently
  regress.
- The probe workflow stays in place: once push-triggered runs are fixed
  (or if a future scheduled probe run fails), it provides a cheap
  canary.
- Status: the first scheduled userland run is expected within 2 hours of
  this commit; no pass claimed in this session.
