# AWEOS AI Development Log - 2026-12-31 run

## Session objective

Directive section 11: check the previous work and CI results, then implement
the most valuable next improvement on the single working branch (master; the
repository has no "main" branch - 404 on refs/heads/main - so master is the
mission's effective "main", as in every prior session).

## CI audit at session start (2026-12-31)

- The GitHub connector available to this environment has no workflow-run
  listing capability (search over github_app functions returns no list-workflow
  -runs tool), so the first executing results of the 2026-12-29 image/boot
  piggyback and the hourly validate-userland job could not be read this
  session. No CI result is claimed from this run.
- Push/schedule activation failure diagnosis from 2026-12-28/29 stands; it
  still needs repository-owner action (GitHub Support / Actions settings).

## Gap found: dead C test suites in src/core and src/updater

Following up the 2026-12-30 log's next-session item (2): the repository ships
four C unit-test suites with real compile-and-run runners, and until now
NOTHING invoked them:

- src/core/tests/run_archive_tests.sh (archive + transaction regression, ASan/UBSan)
- src/core/tests/run_boot_mode_tests.sh (BIOS/UEFI detection via storage.c)
- src/updater/tests/run_updater_tests.sh (update transaction fail-closed semantics)
- src/core/tests/test_core.c had NO runner at all.

None of them appears in the Makefile test-shell chain or in any workflow, so
they were never compiled or executed anywhere. This is the same class of gap
as the AOSIN C core found on 2026-12-30.

Static analysis found a latent link defect in run_archive_tests.sh: it
compiles transaction.c, which calls aweos_iso_validate() (defined in
src/core/iso_verify.c), but iso_verify.c was not in the compile line - the
suite would have failed at link time on its very first execution.

## Changes (direct commits on master; no branches, PRs, force-pushes; no files under /linux touched)

1. src/core/tests/run_core_tests.sh (new): first runner for test_core.c,
   compiling storage.c, transaction.c, archive.c, iso_verify.c and logging.c
   with -std=c11 -Wall -Wextra -Werror.
2. src/core/tests/run_archive_tests.sh: added the missing src/core/iso_verify.c
   to the compile line so the transaction link is complete.
3. scripts/test-core-c.sh (new): runs all four suites (core, archive, boot
   mode, updater) through their runners, with the same CC-discovery and
   NOTE-deferral contract as scripts/test-aosin-c.sh.
4. Makefile: test-shell now invokes scripts/test-core-c.sh after
   scripts/test-aosin-c.sh, so every make test-shell (hourly validate-userland
   and the gated image piggyback) compiles and executes these suites.

## Status at run end

- Honest status: not built, not tested, not booted from this environment. The
  sandbox has no C compiler and no CI-reading capability. The first real
  compile+run of these suites is deferred to the next executing
  branch-integration cycle; if any suite fails there (link, assert or
  sanitizer), the failure will surface in make test-shell and must be fixed
  next session.
- Next session: (1) read the CI results of this commit and the pending
  piggyback runs; (2) fix any attributed failure; (3) extend coverage to the
  remaining untested C sources (src/installer, src/wlin) the same way.
