# AWEOS AI Development Log - 2026-12-22 (autonomous run)

Working branch: master (this repository has no main ref; master is the
default development branch and is treated as "main" per the standing
directive).

## Session audit (start state)

- master head at session start: 5c4ed87 (test(qemu): boot-gate precedence
  regression), followed by sync-bot commit 66512724 (Sync /linux with
  torvalds/linux c912c0c963de).
- CI state on 5c4ed87: Validate AWEOS Userland #979 FAILED (2m 8s);
  AWEOS x86_64 Build, Image and Boot Tests #1050 FAILED (2m 54s).
  Earlier: #978 failed (2m 1s), #977 passed (3m 1s), #976 failed (1m 18s,
  known Tier-4 signing fixture bug, fixed by 5c4ed872's parent f0fa898).

## Diagnosis performed this session

- The 2026-12-21 readiness/boot-gate changes were reviewed line by line
  against scripts/run-qemu-tests.sh: the panic-precedence tier, the
  abnormal-exit tier, the headless tier, the UEFI tier and the
  missing-OVMF tier all match the runner's fail-closed messages, exit
  paths and grep anchors. No defect found.
- The 2026-12-19 AWEUI/src/wayland.rs headless-fallback change was
  reviewed against the file's own imports, struct fields and helper
  signatures: no compile defect found by inspection. No local Rust
  toolchain exists in this environment, so this is review, not proof.
- The image/boot job shows repeated early failures at a consistent
  ~2m30s-2m55s across unrelated commits (#1036-#1050), while the very
  similar run #1048 (commit f0fa898) reached "Build AWEOS images" and
  failed at 17m 20s. A fixed early duration independent of the commit
  content points at the setup phase (apt install or the Limine
  clone/bootstrap/build), not at product code.
- The userland workflow had no failure diagnostics at all: a failed
  make test-shell or cargo test step produced no step summary and no
  annotations, so the failing tier could not be attributed from the
  public run pages. The connector environment cannot read Actions run
  pages (run IDs are not exposed) or the REST API, so this observability
  gap was the blocking limitation.

## Changes (commit series on master)

1. ci(userland): retry apt setup and publish fail-closed failure
   summaries - .github/workflows/validate-userland.yml now retries
   apt-get 3x fail-closed, tees make test-shell and cargo test output,
   and publishes failure tails into the job step summary.
2. ci(image): retry setup phase and publish shell/cargo failure
   summaries - .github/workflows/build-aweos-x86_64.yml now retries
   apt-get and the Limine host-utility build 3x fail-closed and tees
   cargo test / make test-shell into step summaries, matching the
   existing make-image/QEMU diagnostics pattern. Also added
   if-no-files-found: ignore to the release-artifact upload step so a
   partial build cannot fail the upload step after the real failure is
   already reported.

No product, boot, test or runner behavior changed. No files under
/linux were touched. Failing CI stays failing by design: these commits
only make failures readable and the setup phase transient-resistant.
The next runs' pass/fail status and durations (readable from the public
workflow pages) will attribute the remaining red state:
- if userland fails again at ~2m with the new summary present, the
  summary names the exact failing tier or compiler error;
- if the image job now passes setup and fails later, the earlier ~2m50s
  failures were setup flakes.

## Environment limits (honest)

- No Rust toolchain, gcc, make or openssl in this environment; the
  sandbox shell also lost filesystem access mid-session (a tooling
  validation bug on a dangling symlink), so local reproduction of
  make test-shell was not possible beyond static review.
- No pass is claimed for any CI run in this session; exact-head CI
  results remain the authority.

## Next priorities

1. Read the new run results on the two hardened workflows; if red, the
   step summaries now name the concrete failure.
2. Fix the attributed failure (test tier, compile error or setup).
3. Then return to the standing boot-path priorities: attribute the
   terminal boot fault pc=0xffffffff8717c593 from the image/boot run
   summary once a run again reaches the boot-test step, using
   scripts/attribute-fault-rip.sh.
