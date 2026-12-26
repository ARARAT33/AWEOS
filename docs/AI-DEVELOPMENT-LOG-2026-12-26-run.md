# AWEOS AI Development Log — 2026-12-26 run

## Root cause found and fixed: every CI run since 2026-12-23 failed at startup (step-level `permissions:`)

### Evidence
- Runs #985/#986/#987 (validate-userland) and #1055/#1056/#1057 (build-aweos-x86_64)
  all report a bare "Failure" with no step ever executed, on commits
  f8f47a3, c6d13b2, bddc49c — exactly the commits that carry the new
  diagnostics. Runs of the previous diagnostics generation (47bf92a/41cea19,
  #983/#984/#1053/#1054) executed steps normally (2m+ durations).
- The only structural delta in the failing generation is the step-level
  `permissions:` block introduced by f8f47a3. GitHub Actions supports
  `permissions:` at workflow and job level only; a `permissions:` key inside
  a step makes the workflow invalid, so the run fails at startup before any
  step — including the new ledger/catch-all attribution steps — can run.
  That is why bddc49c's catch-all diagnostics produced no commit comment and
  no ledger: they never had a chance to execute.
- The ~20 s anonymous cargo exit-101 and the ~2m50s setup failures attributed
  earlier were pre-f8f47a3 states and remain attributed by those runs; they
  were not re-observable since, because f8f47a3 made every later run die at
  parse time.

### Fix (this commit)
- validate-userland.yml, build-aweos-x86_64.yml: the `contents: write`
  grant moved from the three diagnostics steps to job level (`permissions:
  contents: write` on the `userland` / `build-and-boot-test` jobs);
  all step-level `permissions:` blocks removed. Step behavior, diagnostics
  content, ledger and commit-comment mirroring are byte-identical otherwise.
- scripts/test-ci-diagnostics.sh: the contract now fail-closed rejects any
  step-level `permissions:` block (the exact startup-failure hazard) and
  requires job-level `contents: write` for the commit-comment mirrors.
- No product, runner, test or /linux change. No files under /linux touched.

### Expected outcome
- The next push should run actual steps again for the first time since
  2026-12-23. If the real red state (the pre-f8f47a3 ~20 s cargo failure)
  persists, the ledger + commit-comment attribution will finally name it.
- Honest limits: verified by workflow-listing evidence and structural diff
  only; the sandbox cannot execute Actions. CI on this head is the authority.
