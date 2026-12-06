# AWEOS AI Development Log — 2026-12-06 (scheduled run)

## Inspection

- Inspected PR #50 (`boot/busybox-cc-flags-last-20261109`) at head `b66e79f`
  (2026-11-27: boot-test serial step summary + run log).
- Check runs on `b66e79f`: **only `userland` PASS** (run 46012513691,
  completed 2026-11-27T14:07Z); `build-and-boot-test` never registered a check
  run on that head, so the new boot-serial step-summary observability has not
  been exercised in CI yet. Combined status is `pending` with zero statuses.
- Confirmed the state from the 2026-11-27 diagnosis: on 973a010 the image
  build passed for the first time in a full-image run, and the failure moved
  to the BIOS/UEFI/direct-kernel boot matrix; the 235-byte instrtrace summary
  implies the guest reached `AWEOS RECOVERY SHELL READY`, i.e. a
  userspace/session failure, not an early CPU fault.
- master was not advanced by this run; the stacked chain stays unmerged.

## Implemented

- `scripts/run-qemu-tests.sh` (commit `7a37f30` on the PR #50 branch): on the
  recovery-shell hand-off failure path the runner now also prints the raw
  serial tail (last 40 lines) after the matching-line grep, so the job log
  carries enough context to attribute the session failure without opening
  artifacts. Failure detection logic, markers, and exit behavior are unchanged.
- Local validation: `sh`-level syntax check PASS; the runner fails closed with
  the expected `ERROR: ISO not found` when no image exists. The full mock
  regression (`scripts/test-qemu-test-runner.sh`, which the change must not
  break) runs in CI's `make test-shell`; no pass claimed until it is green.

## Why this run did not merge or diagnose the boot failure itself

- The boot failure's serial logs exist only inside CI artifacts/summaries of a
  run that never executed on the latest head. This run's primary lever was to
  get the full-image workflow to run again with both the step-summary step and
  the improved in-log serial tail.

## Test results

- Local: syntax PASS, no-image fail-closed PASS. CI on the new head
  (`7a37f30`): pending at run end — no pass claimed.

## Next-run priorities

1. Check the `build-and-boot-test` check run on head `7a37f30` (or newer). If
   it again did not start, investigate the pull_request path-filter evaluation
   and retrigger with a commit touching a filtered path (`scripts/`).
2. On boot-test failure, read the new "Summarize boot-test serial output"
   step summary via the check-run API and attribute the userspace/session
   failure that reaches the recovery shell (AYUI EventLoop creation is the
   current best hypothesis from the 2026-11-27 diagnosis).
3. If the boot matrix passes, the reconciled head becomes the candidate to
   close the stacked PR chain (PRs #43–#50) into master.
4. Merge the dated logs (2026-11-12..2026-11-27, 2026-12-06) into
   `docs/AI-DEVELOPMENT-LOG.md` when reconciling the chain.
