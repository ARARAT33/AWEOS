# AWEOS AI Development Log - 2026-12-30 run

## Session objective

Directive section 11: check the previous work and CI results for the
2026-12-29 image/boot piggyback (adeb4f3a), then implement the most valuable
next improvement on master.

## CI audit at session start (2026-12-30)

- Default branch (master) head at session start was 77d25947 (Linux sync bot).
- The branch-integration.yml runs listing shows no run newer than #118
  (2026-12-29, push of 7a7f0b5, Failure with the known startup signature).
  No scheduled run has fired since 2026-12-28, so neither the hourly
  validate-userland piggyback nor the gated build-image-piggyback job has
  executed yet. Their first real result is still pending; the push-trigger
  activation failure still needs the repository owner's action (GitHub
  Support ticket / repo Actions settings).
- No CI pass is claimed from this session either.

## Gap found in the AOSIN C core

src/aosin (aosin_core.c, aosin_spec.h) is never compiled or executed
anywhere: no Makefile target, no CI step, and its unit test
(src/aosin/tests/test_aosin.c) has no runner. The AOSIN package core was
effectively untested dead code. Additionally the installed-package registry
(var/lib/awepkg/*.meta written by install/remove) had no read/discovery API:
nothing could enumerate what is installed.

## Changes (direct commits on master; no branches, PRs, force-pushes; no files under /linux touched)

1. AOSIN installed-package registry discovery API:
   - src/aosin/aosin_spec.h: new aosin_registry_count() and
     aosin_registry_list() declarations.
   - src/aosin/aosin_core.c: registry implementation (readdir over
     <root>/var/lib/awepkg/*.meta, meta parsing into aosin_pkg_info_t,
     is_installed set). Empty registry returns OK with count 0; a truncated
     caller buffer returns AWEOS_ERR_SPACE with the fitting entries written.
     install/remove now share one registry_dir_of() helper.
   - src/aosin/tests/test_aosin.c: extended with registry coverage (empty
     discovery, install-two/list/count, field verification, remove clears
     entries, double-remove is AWEOS_ERR_NOT_FOUND).
2. First real compile+run for the AOSIN C core:
   - scripts/test-aosin-c.sh (new): builds aosin_core.c + test_aosin.c with
     cc/gcc/clang (-std=c11 -Wall -Wextra) in a temp workdir and runs the
     binary; defers with a NOTE when no C compiler exists.
   - Makefile: test-shell now invokes scripts/test-aosin-c.sh, so the hourly
     branch-integration cycle exercises the AOSIN C core (including the
     piggyback job, which runs the full test-shell chain).

## Status at run end

- Honest status: not built, not tested, not booted from this environment. The
  sandbox has no C compiler and no working CI trigger. Validation is deferred
  to the next executing branch-integration cycle (bash -n + test-shell hourly;
  full build/boot on the gated piggyback cycles). If the C build or tests fail
  there, the failure will surface in the run logs and must be fixed next
  session.
- Next session: (1) read the first executing piggyback runs and act on their
  result; (2) extend the same compile-and-run treatment to src/core and
  src/updater C tests; (3) the GitHub-side push/schedule activation failure
  still needs the repository owner's action.
