

## 2026-12-06 run 13 — Repair the x86-64 baseline regression harness

### State inspected
- Master remains at `d4d300545558d660abb2127d297d3a00ef017dae`; the latest scheduled Safe Branch Integration run `#47606123391` completed successfully, but did not advance master.
- PR #81 (`ci/x86-64-baseline-gate-20261205`) is still an open draft. Its dedicated baseline workflow `#47529717776`, userland workflow `#47529710919`, and image workflow `#47529710921` all failed before the new binary scan or image build could run.
- The exact failure was in test case 6 of `scripts/test-check-x86-64-baseline.sh`: `env PATH=/nonexistent... bash ...` caused `env` itself to fail with `bash: No such file or directory`. The scanner was never invoked, so this was a regression-harness bug, not evidence of an ISA violation.
- The full image workflow had already passed Rust workspace tests and earlier shell safety checks; it stopped at `make test-shell`, so no image or BIOS/UEFI boot result was produced by that run.
- The scheduled Linux sync workflow `#47518553785` independently failed at the old `git rev-parse :linux` index lookup. PR #80 contains the focused index-tree correction and has two reported passing focused runs, but remains a draft pending the next real scheduled sync.

### Changes on `ci/x86-64-baseline-gate-20261205`
- Updated `scripts/test-check-x86-64-baseline.sh` to resolve Bash to an absolute executable path before restricting `PATH`. The missing-objdump case now runs the scanner with only `objdump` absent, rather than failing to locate Bash itself.
- Added an explanatory comment so the test protects the intended behavior and does not regress to testing the wrong command lookup.
- No kernel, bootloader, installer, package, or `/linux` files were changed.

### Validation status
- Reproduced the original test locally and confirmed the failure was caused by `env` being unable to locate Bash in the intentionally empty PATH.
- Ran the corrected fixture sequence with GNU `as` and `objdump`: baseline-only object accepted; VEX `vzeroupper` and POPCNT objects rejected with the offending mnemonic; missing and non-ELF inputs rejected; missing-objdump case reached the scanner and reported the required error. Result: PASS.
- These are local regression-harness checks, not GitHub Actions results. The earlier CI runs remain failed; fresh Actions runs on the updated PR head are required before claiming CI success.

### Next priorities
1. Review fresh PR #81 Actions results. If the gate regression passes but the release-binary scan finds real unsupported instructions, fix the responsible build/runtime artifacts; do not weaken the gate.
2. Keep PR #81 draft until its dedicated, userland, and full image workflows complete successfully.
3. Re-run/observe the scheduled Linux sync after PR #80's index-tree fix; keep it separate from the baseline-gate change.
4. Continue the boot investigation only from fresh full-image artifacts; do not infer BIOS, UEFI, or native AYUI success from shell tests.
