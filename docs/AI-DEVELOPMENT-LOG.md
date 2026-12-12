# AWEOS AI Development Log

## 2026-11-12 — Rootfs regression and ISO-build stack integration

### Repository and stack state inspected
- Repository: `ARARAT33/AWEOS`; default branch: `master`.
- The default branch head remains `0939488f5261b04c9c3af150e5e4dc8888896a9f`; the active work is carried in separate, unmerged pull-request branches.
- PR #52 (`fix/rootfs-script-invocation-20261111`) is open and draft, based on `master`.
- PR #28 (`fix/hybrid-iso-efi-partition-20261103`) is open and draft, based on PR #27 (`fix/transaction-engine-fail-closed-20261101`). PR #27 is also open and draft, based on `master`.
- This run's integration branch is `stack/rootfs-iso-ci-hardening-20261112`, created from PR #28's head. It is intentionally stacked on PR #28 so the known ISO fix is inherited rather than copied or reimplemented.

### Actual CI diagnosis
- PR #52 userland run #42963145758 completed successfully. Its shell/rootfs regression, Cargo metadata, Rust workspace tests, release build, and expected-binary checks passed.
- PR #52 full image run #42963145650 failed in job #130334163189 during `make image`, after the Rust build, rootfs creation, rootfs validation, and initramfs creation had succeeded.
- The actual failing output was:
  - `libisofs: FAILURE : Cannot open data file for appended partition`
  - `xorriso : FAILURE : Failed to prepare session write run`
  - `make: *** [Makefile:75: iso] Error 32`
- The same failure was independently present in image run #42962547574.
- Inspection of PR #52's `scripts/build-iso.sh` found `-efi-boot-part -efi-boot-image`. The single-dash token is interpreted as a path argument, not the xorrisofs special EFI image token.
- This exact issue is already corrected in PR #28: its ISO builder uses `-efi-boot-part --efi-boot-image`, builds in a unique temporary workspace, and publishes the ISO only after xorriso and Limine BIOS installation succeed. Its mock regression test checks both the option pair and failure-safe publication. This run reuses that existing fix by stacking on PR #28; it does not duplicate the ISO implementation.

### Changes made on this branch
- `scripts/build-rootfs.sh`: invoke the optional GNOME rootfs builder through Bash. The script is stored without an executable Git mode, so direct execution would fail when `AWEOS_DESKTOP=gnome`.
- `scripts/test-rootfs-layout-validator.sh`: add a fixture-based regression that invokes the real `make validate-rootfs` target, accepts a valid rootfs layout, and rejects a missing boot-critical configuration file.
- `Makefile`: include the rootfs validator regression in `make test-shell`.
- `.github/workflows/build-aweos-x86_64.yml`: run the full shell/rootfs regression suite before image construction; capture `make image` output; publish the final log tail in the Actions step summary and upload build/QEMU logs on failure.
- No files under `/linux` were changed.

### Validation status
- Existing evidence from PR #52: userland workflow #42963145758 **PASS**.
- Existing evidence from PR #52: full image workflow #42963145650 **FAIL** at xorriso ISO assembly; BIOS/UEFI boot steps were skipped.
- The new stacked branch has just been created and updated. Its own GitHub Actions checks have not yet completed. No test on this exact branch is claimed as PASS.
- No local kernel, ISO, or QEMU build was run in this connector-only environment.

### Remaining issues
1. Run the new branch's shell/rootfs tests and inspect their exact output.
2. Run the full x86_64 image workflow against the combined PR #27 → PR #28 → this branch stack.
3. If ISO assembly succeeds, inspect the next actual failure rather than assuming the build or boot is complete.
4. Require BIOS and UEFI QEMU boot results, serial markers, and artifact validation before any boot-success claim.
5. Keep PRs #27 and #28 unmerged until their parent/stack relationships and final-head checks are reviewed.
6. The AWEOS network platform, device identity, distributed services, production package signing/sandboxing, and broad hardware support remain separate implementation work; do not imply they are complete from the current build checks.

### Next run priorities
1. Review this branch's Userland Validation and full image/boot workflow results.
2. Use the captured `build-make-image.log` artifact/summary to identify the next concrete failure, if any.
3. Fix only the proven failure with a regression test.
4. Re-run the affected checks and preserve the `/linux` read-only invariant.
5. Update this log with exact run IDs, job conclusions, and test evidence.


### CI follow-up — PR #53 first validation
- New stacked PR #53 triggered Userland Validation run #43158921437 and full image/boot run #43158921451.
- Userland run #43158921437: the complete `make test-shell` step **PASS**, repository-boundary validation **PASS**, and Cargo metadata validation **PASS**. Cargo workspace tests were still running at the last poll.
- Full image/boot run #43158921451: runner setup and build-dependency installation **PASS**; the Limine host utility build was in progress. Shell/rootfs tests, image assembly, and BIOS/UEFI QEMU boot remained pending at the last poll.
- These are checks on the new stacked branch. No full image, ISO, BIOS, UEFI, or boot success is claimed until the corresponding steps complete.


### Parent-stack boot blocker discovered during follow-up
- PR #28's full image run #41576689314 completed the image/ISO build successfully and passed the post-build `/linux` integrity check.
- Its BIOS QEMU test then failed with: `FAIL: root filesystem never reached its boot hand-off marker in BIOS mode.`
- The UEFI test and later artifact checks were skipped because the workflow stops after the BIOS failure.
- The prior workflow output exposed no serial lines from the BIOS QEMU run, and that workflow did not upload `build/qemu-bios.log` on failure. The absence of the hand-off marker alone does not prove whether the cause is firmware boot selection, serial-console visibility, kernel startup, or rootfs discovery.
- PR #53 adds failure-path upload of the QEMU serial logs. Use that evidence before changing the boot/initramfs path; do not mask the missing marker or weaken the boot assertion.


### CI completion update
- Userland Validation run #43158921437 completed with overall conclusion **success**. All steps passed, including `make test-shell` (which includes the new valid/invalid rootfs fixture), repository-boundary verification, Cargo metadata, Rust workspace tests, release userland build, and expected-binary checks.
- Full image/boot run #43158921451 had passed its setup, dependency installation, Limine host utility build, initial `/linux` integrity check, Rust workspace tests, and shell/rootfs regression suite. The `Build AWEOS images` step was still running at the last poll; BIOS/UEFI boot and release-artifact validation had not started.



## 2026-11-13 run — Boot-marker mismatch fix and annotation-based diagnostics

### CI results inspected
- PR #53 branch workflow runs on the final head all failed: run #576 (10m 32s), #577 (16m 11s), #578 (15m 9s), #579 (16m 29s), all exit code 2, no artifacts visible on the public run page.
- Actions logs and artifacts require an authenticated session and the REST API is rate-limited from this environment, so the failing step could not be read directly for runs #577-#579.
- Parent-stack evidence remains: PR #28's image run #41576689314 built the ISO successfully, then failed the BIOS QEMU test at the boot hand-off marker.

### Root cause found by source inspection
- `scripts/build-rootfs.sh` emits `AWEOS BOOT SUCCESS: mode=aweui` for the AYUI session (limine.conf passes `aweos.mode=aweui`), but `scripts/run-qemu-tests.sh` only accepted `mode=ayui`, `mode=gnome`, or the compositor marker. Once the hand-off marker appears, the boot test would fail on the session check even for a successful AYUI boot.

### Changes made
- `scripts/run-qemu-tests.sh`: accept `mode=aweui` and the legacy `mode=gui` default as the AYUI desktop session; emit the last serial-log lines as GitHub `::error::` annotations on every boot-test failure path so the concrete failure is readable on the public run page without sign-in.
- `.github/workflows/build-aweos-x86_64.yml`: the make-image failure diagnostics step now also emits the matching error lines from `build-make-image.log` as run-page `::error::` annotations.
- No production runtime code was changed; no files under `/linux` were touched.

### Validation status
- `bash -n` syntax checks were not run locally in this connector-only environment; the changes are validated by CI. No boot success is claimed.

### Next run priorities
1. Read the `::error::` annotations on the next PR #53 image run page to identify the exact failing command inside `make image` or `make test-qemu`.
2. Fix only the proven failure; keep the boot assertions strict.
3. Keep PRs #27, #28, #51, #52, #43-#50 unmerged until their own gates pass; the integration path remains #27 -> #28 -> #53.


## 2026-11-14 run — QEMU runner permission failure fixed

### Latest PR #53 CI evidence inspected
- PR #53 head before this fix: `facbf0e18cbd626656208f2b80a730dd96d09350`.
- Userland Validation run #43442358277 completed with conclusion **success**.
- Full image and boot run #43442358400 completed with conclusion **failure**. The job steps show that setup, Limine host utility build, `/linux` pre-check, Rust workspace tests, shell/rootfs regressions, image build, and post-build `/linux` check all passed.
- The `Build AWEOS images` step completed successfully. The ISO was assembled and Limine BIOS stages were installed successfully. The image target then completed; the post-build `/linux` integrity check passed.
- The next step, `Boot-test BIOS and UEFI ISO`, failed before QEMU started:
  `/bin/bash: line 1: ./scripts/run-qemu-tests.sh: Permission denied`
  `make: *** [Makefile:103: test-qemu] Error 126`
- Therefore neither BIOS nor UEFI boot was actually tested in this run. This is a script invocation/mode failure, not evidence of a kernel boot failure.

### Root cause
- `scripts/run-qemu-tests.sh` is tracked in Git with mode `100644` (not executable).
- The Makefile's `test-qemu` target attempted to execute it directly as `./scripts/run-qemu-tests.sh`.
- This is the same class of failure previously found in the optional GNOME rootfs builder and validator scripts: a non-executable shell script must be invoked through Bash.

### Changes made on the PR #53 branch
- `Makefile`: changed the QEMU test recipe to `bash ./scripts/run-qemu-tests.sh $(BUILD_DIR)` and documented why explicit Bash invocation is required.
- `Makefile`: added `scripts/test-qemu-runner-invocation.sh` to `make test-shell`.
- `scripts/test-qemu-runner-invocation.sh` (new): checks that the QEMU runner is tracked as mode `100644` and that the Makefile invokes it through Bash. This prevents the same permission regression from silently returning.
- No production kernel, initramfs, installer, partitioning, updater, or disk-write behavior was changed. No files under `/linux` were modified.

### Commits
- `e7d7a61a8b42b970499773255cf40aeaf8ef8fff` — invoke QEMU boot runner through Bash.
- `ed8006be5e700a3f5971b11f103d3e06617d1237` — add regression guard for the invocation.

### Validation status
- PR #53 Userland Validation run #43442358277: **PASS** on the pre-fix head.
- PR #53 full image/boot run #43442358400: image build and post-build `/linux` check **PASS**; boot-test step **FAIL** before QEMU launch due to the permission error above.
- The new fix has been committed to the same PR branch. Its fresh CI checks have not yet completed, so the new regression test and BIOS/UEFI boot results are **pending**.
- No local kernel, ISO, or QEMU build was run in this connector-only environment.

### Remaining issues
1. Confirm the new invocation regression passes in `make test-shell`.
2. Confirm the QEMU runner launches after the permission fix.
3. Inspect BIOS serial output and determine whether the expected boot marker and AYUI compositor are reached.
4. Run UEFI boot separately; do not infer it from BIOS.
5. Verify release artifacts and checksums only after the boot matrix passes.

### Next run priorities
1. Review fresh PR #53 Userland Validation and full image/boot runs on the updated head.
2. If BIOS fails after QEMU launches, use the serial log and error annotations to diagnose the actual boot path.
3. Run and record UEFI independently.
4. Keep PR #53 stacked on PR #28 and do not merge unverified stack components.
5. Continue preserving the `/linux` read-only integrity check.


### Post-fix CI and architecture/security audit — 2026-11-14
- Updated-head Userland Validation run #43558706411 completed with conclusion **success**. The `make test-shell` step passed, including the new `test-qemu-runner-invocation.sh`; its exact output was: `PASS: test-qemu invokes the mode-100644 QEMU runner through Bash.` Cargo metadata, workspace tests, release userland build, and expected-binary checks also passed.
- Updated-head full image/boot run #43558706392 was still **in progress** at the time of this log update. The runner setup, dependency installation, Limine host utility build, and initial `/linux` integrity check had passed. No image, BIOS, UEFI, or release-artifact result is claimed for this run yet.
- The invocation regression was also reproduced locally in an isolated temporary Git repository with the runner tracked as mode `100644`; the test passed.

### Additional concrete audit findings for follow-up
1. **AOSIN is not yet a real package payload system.** `src/aosin/aosin_core.c` ignores `payload_dir`, writes a fixed 1 KiB dummy payload, hardcodes the SHA-256 of an empty input, and its installer only writes package metadata. Inspection checks the magic value but does not validate the payload hash, format version, architecture, or a publisher signature. The C AOSIN sources are not included in the current Cargo workspace or current Makefile build.
2. **The installed legacy `awepkg` helper is unsafe for untrusted packages.** `scripts/build-rootfs.sh` copies `scripts/awepkg.sh` into the root filesystem as `/usr/bin/awepkg`. Its `install` path extracts an unsigned tar archive, then copies the extracted `root/` tree into `/` while suppressing copy errors. It has no signature/trust-anchor verification or safe archive-path validation. Treat package installation as a critical security blocker; do not represent this as a production-safe package manager.
3. **AYUI IPC requires a security redesign before production.** `AWEUI/src/state.rs` places the socket at `/tmp/aweui-ipc.sock`; `IpcServer::new` unconditionally removes the existing path; the server does not set a restrictive socket mode or authenticate peer credentials. The request API includes `LaunchCommand` and `PowerAction`. The current rootfs init launches `/usr/bin/aweui` directly from PID 1, so the compositor currently runs as root. Together these conditions create a local privilege-escalation risk if the socket is reachable by another local user.
4. **The active AYUI implementation is narrower than the README implies.** `AWEUI/src/wayland.rs` initializes Smithay's Winit backend; its event loop handles keyboard events and maps absolute pointer motion to focus on the first toplevel, but does not implement normal pointer-seat motion/button handling. The separate C framebuffer desktop under `src/gui` is not built by the current Makefile. The README describes that C desktop and C core/AOSIN stack as part of the active product, while the current Makefile primarily builds the Rust workspace, Linux kernel, rootfs, initramfs, ISO, and disk image.
5. **Documentation/build contract drift exists.** The README states that `make test` runs QEMU BIOS/UEFI checks, but the current Makefile's `test` target runs read-only, shell, and Rust tests only; QEMU is a separate `test-qemu` target. The README's stated default rootfs size also differs from the 512 MiB default in `scripts/build-rootfs.sh`.

### Next priorities after the current boot run
1. Complete the QEMU runner launch and inspect actual BIOS serial output; then verify UEFI separately. Keep boot assertions strict.
2. Harden AYUI IPC: place the socket in a private runtime directory, use safe socket ownership/type checks, set restrictive permissions, authenticate peers, and remove or gate privileged commands until authorization exists. Run the desktop as an unprivileged session user.
3. Disable unsafe unsigned `awepkg install` behavior until a real signed package format and trust-anchor management are implemented; add archive traversal and failure-atomicity tests.
4. Replace the dummy AOSIN payload with a versioned, bounded package format that verifies payload hashes and cryptographic signatures before installation; integrate its build and tests explicitly.
5. Reconcile the README with the actual build graph, or deliberately integrate the C desktop/core after reviewing duplicate Rust/C implementations.
6. Continue the network platform and hardware support only after the boot, privilege boundary, and package trust foundations are verified.


## 2026-11-14 follow-up — truthful AYUI and UEFI boot assertions

### Why the boot assertion was tightened
- Source inspection found that the prior QEMU runner treated `AWEOS BOOT SUCCESS: mode=...` as desktop success. The marker was printed by rootfs init before `exec /usr/bin/aweui`, so it proved only that init reached the hand-off, not that AYUI started.
- The initramfs fallback also printed a generic `AWEOS BOOT SUCCESS` while dropping into a recovery shell. The QEMU runner did not accept that exact generic marker, but the wording was misleading and could confuse manual diagnosis.
- The active Rust AYUI backend uses Smithay's Winit backend. A compositor readiness marker is now emitted only after the backend successfully submits its first frame. This is a compositor milestone, not proof that the full desktop shell, pointer handling, or multi-monitor features are complete.

### Changes made on PR #53
- `AWEUI/src/wayland.rs`: emit `AWEOS COMPOSITOR READY: session=ayui backend=winit first-frame=1` only after the first successful frame submission.
- `AWEUI/src/main.rs`: replace the premature boot-success claim with a userland-starting message; remove the premature “services online” claim.
- `scripts/build-rootfs.sh`: emit `AWEOS ROOTFS READY: mode=...` for the init hand-off, clearly distinct from compositor readiness.
- `scripts/build-initramfs.sh`: label the missing-rootfs fallback as `AWEOS BOOT RECOVERY` and `AWEOS RECOVERY SHELL READY`, not boot success.
- `scripts/build-rootfs-gnome.sh`: rename its pre-GDM marker to `AWEOS GNOME SERVICE STARTED`; it does not claim GNOME desktop readiness.
- `scripts/run-qemu-tests.sh`: require both the rootfs hand-off marker and an AYUI compositor/desktop readiness marker. Rootfs-only boot no longer passes as a desktop boot.
- `scripts/run-qemu-tests.sh`: reject unsupported target modes and fail the run if OVMF firmware is unavailable; UEFI can no longer be silently skipped. Added `AWEOS_OVMF_FIRMWARE` for an explicit firmware path.
- `scripts/test-qemu-boot-readiness.sh` (new): fake-QEMU regression verifies that rootfs-only output fails, compositor first-frame output passes, a valid OVMF path runs the UEFI check, and a missing OVMF path fails closed.
- `Makefile`: include the new boot-readiness regression in `make test-shell`.

### Local validation
- `bash -n` passed for the QEMU runner and its new regression test in an isolated local test harness.
- The fake-QEMU regression passed: `PASS: QEMU boot validation requires compositor readiness and cannot skip UEFI firmware.`
- These are local regression-harness results only. They do not prove a real kernel, BIOS, UEFI, or AYUI boot.

### GitHub Actions status at this update
- The earlier Userland Validation run #43558706411 passed on the pre-readiness-hardening commit and included the QEMU-runner permission regression.
- Latest-code runs for head `dfd2d989e32f21f42ded0cfd0b58f31ea7850556` were queued:
  - Userland Validation #43559417743 (pull_request) and #43559414990 (push).
  - Full image/boot #43559417776 (pull_request) and #43559415041 (push).
- Intermediate runs #43559324684 and #43559324643 were also queued for the previous code head `7c57e0b851c37343b11ddb4720737c56f162c828`.
- Earlier full image run #43558706392 remained in progress on the older head `7f38d449e61050616b186930b2193a68c3b56da0`; it predates the stricter compositor/UEFI assertions and must not be used to claim desktop readiness.

### Important limitations and next priorities
1. The default minimal rootfs has no X11/Wayland display server, while the current AYUI code initializes only Smithay's Winit backend. The stricter QEMU test may therefore expose that AYUI cannot yet start on bare hardware/headless QEMU. If it fails, implement and test a real DRM/KMS/udev backend or explicitly keep the desktop milestone blocked; do not restore the weaker rootfs-only success check.
2. A compositor first frame is not a complete desktop shell. Pointer-seat events, a rendered panel/launcher, application lifecycle, and multi-monitor support remain incomplete.
3. Review and fix the critical package-manager and AYUI IPC issues recorded above before treating the current userspace as production-safe.
4. Reduce duplicate Actions execution: both `push` and `pull_request` currently trigger the same validation workflows for a same-repository PR branch. Consider a concurrency policy or trigger adjustment after this boot run.
5. Keep PR #53 draft and stacked on PR #28; no BIOS, UEFI, release-artifact, or full-desktop success is claimed until the latest-head workflows complete.


### Commit trace for the 2026-11-14 boot-validation follow-up
- `7c458de613` — emit AYUI compositor first-frame marker.
- `82d4595119` — remove premature AYUI boot-success/services-online messages.
- `e0720cf911` — distinguish rootfs readiness from desktop readiness.
- `e88b71aac6` — mark initramfs fallback as recovery.
- `81f07f7032` — relabel the GNOME pre-GDM service marker.
- `e6f7cbf295` — require compositor readiness in the QEMU runner.
- `09b906d660`, `0aeefee8d4`, `7c57e0b851` — add and correct the fake-QEMU readiness regression.
- `e6c31d9458`, `dfd2d989e3` — fail closed for missing UEFI firmware and test both present/missing OVMF cases.
- `8912fad3fb` — record the strict boot-validation design and test status.
- Latest code tested by the queued workflows is `dfd2d989e3`; the current PR head is `8912fad3fb` because the final commit only updates this log.


## 2026-11-15 run — Optical rootfs discovery and boot diagnostics

### Repository and CI state inspected
- Continued from PR #54 integration head 63b06170134b41bd3e6a3a677feeaa9d22c1bbad on stack/rootfs-iso-ci-hardening-20261112; default master remains at 0939488f5261b04c9c3af150e5e4dc8888896a9f.
- PR #54 remains open and draft. Its latest inspected checks were:
  - Full image/boot run #43607134518: kernel build, rootfs validation, initramfs build, ISO assembly, and post-build /linux integrity check passed; BIOS boot failed before the rootfs hand-off marker.
  - Userland run #43607134538: passed.
  - Core archive/preservation run #43607134519: passed.
- The failed BIOS job's QEMU log was empty, so the failure cannot yet be called a confirmed kernel panic or confirmed rootfs mount failure. The previous workflow attempted to upload QEMU logs before QEMU ran, so a later boot failure produced no downloadable serial-log artifact.

### Source-level boot-path finding
- The live ISO stores rootfs.img under /boot/rootfs.img and the initramfs locates it by mounting the optical device and then loop-mounting the ext4 image.
- The kernel configuration enabled SCSI and ISO9660 but did not explicitly enable CONFIG_BLK_DEV_SR. That SCSI CD-ROM driver is required for the optical device path and is not available to the initramfs if it is only built as a module.
- The initramfs also performed a one-shot device scan after a fixed one-second sleep. This could miss asynchronously discovered optical/storage devices.
- These are concrete configuration/discovery gaps consistent with the observed missing rootfs marker; the next QEMU run must verify whether they explain the failure.

### Changes on fix/qemu-optical-rootfs-discovery-20261115
- scripts/config-kernel.sh: reapply AWEOS-required kernel settings even when an existing .config is present; explicitly build CONFIG_CDROM and CONFIG_BLK_DEV_SR into the kernel.
- scripts/verify-kernel-config.sh (new): fail closed unless boot-critical initramfs, ext4, ISO9660, loop, SCSI CD-ROM, SATA/AHCI, and block-device options are built in (=y).
- scripts/test-kernel-config-requirements.sh (new): verifies valid built-in settings pass and missing, module-only, or absent configuration fails.
- Makefile: include the kernel-config regression in make test-shell.
- scripts/build-initramfs.sh: retry direct and optical-media discovery for up to 15 seconds; validate the mounted rootfs has /sbin/init; mount the ISO's rootfs image read-only as an OverlayFS lower layer.
- Bootloader/x86_64/limine-ci.conf (new): enable Limine serial/verbose output, kernel log output, early serial console, and synchronous SCSI discovery for CI diagnostics.
- .github/workflows/build-aweos-x86_64.yml: build the CI image with the diagnostic Limine profile and upload build/QEMU logs after the boot-test step, including when QEMU fails.
- No files under /linux were modified. No installer partitioning, disk-write, updater, or user-data behavior was changed.

### Validation status
- The repository connector was used to inspect and edit the remote branch; this environment did not run a local kernel build or QEMU boot.
- The new shell regression and full CI image/BIOS/UEFI boot matrix are pending GitHub Actions on the new branch.
- No BIOS, UEFI, or full AYUI boot success is claimed.

### Remaining critical issues
1. Confirm that CONFIG_BLK_DEV_SR=y survives the real kernel's olddefconfig and that QEMU discovers /dev/sr0.
2. Inspect the newly retained serial logs if BIOS or UEFI still fails; diagnose the first failing boot stage rather than weakening the marker assertions.
3. Harden AYUI IPC: the current socket is in /tmp, stale paths are unconditionally removed, peer credentials are not authenticated, and privileged command/power actions are exposed.
4. Disable or replace the legacy unsigned awepkg install path: it extracts untrusted tar archives and copies payload files into / without signature verification or safe path validation.
5. Replace the dummy AOSIN payload/empty-input hash with a versioned, bounded, integrity-checked and signed package format before claiming package-manager readiness.
6. Keep PR #54 and its dependent stack draft until fresh BIOS and UEFI boot checks pass.

### Next run priorities
1. Review the new branch's Userland Validation, Core Data Preservation, and full image/boot workflow results.
2. If the kernel-config verifier fails, inspect the actual final .config and Kconfig dependencies; do not weaken the built-in-driver requirement.
3. If rootfs hand-off still fails, inspect the uploaded BIOS serial log and then run UEFI independently.
4. Once boot is reproducible, address AYUI IPC authorization and the unsigned package-installation path with focused tests.


## 2026-11-16 follow-up — Capture QEMU CPU/reset diagnostics for empty BIOS serial output

### Evidence inspected

- Continued from PR #55 head `e0b0d019984cc3322cfd7781aea684c0255928a2`.
- Inspected failed full-image/boot run #43678056202 and downloaded artifact
  #14146879118 (`aweos-build-and-boot-diagnostics.zip`).
- The artifact contains the completed image-build log and
  `build/qemu-bios.log`; the BIOS serial log is exactly **0 bytes**.
- The image build itself completed: kernel build, rootfs layout validation,
  initramfs creation, hybrid ISO assembly, and post-build `/linux`
  read-only verification passed.
- The BIOS QEMU test then failed because the rootfs init hand-off marker was
  absent. The job log shows the QEMU invocation returned without serial
  output; the existing artifact cannot distinguish a boot-selection issue,
  an early CPU reset/triple fault, or a serial-output initialization problem.
  No kernel panic or rootfs mount failure is confirmed from this evidence.

### Implemented on `fix/qemu-serial-debug-diagnostics-20261116`

- `scripts/run-qemu-tests.sh` now asks QEMU to write a separate emulator
  trace using `-d guest_errors,cpu_reset -D build/qemu-{bios,uefi}-debug.log`. The
  flags remain configurable through `AWEOS_QEMU_DEBUG_FLAGS`, so `int` can
  be enabled for a focused diagnostic run without producing interrupt-level
  traces on every normal boot.
  The flags are configurable through `AWEOS_QEMU_DEBUG_FLAGS`.
- On failure, the runner emits tails from both the guest serial output and
  the QEMU emulator trace. The two channels remain separate so host-side
  diagnostics cannot be mistaken for guest boot output.
- `scripts/test-qemu-boot-readiness.sh` now uses a fake QEMU executable to
  verify that BIOS and UEFI runs receive the expected debug arguments and
  create their separate trace files, while retaining the compositor
  first-frame readiness requirement and mandatory OVMF check.
- `.github/workflows/build-aweos-x86_64.yml` includes both debug traces in
  the failure summary and uploads them as workflow artifacts.
- No kernel source, installer, disk, partition, or user-data behavior was
  changed. No files under `/linux` were modified.

### Regression follow-up

- The first Userland Validation attempts on intermediate heads
  `3f5b456bb6` and `7fff4d4e33` failed in the new fake-QEMU readiness test
  before reaching Rust validation. The fake QEMU fixture now requires an
  argument-log path, but the rootfs-only negative case did not set that
  variable.
- Commit `e633b34354` supplies the missing path for that invocation. The
  latest-head Userland and full-image workflows must confirm the regression
  now passes; the earlier failures are retained as evidence and are not
  reported as passes.

### Validation status

- The source edits and workflow wiring are committed to the isolated
  follow-up branch. Fresh shell/C regression and full image/BIOS/UEFI
  workflows are required; no new CI pass is claimed yet.
- This connector-only run did not execute QEMU locally. The next Actions
  artifact must be inspected to determine whether the emulator trace
  records a CPU reset, exception, boot-device failure, or no guest activity.

### Next priorities

1. Inspect the new PR's Userland Validation and full image/boot results.
2. Download the next BIOS diagnostic artifact and inspect
   `qemu-bios-debug.log` alongside the serial log before changing kernel,
   Limine, or initramfs behavior.
3. If BIOS boots far enough to emit serial output, identify the first
   failing stage and verify `/dev/sr0`, ISO9660, loop, and rootfs image
   discovery rather than weakening readiness markers.
4. Run UEFI independently after the BIOS trace is understood; require the
   compositor first-frame marker for desktop readiness.
5. Keep PR #55 and this dependent PR draft/unmerged until the full boot matrix
   passes on the reconciled head.


## 2026-12-04 run 11 follow-up — Repair the Linux-only sync index-tree check

### Scheduled workflow failure inspected
- Scheduled Linux sync run [#47267285760](https://github.com/ARARAT33/AWEOS/actions/runs/47267285760) fetched the official upstream tree and correctly determined that `/linux` needed an update.
- The workflow then ran `git rm -r -- linux` and `git read-tree --prefix=linux/ -u linux-upstream/master`, but failed at `git rev-parse :linux` with `fatal: path 'linux' exists on disk, but not in the index`.
- The failure is in the verification expression, not the upstream fetch or the intended `/linux` boundary: a directory is not a stage-0 index entry, so `:linux` is not a valid index-stage lookup.

### Changes on `fix/linux-sync-index-tree-20261204`
- Replaced the invalid index lookup with `git write-tree`, then resolved the staged subtree as `<index-tree>:linux` and compared it with the fetched upstream tree object.
- Added `scripts/test-linux-sync-index-tree.sh`, which creates isolated local upstream/repository fixtures, mirrors the exact `git rm`/`git read-tree` sequence, verifies the resulting `/linux` subtree hash, and confirms no paths outside `/linux` are staged.
- Added `.github/workflows/validate-linux-sync.yml`, a focused read-only PR workflow that runs the Git-plumbing regression when the sync workflow or its test changes. The regression is kept outside the system image build graph so this CI-only fix does not trigger unrelated kernel/image builds.
- No kernel source files or files under `/linux` were changed; the fix is limited to the workflow's Git index verification and its regression test.

### Validation status
- Local Git-plumbing regression: **PASS**; the staged `/linux` tree hash matched the upstream fixture and the outside-`/linux` staged-path set was empty.
- `bash -n` for the new regression script: **PASS**.
- Focused GitHub Actions regression [#47268847035](https://github.com/ARARAT33/AWEOS/actions/runs/47268847035): **PASS**; the job log confirms the staged `/linux` subtree matched the upstream fixture and no paths outside `/linux` were staged.
- The documentation-only final-head rerun [#47268858704](https://github.com/ARARAT33/AWEOS/actions/runs/47268858704) also completed **PASS**. The next scheduled Linux sync run remains pending; no successful upstream sync or push is claimed.

### Next priorities
1. Inspect PR #80's exact-head Userland Validation result and verify the new Git plumbing test runs in CI.
2. Dispatch or await the next scheduled Linux sync workflow and confirm it completes the subtree verification, outside-`/linux` boundary check, and safe commit/push only when the upstream tree differs.
3. Keep the workflow fix draft/unmerged until the isolated test and actual sync workflow both pass.
## 2026-12-07 run — README build-contract drift fixed with a fail-closed docs regression

### State inspected
- Repository master head: d4d300545558d660abb2127d297d3a00ef017dae (no new master commits since 2026-11-17).
- Active work remains in open draft PRs; the most recent is PR #81 (ci/x86-64-baseline-gate-20261205, head d680abe).
- PR #81 latest-head CI inspected via the public Actions API: dedicated baseline-gate run #47608336293 PASS; Userland Validation run #47608165367 FAIL; full image/boot run #47608165322 FAIL. Job logs were not readable from this connector-only environment, so the failing steps could not be attributed yet.

### Drift found by source inspection (confirmed on master)
- README claimed `make test` runs automated QEMU BIOS/UEFI/AYUI tests; the real `make test` target runs read-only, shell and Rust checks only. QEMU is the separate `make test-qemu` target.
- README claimed a 4 GiB default rootfs with an `AWEOS_ROOTFS_SIZE_MB` override; `scripts/build-rootfs.sh` defaults to 512 MiB and takes the size as its second argument (`IMG_SIZE_MB`). The `AWEOS_ROOTFS_SIZE_MB` variable does not exist anywhere.
- README documented make targets that do not exist in the Makefile: `ayui`, `aosin`, `installer`, `updater`, `wlin`, `wlin-win32`, `test-gui`, `test-ayui`, `qemu-gui`, `qemu-ayui`.

### Changes on docs/build-contract-drift-20261207
- README.md: corrected the rootfs default/override line; rewrote Build System Usage to list only real Makefile targets; documented the separate `make test-qemu`; added an explicit status note that the C desktop/AOSIN/installer/updater/wlin sources are not currently built by the Makefile and the active desktop is the Rust AWEUI/AYUI workspace.
- scripts/test-docs-build-contract.sh (new): fail-closed regression that rejects README references to make targets missing from the Makefile, rejects the claim that `make test` runs QEMU, requires `make test-qemu` to be documented, and requires the README rootfs default to match `IMG_SIZE_MB` in build-rootfs.sh.
- Makefile: wired the regression into `make test-shell`.
- No files under /linux were modified. No force push, branch deletion, or merge.

### Local validation
- The regression passed against corrected fixtures and failed closed in all three negative cases (QEMU claim in `make test` docs, a nonexistent make target, a wrong rootfs default with the phantom AWEOS_ROOTFS_SIZE_MB override).
- Real README, Makefile and build-rootfs.sh from this branch were used as inputs for the content transformations; no local kernel, ISO, or QEMU build was run in this connector-only environment.

### Remaining issues
1. Attribute the PR #81 head failures: read the Userland Validation and image/boot job logs on the Actions run pages, then fix only the proven failure.
2. Keep the PR #77-#81 stack draft/unmerged until their exact-head userland and full image/BIOS/UEFI checks pass.
3. Recorded critical issues remain open: AYUI IPC runs as root with an unauthenticated /tmp socket; AOSIN uses a dummy payload and hardcoded hash; a real AYUI DRM/KMS backend is still required for bare-metal desktop readiness.
4. The network platform, device identity, and distributed services remain unimplemented; do not represent them as existing.

### Next run priorities
1. Inspect PR #81 failing job logs and fix the concrete failure with a regression test.
2. Re-run the affected PR #81 workflows after the fix; keep the baseline gate green.
3. Then continue the stack: DRM/KMS backend and unprivileged AYUI session per the PR #79 remaining-work list.


## 2026-12-08 run — Fix Makefile alias parsing in the documentation contract test

### State and CI inspected
- Default branch remains master at d4d300545558d660abb2127d297d3a00ef017dae; active development continues in draft PRs.
- PR #82 (docs/build-contract-drift-20261207) was the latest open PR. Its push and pull-request runs #47840097077 / #47840274655 (image workflow) and #47840096984 / #47840274706 (userland workflow) all stopped in make test-shell.
- The exact failing assertion was: README documents make targets missing from the Makefile: verify-linux-readonly.
- The preceding Rust workspace test step in the image workflow passed. Image creation and BIOS/UEFI QEMU boot steps were skipped because the shell regression failed first.

### Root cause
- The Makefile intentionally declares two aliases on one rule: verify-linux verify-linux-readonly:.
- The documentation regression searched only for lines beginning with <target>:. It therefore incorrectly treated the valid second alias as missing. This was a test-parser defect, not a missing Makefile target or a kernel/build failure.

### Change on docs/build-contract-drift-20261207
- scripts/test-docs-build-contract.sh now parses every explicit target name on the left-hand side of Makefile rules, including multi-target alias rules; it continues to ignore special dot-targets and pattern rules. Target matching is exact.
- The README and Makefile behavior were not changed. No source under /linux was modified.

### Validation
- A local isolated fixture with the exact multi-target alias rule passed the corrected target parser.
- The fixture's nonexistent-target negative case failed closed as expected.
- The complete repository make test-shell, kernel build, ISO build, and QEMU boot matrix have not yet been rerun on the updated commit. The next GitHub Actions run is the authoritative validation.

### Remaining issues and next priorities
1. Confirm PR #82's new Userland Validation and x86_64 build/boot runs after this correction; do not mark the PR ready or merge it before those checks complete.
2. If the shell suite passes, inspect the subsequent image/BIOS/UEFI results rather than assuming boot success.
3. Continue the existing stacked PR review without changing or deleting unrelated branches. The network platform and distributed services are still not implemented; the Linux tree remains upstream source rather than a custom kernel.


### 2026-12-08 follow-up — Latest CI and architecture reality check

#### PR #82 exact-head validation
- The corrected head is 07f1f23476f68289b615ff9664cc3f85587d6132.
- On that head, Userland Validation run #47985084697 and full image/boot run #47985084589 were still in progress at the time of this log update.
- Both exact-head jobs had passed their shell/C regression step. The userland run had also passed Cargo metadata validation and the Rust workspace tests. Release-binary verification and image/BIOS/UEFI boot validation had not yet completed, so no overall CI pass is claimed.
- Earlier runs on intermediate commits are intentionally retained as failures: #47985058047 failed because the first parser edit escaped shell variables literally; #47985043553 failed on the original alias-parser defect. The final 07f1 head corrects both issues.

#### Previous blockers now attributed from their actual logs
- PR #81's Userland Validation run #47608165367 passed shell/C tests, repository-boundary validation, Cargo metadata, Rust tests, and all release builds, then failed the x86-64 baseline scanner. It reported TZCNT and VEX/AVX-family instructions in the Rust release binaries. The scanner currently does not distinguish safe CPUID-guarded runtime-dispatch code from unguarded instructions; inspect symbols and feature guards before changing the gate or compiler flags.
- PR #81's image/boot run #47608165322 successfully built the kernel, rootfs, initramfs, ISO and disk image and passed the /linux integrity checks. BIOS QEMU then failed before the rootfs init hand-off marker. Its serial log was empty; the downloaded emulator trace contained two CPU-reset snapshots followed by a triple fault, but no faulting RIP or instruction. UEFI was not reached because the BIOS test stops the runner. This is not evidence that kernel or desktop boot succeeded.
- The scheduled Linux sync run #47834663295 failed after replacing /linux because the workflow used git rev-parse :linux, which cannot resolve a directory as a stage-0 index entry. PR #80 already contains the correct staged-tree approach (git write-tree, then resolve the linux subtree from the resulting tree object) and a focused Git-plumbing regression. Keep that existing fix in its PR stack; do not duplicate it or claim the scheduled sync has succeeded until a later scheduled run completes.

#### Current architecture status confirmed from source
- The default branch still builds an upstream Linux kernel out-of-tree and explicitly treats /linux as read-only. AWEOS is currently a Linux-based OS build, not an independently implemented kernel.
- The Rust AWEUI compositor uses Smithay's Winit backend. The inspected path does not yet provide a DRM/KMS backend for a direct bare-metal display session; the Winit compositor first-frame marker is not proof of a complete desktop shell.
- The minimal init creates the aweos UID 1000 account but sets DEFAULT_USER=root, creates /run/user/0, and directly execs /usr/bin/aweui from PID 1. Therefore the current AYUI session runs as root. PR #58 hardens the private IPC socket and removes raw command/power requests, but its own description correctly says that a least-privilege session split is still outstanding. Its prior userland check passed (#44237900509), while its full image/boot check failed (#44237900437).
- The C AOSIN, installer, updater, WLIN and legacy C GUI sources under src/ are not part of the current Makefile build graph. The active build graph is the Rust AWEUI workspace. The AOSIN v2/CLI work and the device-identity core are in separate unmerged PRs (#64-#66); there is not yet a complete Network Manager, secure peer-to-peer transport, service discovery or distributed execution platform in master.

#### Next priorities
1. Finish and inspect the exact-head PR #82 Userland and image/boot runs. Keep PR #82 draft if any required check fails or remains incomplete.
2. Diagnose the PR #81 baseline findings at symbol/function level, preserving rejection of unguarded non-baseline instructions.
3. Capture a bounded BIOS interrupt/instruction trace that includes the first faulting vector and RIP before changing the boot path; retain strict rootfs and compositor readiness gates.
4. Validate PR #80's staged-tree fix with a real scheduled sync run, while preserving the hard /linux-only boundary.
5. Implement a real unprivileged AYUI session before enabling privileged IPC capabilities; then continue the DRM/KMS backend and only afterwards expand the network platform.


### CI status update after the architecture audit
- Userland Validation run #47985084697 has now completed successfully on code commit 07f1f23476f68289b615ff9664cc3f85587d6132, including the shell/C regression suite, repository-boundary check, Cargo metadata, Rust workspace tests, release build and expected-binary check.
- Full image/boot run #47985084589 was still in progress at this update, currently building AWEOS images. No kernel/ISO/BIOS/UEFI success is claimed.
- The subsequent PR-head commit 653fadc9c8b7191507c955d1e39bb7a1518144eb changes only this development log; compare confirms no source or build-script changes after the tested code commit.


## 2026-12-08 run 2 — Safe branch integration into master

### Work done
- Reviewed the open PR stack (#73-#82), the latest development log and GitHub Actions results before changing anything.
- Confirmed from the Actions history that master's own "AWEOS x86_64 Build, Image and Boot Tests" workflow has been failing since 2026-11-17 (the known BIOS boot failure), so the same red result on docs-only PR #82 is inherited, not caused by its changes.
- Merged PR #80 (fix(ci): verify Linux sync subtree from the index tree) into master after its focused Validate AWEOS Linux Sync Workflow runs and Git-plumbing regression all passed. The scheduled Linux sync run itself remains the pending final confirmation.
- PR #82 could not merge cleanly because both it and PR #80 modified docs/AI-DEVELOPMENT-LOG.md. Rebuilt the branch content as a fresh branch off the updated master with both log histories preserved, rather than deleting or force-pushing anything.

### Changed files
- docs/AI-DEVELOPMENT-LOG.md (merged log histories, this entry appended)
- README.md, Makefile, scripts/test-docs-build-contract.sh (carried over from PR #82 without changes)

### Validation
- No kernel, ISO or QEMU behavior changed; no files under /linux touched.
- PR #82's latest exact-head Userland Validation run #916 passed before this re-branch; the new PR's CI must confirm the reconciled head.

### Remaining issues / next priorities
1. Diagnose the PR #81 baseline-scanner findings at symbol level (TZCNT and VEX/AVX from runtime dispatch) before weakening the gate.
2. Capture a bounded BIOS interrupt trace with the first faulting RIP before changing the boot path.
3. Reconcile PR #58's PID 1 recovery supervisor work with the current stack; then implement a real unprivileged AYUI session and a DRM/KMS backend.
4. Network platform (device identity, discovery, secure transport, distributed services) is still unimplemented in master.


## 2026-12-09 run 11 — Remove download-receipt contamination from build inputs

### Repository state and prior work inspected
- Default branch: `master`, head `6dcf2b315804128d9c2c4e07abaf974e2819822b`.
- The newest commit is the scheduled Linux upstream sync. Its workflow run #48083996526 completed successfully; the sync job's checks passed, including the strict outside-`/linux` boundary check.
- The previous documentation/build-contract work landed through PR #83. The latest scheduled safe-integration workflow run #48215509673 completed successfully.
- The open PR stack still includes #81 (x86-64 baseline gate), #79/#78 (rootfs/runner work), and other older draft branches. They were not rewritten or deleted.

### Exact CI failure attributed
- Master image workflow run #48077115630 failed at `make test-shell`, before image creation or QEMU boot.
- Master Userland Validation run #48077115560 failed at the same shell regression step.
- The merged PR #83 diff confirms the same download-receipt text was accidentally committed at the start of `scripts/test-docs-build-contract.sh` (one line), `README.md` (two lines), and `Makefile` (two lines). These are transport/status strings, not source code.
- Because `make test-shell` stops during the shell syntax/regression phase, the image build, BIOS test, and UEFI test were skipped. This run provides no new kernel/ISO/boot result.

### Changes on `fix/remove-fetch-metadata-prefix-20261209`
- Removed the five accidental receipt lines from `README.md`, `Makefile`, and `scripts/test-docs-build-contract.sh`; the intended documentation and regression code are preserved.
- Added a fail-fast receipt scan to `make test-shell` so contaminated README, development-log, or shell-script inputs produce an explicit diagnostic before the shell syntax loop.
- Added a matching check to `test-docs-build-contract.sh` for README, Makefile, and the development log.
- No files under `/linux` were changed. No existing branch, commit, or pull request was deleted or force-updated.

### Validation status
- Source-level cause is confirmed by the public Actions job logs and the PR #83 commit diff.
- The fix is committed only to a new branch from the current master head. This connector environment did not run the full shell suite, kernel build, ISO build, or QEMU matrix locally.
- Exact-head GitHub Actions checks are pending. No test pass or boot success is claimed for this branch.

### Remaining issues
1. Confirm both `make test-shell` and the Userland Validation workflow pass on the new branch.
2. If the shell suite passes, inspect the full x86_64 image workflow and its BIOS/UEFI results separately.
3. Continue to keep the x86-64 baseline gate strict; investigate runtime-dispatch findings at symbol/function level rather than weakening the scanner.
4. The current AYUI Winit backend is not yet a DRM/KMS bare-metal compositor; least-privilege desktop-session separation remains outstanding.
5. AOSIN/package trust, secure device-to-device transport, discovery, and distributed execution are not complete production capabilities.

### Next run priorities
1. Review exact-head checks for this branch and capture the next concrete failure, if any.
2. Keep the pull request draft until userland and full image/boot checks have been evaluated.
3. Continue the architecture work only after the build/test baseline is stable; preserve the strict `/linux` read-only invariant.

## 2026-12-09 run 2 — QEMU first-fault diagnostics on top of the receipt fix

### Prior-run state inspected
- PR #84 (fix(ci): remove download receipt contamination from build inputs) is open, head `6cb31b70b4fbe36e7eb80e3062e5ad73e197763e`, based on master `6dcf2b315804128d9c2c4e07abaf974e2819822b`.
- Exact-head CI for PR #84: the `userland` check passed (run 48227248381); the `build-and-boot-test` check failed (run 48227248393) with the long-standing BIOS triple fault, before any UEFI result. No new kernel/ISO regression was introduced by PR #84.

### Work done
- The BIOS boot failure diagnostics only annotated the last 8 debug-log lines, which for a triple fault are a register dump (XMM/FPR rows), hiding the first faulting vector and RIP.
- Extended `scripts/run-qemu-tests.sh`:
  - Default QEMU debug flags now include `int` (`int,guest_errors,cpu_reset`) so interrupt/exception records with the faulting vector and `pc=` RIP are captured.
  - Added `annotate_first_fault`, which annotates the first exception records (`v=`) and the first `CPU Reset ... EIP=` record on every failure path, before the register-dump tail; a reset-only trace produces an explicit no-records diagnostic instead of silence.
- Added `scripts/test-qemu-fault-diagnostics.sh`, a fail-closed regression that verifies the default flags, the annotator on all failure paths, and correct extraction of the first faulting vector/RIP and reset EIP from a fixture debug log; wired into `make test-shell`.
- No files under `/linux` were touched. No branches, commits, or pull requests were deleted or force-pushed.

### Changed files
- scripts/run-qemu-tests.sh
- scripts/test-qemu-fault-diagnostics.sh (new)
- Makefile (test-shell wiring)
- docs/AI-DEVELOPMENT-LOG.md (this entry)

### Validation status
- This connector environment cannot run QEMU, kernel builds, or ISO builds locally; the regression was verified by the new fixture-based shell test, which must pass in CI via `make test-shell`.
- Exact-head GitHub Actions checks for the new branch are pending. No test pass or boot success is claimed.

### Remaining issues
1. The BIOS triple fault itself remains unresolved; the new first-fault annotations must be read from the next boot-test run to attribute the faulting vector and RIP.
2. The x86-64 baseline gate (PR #81) and rootfs/runner work (PRs #78/#79) remain open.
3. AYUI DRM/KMS bare-metal backend, least-privilege desktop sessions, AOSIN package trust, and the network platform (discovery, secure transport, distributed execution) remain unimplemented in master.

### Next run priorities
1. Read the first-fault annotations from the next BIOS boot-test run and attribute the triple fault to its exact vector and RIP.
2. Evaluate PR #84's merge once its checks are re-run with this stack.
3. Keep the strict /linux read-only invariant and the x86-64 baseline gate strict.


## 2026-12-10 run 11 follow-up — Repair the stacked QEMU diagnostics branch CI regression

### Exact-head CI inspection
- PR #84's exact head `6cb31b70b4fbe36e7eb80e3062e5ad73e197763e` passed Userland Validation (run #48227248381). Its image workflow built the images successfully, then failed in the BIOS/UEFI boot-test step (run #48227248393); UEFI was not established as successful.
- PR #85's exact head `46cf13010a8850587d200d1b87a55cdd9628ec36` failed both Userland Validation (run #48326978421) and the image workflow (run #48326978354) at the shared `make test-shell` step. The image workflow therefore skipped image creation and QEMU boot.
- The PR #85 patch removed the `if grep ...; then \\` line from the receipt guard but left its diagnostic body and closing `fi`. This made the Makefile recipe syntactically invalid and blocked every later regression test. This is a branch-introduced test-harness defect, not evidence about the QEMU fault or kernel.

### Corrective change on `fix/qemu-first-fault-diagnostics-20261209`
- Restored the complete fail-closed receipt scan in `Makefile:test-shell`, retaining the new `test-qemu-fault-diagnostics.sh` invocation.
- Restored the Makefile's descriptive header, which was unintentionally removed by the PR #85 patch.
- The change is an ordinary commit on the existing PR branch; no force update, branch deletion, merge, or `/linux` modification was performed.

### Validation status
- Source-level diagnosis is confirmed by comparing PR #84 and PR #85 Makefile contents and the failed Actions job step sequence.
- No local full build or QEMU execution was available in this connector-only run. The corrective commit must be validated by the newly triggered exact-head Userland Validation and image/boot workflows. No CI pass or boot success is claimed yet.
- The new QEMU first-fault regression and annotations have not yet been exercised by a successful CI shell suite or a new BIOS trace.

### Remaining issues
1. Inspect the corrective commit's exact-head Userland Validation and image/boot runs; confirm `make test-shell` passes before interpreting later steps.
2. If image creation succeeds, read the first-fault annotations from the BIOS trace and attribute the failure to the actual vector and RIP; do not infer a fault location from fixture-only tests.
3. Keep PR #84/#85 draft and unmerged until the full validation path is evaluated.
4. Preserve the strict `/linux` read-only boundary and x86-64 baseline checks. AYUI DRM/KMS, least-privilege session separation, production package trust, and the network platform remain separate unfinished work.

### Next run priorities
1. Review the exact-head CI results for the corrective Makefile commit.
2. If the QEMU diagnostics regression passes, use the real BIOS trace to identify the first faulting vector/RIP and design a narrowly scoped fix with a regression test.
3. Only after the boot baseline is stable, resume AYUI least-privilege session and DRM/KMS work.


### CI regression prevention — Keep the boot-readiness fixture aligned with interrupt tracing
- A second exact compatibility check was found before the first corrected CI run completed: `scripts/test-qemu-boot-readiness.sh` still asserted the old default flags `guest_errors,cpu_reset` in both the QEMU argument list and fake trace. PR #85 intentionally changes the default to `int,guest_errors,cpu_reset`.
- Updated both assertions to require the new interrupt-tracing flag while retaining the existing compositor-readiness and mandatory-UEFI checks.
- This is a test-fixture alignment change only; it does not weaken boot readiness or alter runtime behavior.
- The new commit triggers another exact-head validation run. The preceding run may still report the stale fixture failure because it is pinned to its original commit; the newest head is authoritative.


### Diagnostic correctness follow-up — distinguish CPU exceptions from hardware IRQs
- A review of QEMU's x86 `-d int` format found that a plain first-`v=` search is not sufficient: the stream contains ordinary hardware interrupts as well as exceptions, and the `i=` field identifies software `INT` instructions rather than marking all exceptions. QEMU emits a separate `check_exception old: ... new ...` record for exception processing. References: [QEMU x86 exception helper](https://android.googlesource.com/platform/external/qemu/+/refs/heads/emu-master-dev/target/i386/excp_helper.c) and [QEMU x86 interrupt trace formatting](https://android.googlesource.com/platform/external/qemu/+/38f88f56cc69335359d77fc866c8c4fe50216bad/target/i386/op_helper.c).
- Updated `annotate_first_fault` to pair each `check_exception` record with its following `v=` register record. Hardware IRQ records that precede the first CPU exception are now ignored, preventing a timer/device interrupt from being mislabeled as the boot fault.
- Expanded `test-qemu-fault-diagnostics.sh` with a realistic fixture where a hardware IRQ appears before a general-protection exception and a subsequent double fault; the regression requires the first reported exception to be vector `0x0d` at RIP `0xffffffff81001234`, preserves the later exception, and checks reset-only/no-exception handling.
- Local isolated validation: the fixture regression passed; `bash -n` passed for the isolated regression script and the copied annotator function; executing the annotator emitted the expected exception vectors/RIP and reset EIP. The repository-wide `make test-shell`, kernel/image build, and QEMU boot matrix have not been run locally.
- Latest exact-head GitHub Actions runs for commit `501425e7adbb40a4933f5fe380e3371a0884f41e`: Userland Validation run #48476131542 and image/boot run #48476131460 were in progress when this entry was prepared. Older intermediate-head failures are not evidence about this final code head.

### Remaining diagnostic boundary
- The PR #84 BIOS artifact had an empty serial log and a QEMU debug file containing only reset snapshots at `EIP=0000fff0` followed by `Triple fault`; it had no exception records because that run did not enable `int` tracing. This is the firmware reset vector, not an identified faulting instruction.
- The new PR #85 trace is needed to capture the actual first exception and RIP. Do not change the boot path based on the reset-vector snapshots alone.


### CI progress update — final code head `501425e7adbb40a4933f5fe380e3371a0884f41e`
- Userland Validation run #48476131542: `make test-shell` **PASS**, repository-boundary verification **PASS**, and Cargo metadata validation **PASS**. Rust workspace tests were still running at the last poll; release build and expected-binary verification remain pending.
- The duplicate push-triggered Userland Validation run #48476138815 reached the same state: shell/C regressions, `/linux` boundary, and Cargo metadata all **PASS**; Rust tests still running.
- Full image/boot run #48476131460 completed dependency installation and was building the Limine host utility. Kernel/image construction, QEMU BIOS/UEFI, and release-artifact validation had not yet run.
- These are checks on code commit `501425e`. The later branch head `9cc06ab` only appends this development-log update and does not change code.
- The intermediate run #48475792392 failed at `make test-shell` before this final fixture alignment. Do not use that older failure as the status of the current code head.


### CI progress update — Rust workspace tests passed
- Userland Validation run #48476131542 on code commit `501425e`: shell/C regression suite **PASS**; repository-boundary check **PASS**; Cargo metadata validation **PASS**; Rust workspace tests **PASS**. The release build of all Rust userland binaries was still running; expected-binary verification had not started.
- Full image/boot run #48476131460: dependency installation, Limine host utility build, and the strict `/linux` pre-build integrity check **PASS**; Rust workspace tests were still running. Image creation and BIOS/UEFI boot tests had not started.
- No complete Userland Validation or image/boot workflow pass is claimed until the remaining steps finish.


## 2026-12-11 run 12 — Capture bounded instruction disassembly at the first BIOS exception

### Repository and CI state inspected
- Current default branch at the start of this run: `master`, commit `633d7f52ce57c9a9a0f686272e912727871bf6d3`.
- PR #85 (QEMU first-fault annotations) and PR #87 (the self-contained Armenian project dashboard) are merged. PR #86 remains an open documentation-only PR; PR #81 remains an older draft x86-64 ISA gate.
- The latest Safe branch integration run, #48680727546, completed successfully on the current master commit.
- The latest full image workflow, #48635436916, ran on merge commit `24ef230d950da75e328b8e2e213e5e27b7182d30`. Its image build and all pre-boot checks passed; the BIOS boot test failed. The matching Userland Validation run #48635437406 passed.

### First-fault evidence recovered from the actual Actions artifact
- Downloaded and inspected artifact `aweos-build-and-boot-diagnostics` (artifact ID `16453265647`).
- QEMU BIOS reached long mode and then raised `#UD` (vector `0x06`) at guest linear PC/RIP `0x0000000003cf5ec7`.
- Exception delivery then raised `#GP` (vector `0x0d`) with error code `0x0032` at the same PC, followed by `#DF` (vector `0x08`) and a triple fault.
- At the first exception, QEMU reported IDT base `0x3d01050`, IDT limit `0x1ff`, GDT base `0x3d01010`, and GDT limit `0x2f`. Error code `0x32` is consistent with a protection fault while dispatching IDT vector 6; it does not yet identify whether the gate descriptor, selector, or handler target is malformed.
- A hardware timer interrupt (`Servicing hardware INT=0x08`) immediately precedes the exception trace. It is not the first fault and is correctly excluded by the exception-pair parser.
- The workflow stops after the BIOS failure, so UEFI was not attempted in this run. The rootfs hand-off marker was not reached; no desktop readiness is claimed.

### Changes on `fix/qemu-fault-disassembly-20261211`
- Added `scripts/qemu-fault-window.sh`: extracts the first CPU exception PC only from a `check_exception`/`v=` pair and computes a bounded, overflow-safe address window using Python's standard library. IRQ-only, malformed, missing, and invalid-window inputs fail closed.
- Updated `scripts/run-qemu-tests.sh`: after a boot failure with a trustworthy exception PC, reruns the same QEMU command with `-d in_asm` and `-dfilter` limited to the fault window. The targeted disassembly and its serial output are saved separately; diagnostic failure does not hide or replace the original boot failure.
- Expanded `scripts/test-qemu-fault-diagnostics.sh` to require the targeted trace on each QEMU failure path.
- Added `scripts/test-qemu-fault-window.sh` with low-address, high-canonical-address, IRQ-only, missing-file, malformed-PC, and zero-window fixtures.
- Wired the new regression into `make test-shell` and added the disassembly outputs to the GitHub Actions summary/artifact.

### Changed files
- `scripts/qemu-fault-window.sh` (new)
- `scripts/test-qemu-fault-window.sh` (new)
- `scripts/run-qemu-tests.sh`
- `scripts/test-qemu-fault-diagnostics.sh`
- `Makefile`
- `.github/workflows/build-aweos-x86_64.yml`
- `docs/AI-DEVELOPMENT-LOG.md`

### Validation and limitations
- The new helper is designed to run under the existing Ubuntu GitHub Actions environment; local fixture tests and Bash syntax checks are required before treating this change as validated.
- No kernel source under `/linux` is changed. No boot configuration, kernel flags, storage, partition, or user-data behavior is modified.
- No local kernel/ISO/QEMU build is claimed. Exact-head GitHub Actions must validate the helper and capture the targeted instruction block.

### Remaining issues
1. The BIOS `#UD` at `0x3cf5ec7` remains unresolved; the exact instruction bytes/mnemonic are not yet available.
2. The `#GP` error code points toward exception-gate delivery for vector 6, but the IDT contents and handler address have not been decoded.
3. UEFI boot remains untested in the failing workflow because BIOS failure aborts the sequential matrix.
4. AYUI's current Winit-based compositor, root-privileged init session, production AOSIN trust, and secure distributed network platform remain incomplete production capabilities.

### Next run priorities
1. Inspect the new exact-head BIOS disassembly artifact and identify the instruction at `0x3cf5ec7`.
2. Determine whether the faulting code belongs to the Limine hand-off, Linux decompressor, or early kernel, then map it to source/symbols before making a boot-path change.
3. Decode the IDT vector-6 gate and handler target from the captured QEMU state if the disassembly alone does not identify the fault.
4. Separate BIOS and UEFI boot checks so a BIOS failure does not suppress UEFI evidence, without weakening either readiness gate.


## 2026-12-11 run 2 — Fail-closed python3 dependency guard for the fault-window helper

### Work inspected
- Reviewed PR #88 head `d0d6588e44d332398c6dac91e068de33c1c338b3`, the open documentation PR #86, and the older drafts #81 and #79 before changing anything.
- Locally re-ran the PR #88 extraction fixtures in an isolated shell sandbox: the first CPU exception (`v=0d` at `pc=ffffffff81001234`) is surfaced from a `check_exception`/`v=` pair, a preceding hardware timer IRQ is excluded, the later `v=08` record is preserved, and the first `CPU Reset ... EIP=` record is extracted. The annotator/disassembler call counts on every failure path match the regression's expectations.
- Real defect found: `scripts/qemu-fault-window.sh` invoked `python3` with no availability check. On a host without python3 the helper exits with an opaque code 127 in the middle of a boot diagnosis, and `capture_fault_disassembly` treats any nonzero exit as "no trustworthy first-exception PC", silently skipping the targeted trace. The helper's own dependency was therefore not fail-closed.

### Changes on `fix/qemu-fault-window-python3-guard-20261211` (stacked on PR #88)
- `scripts/qemu-fault-window.sh`: an explicit `command -v python3` check now fails closed with the clear diagnostic "python3 is required for the bounded fault-window computation" before the heredoc runs.
- `scripts/test-qemu-fault-window.sh`: new missing-python3 regression. PATH is restricted to a stub directory containing only the helper's other tools (awk, sed, head); the helper must exit nonzero AND emit the explicit python3 diagnostic, and must not emit a window. This turns the silent dependency into a tested, fail-closed contract.
- `docs/AI-DEVELOPMENT-LOG.md`: this entry. No other files changed.

### Validation and limitations
- Local isolated sandbox verification: first-exception extraction, IRQ exclusion, reset-EIP extraction, annotator/disassembler call counts, and the python3-less fail-closed behavior all PASS. This sandbox genuinely has no python3, and the unguarded helper exited nonzero without a useful message, which is exactly the failure mode the guard and regression now close.
- `bash -n` syntax checks pass for both modified scripts in the sandbox.
- No kernel, ISO, or QEMU build was run locally. Exact-head GitHub Actions must confirm `make test-shell` and the new regression; no CI pass or boot success is claimed.

### Remaining issues
1. The BIOS `#UD` at `0x3cf5ec7` remains unresolved; the exact instruction bytes/mnemonic are not yet available.
2. The `#GP` error code points toward exception-gate delivery for vector 6, but the IDT contents and handler address have not been decoded.
3. UEFI boot remains untested in the failing workflow because BIOS failure aborts the sequential matrix.
4. AYUI's current Winit-based compositor, root-privileged init session, production AOSIN trust, and secure distributed network platform remain incomplete production capabilities.

### Next run priorities
1. Inspect the new exact-head BIOS disassembly artifact and identify the instruction at `0x3cf5ec7`.
2. Determine whether the faulting code belongs to the Limine hand-off, Linux decompressor, or early kernel, then map it to source/symbols before making a boot-path change.
3. Decode the IDT vector-6 gate and handler target from the captured QEMU state if the disassembly alone does not identify the fault.
4. Separate BIOS and UEFI boot checks so a BIOS failure does not suppress UEFI evidence, without weakening either readiness gate.
5. Refresh PR #86's branch onto the current master so the documentation PR does not drift further behind.

## 2026-12-12 run 11 — Reapply the x86-64 boot baseline and preserve both firmware results

### Repository and exact-head evidence inspected
- Continued from PR #89 head `09260019eeb47fe89fd26c5de6507883c82136e1`, stacked on PR #88. The repository default branch is `master`; its current head before this branch was `04950aa7580b43ecdf5fdfb2ea6cd26307b9aaaf`.
- PR #89's exact-head Userland Validation run #48806956340 passed. Its full image run #48806956373 passed Rust tests, shell/rootfs regressions, image creation, and the pre-QEMU `/linux` integrity check, then failed in BIOS before the rootfs hand-off. UEFI was skipped by the sequential firmware test.
- The actual QEMU `in_asm` artifact contains bytes `c4 e2 fb f7 ca` at guest PC `0x03cf5ec7`. GNU objdump decodes those bytes as `shrx rcx,rdx,rax` (BMI2), which is not part of the original x86-64 baseline and explains the observed `#UD` on the default qemu64 CPU model.
- Reviewed the older PR #63 kernel-baseline work rather than repeating it blindly. Its exact-head image run #44674847343 passed the compressed-kernel BMI scan and progressed to the rootfs, but later failed in userspace; the branch is stale and its scanner did not inspect the known early identity-map routine in the full `vmlinux`.
- Reviewed PR #79's host-runtime work. Its exact-head run #47477002365 passed the Ubuntu 24.04 host-runtime preflight and both firmware paths reached the rootfs, but PID 1 later exited because Smithay's Winit backend could not create its event loop: `neither WAYLAND_DISPLAY nor WAYLAND_SOCKET nor DISPLAY is set`. The RIP trace points at the post-`accept4` wrapper (syscall 288, returning `-ERESTARTSYS`); it is not evidence that the kernel lacks `accept4`. No desktop success was claimed.
- The current rootfs builder copies host `ldd` dependencies, while the current workflows used `ubuntu-latest`. The runner migration can supply amd64v3 packages and libraries, so a baseline-compiled AWEOS binary alone is not sufficient to guarantee a baseline rootfs.

### Changes on `fix/boot-x86-64-baseline-20261212` (stacked on PR #89)
- `scripts/config-kernel.sh`: disable `CONFIG_X86_NATIVE_CPU` on every configuration pass, including reused build directories, so Kbuild cannot silently add `-march=native`.
- `Makefile`: pass explicit `-march=x86-64 -mtune=generic -mno-bmi -mno-bmi2` through Kbuild. After building, scan the full kernel's `kernel_ident_mapping_init` symbol (the early routine associated with the previous SHRX fault) and the entire compressed kernel.
- Added `scripts/check-kernel-baseline-isa.sh` and fixture tests for baseline code, SHRX in either boot stage, a missing symbol, and malformed ELF input.
- Added `scripts/verify-host-runtime-baseline.sh`; it rejects installed amd64v2/v3/v4 package variants and host loader/libc GNU properties above x86-64 baseline. Removed package records do not cause false positives.
- `scripts/build-rootfs.sh` now runs the host-runtime guard before copying host-linked runtime dependencies or entering the GNOME rootfs path.
- Pin both image and userland workflows to `ubuntu-24.04`.
- Split BIOS and UEFI into independent required Actions steps. A BIOS failure no longer suppresses the UEFI test, and the post-QEMU `/linux` integrity check runs even when a boot test fails.
- Select QEMU's `qemu64` CPU model explicitly in both BIOS and UEFI invocations, so the baseline compatibility test cannot drift with QEMU's changing default CPU.
- Added a workflow regression ensuring both firmware steps remain independent.

### Changed files
- `Makefile`
- `scripts/config-kernel.sh`
- `scripts/test-kernel-config-requirements.sh`
- `scripts/build-rootfs.sh`
- `scripts/check-kernel-baseline-isa.sh` (new)
- `scripts/test-kernel-baseline-isa.sh` (new)
- `scripts/verify-host-runtime-baseline.sh` (new)
- `scripts/test-host-runtime-baseline.sh` (new)
- `scripts/test-qemu-workflow-matrix.sh` (new)
- `.github/workflows/build-aweos-x86_64.yml`
- `.github/workflows/validate-userland.yml`
- `docs/AI-DEVELOPMENT-LOG.md`

### Validation status
- Local isolated fixture runs passed for the new early-kernel ISA verifier, host-runtime guard, and BIOS/UEFI workflow matrix. The Userland Validation push run #48933740887 for code commit `5d201c5` (the parent of the documentation-only log updates) completed successfully, including `make test-shell`, repository-boundary validation, Cargo metadata validation, Rust workspace tests, release-binary compilation, and expected-binary checks.
- The image push run #48933740933 for code commit `5d201c5` has passed the host-runtime preflight, Limine host-tool build, `/linux` read-only check, Rust workspace tests, and shell/rootfs regressions; `Build AWEOS images` was still running at the last check. The matching PR event run #48933746370 was also in progress. The image/kernel build, ISA scan, ISO validation, BIOS boot, and UEFI boot have not yet completed, so no boot result is claimed. The current PR head is a documentation-only update; no code changed after `5d201c5`.
- An initial intermediate commit failed because the GitHub tree entry accidentally stored `config-kernel.sh` as mode `100644`; this was corrected to `100755` for both directly invoked build scripts before the final head. The final tree modes were rechecked.
- No files under `/linux` are modified. No existing branch, commit, or pull request is deleted, force-updated, or merged.

### Remaining issues
1. Confirm the full `vmlinux` identity-map symbol and compressed kernel pass the new ISA scan on the actual CI build.
2. Inspect BIOS and UEFI results independently; require the rootfs hand-off and AYUI compositor first-frame marker for a desktop-success claim.
3. If both firmware paths reach rootfs but PID 1 still exits, investigate the observed glibc `accept4` syscall-288 path and its actual kernel/userspace error rather than weakening boot checks.
4. The README states that the C components under `src/core`, `src/aosin`, `src/gui`, `src/installer`, `src/updater`, and `src/wlin` are not built by any current Makefile target; the active workspace is Rust AWEUI plus its application crates. The C transaction engine intentionally fails at `PREPARE` because target-volume staging is not implemented, so installer/updater completion is not available.
5. AWEUI is a real Smithay Wayland compositor, but its active output feature is `backend_winit`; the minimal rootfs has no X11/Wayland display server and QEMU runs with `-display none`. Add a DRM/KMS (`backend_drm`/udev) or explicit headless backend and validate a QEMU virtio-GPU path before claiming native hardware desktop support.
6. The default rootfs sets `AUTOLOGIN=true`, `DEFAULT_USER=root`, and PID 1 launches AYUI as root. Least-privilege desktop sessions require a seat/session manager, device permissions, and a tested unprivileged launch path.
7. No dedicated Network Platform modules are present in `src/` or `AWEUI/src/`: device identity, discovery, authenticated peer-to-peer transport, distributed resource management, and offline synchronization remain unimplemented. The AOSIN C specification exposes a SHA-256 field but no package-signature chain and is not part of the active build.

### Next run priorities
1. Read exact-head Userland Validation and image/boot workflow results; do not treat the shell-test pass as a boot pass.
2. If the ISA scan finds BMI2 in `kernel_ident_mapping_init`, preserve the disassembly and fix the compiler/configuration source rather than relaxing the gate.
3. Use the independent BIOS and UEFI traces to continue from the earliest remaining failure.
4. Once rootfs hand-off is stable, add a Smithay DRM/KMS or explicit headless output backend and test QEMU virtio-GPU; the current Winit failure is a display-backend issue, not an `accept4` kernel defect.
5. Design and test a least-privilege AYUI session with seat/device access before removing root execution.
6. Integrate AOSIN with signed manifests/packages and implement the installer/updater staging backend only with rollback and destructive-operation tests.
7. Begin the Network Platform with device identity, discovery, authenticated local peer links, and offline reconnection tests.

## 2026-12-12 run 2 — Terminal-fault diagnostics for handled early-boot page faults

### Exact-head CI evidence inspected
- PR #90 head `d37ff6698aa24167fc5e4c8711e614a73344ac96` check runs: `userland` **PASS**; `build-and-boot-test` **FAIL**.
- The latest image run (#1029) failed in "Install build dependencies" with exit code 100 after 1m 7s, before any build step. That is an apt/environment failure, not a build or boot regression.
- The code-head image run [#48933740933](https://github.com/ARARAT33/AWEOS/actions/runs/48933740933) (commit `5d201c5`) produced decisive boot evidence from its public annotations:
  - The x86-64 baseline fix worked past the earlier BMI2 `#UD`. Both BIOS and UEFI now start the kernel with KASLR text at `0xffffffff88xxxxxx`.
  - The FIRST faulting records in both traces are handled page faults (`v=0e e=0000`) at kernel PCs `0xffffffff88327be0`, `0xffffffff88345c82/88`, `0xffffffff88328205` with direct-map CR2 values near or inside guest RAM; early boot legitimately handles these.
  - The BIOS trace's TERMINAL exception record is a fatal write (`v=0e e=0002`) at `pc=0xffffffff8717c593` with `CR2=0xffff8b3c788bc000` — a direct-map address mapping ~233 GiB of physical space, far beyond the 2 GiB guest RAM. This is the first concrete fatal fault signature since the triple-fault investigation began.
  - The UEFI trace carried 537 exception records; the first five are benign handled faults, so the fatal record is only visible at the end of the trace.
- The targeted disassembly artifacts were empty or PC-less ("AWEOS BIOS targeted disassembly log is empty", "AWEOS UEFI filtered disassembly contains no exact PC string") because `qemu-fault-window.sh` always targets the FIRST exception PC, which in these traces is a benign handled fault. The diagnostic tooling, not the boot path, produced the empty artifacts.

### Changes on `fix/qemu-terminal-fault-20261212` (stacked on PR #90 branch `fix/boot-x86-64-baseline-20261212`, head `d37ff66`)
- `scripts/qemu-fault-window.sh`: added an optional selection argument (`first`|`last`, default `first`, backwards compatible). `last` returns the terminal check_exception/v= pair, ignoring interleaved hardware IRQs; invalid selections fail closed.
- `scripts/run-qemu-tests.sh`:
  - `annotate_first_fault` now also annotates the TERMINAL (last 5) exception records as "terminal faulting record" so the fatal vector/RIP/CR2 is readable directly on the run page even after hundreds of handled page faults.
  - `capture_fault_disassembly` counts exception records and targets the terminal exception PC when the trace contains more than 5 exceptions; short traces keep the previous first-exception behavior (correct for the early-`#UD` case).
- `scripts/test-qemu-fault-window.sh`: fixtures for terminal selection, IRQ-interleaved terminal records, invalid selection, and IRQ-only failure in both modes.
- `scripts/test-qemu-fault-diagnostics.sh`: regression now requires terminal-record annotation and the >5-exception terminal-PC selection; a fixture asserts the terminal extraction surfaces the fatal RIP and CR2.
- No files under `/linux` are modified. No boot flags, kernel configuration, storage, installer, or partitioning behavior is changed. No branch, commit, or pull request is deleted or force-updated.

### Validation status
- The first-record and terminal-record awk extractions were executed locally against fixtures that reproduce the observed trace shape (handled page faults followed by a fatal write with a wild CR2); both return the expected PCs.
- Full `bash -n`/`make test-shell` and the image/boot matrix could not be run in this connector-only environment; the fixture regressions and the diagnostics behavior must be confirmed by the exact-head GitHub Actions runs. No test pass or boot success is claimed.

### Remaining issues
1. The fatal BIOS write at `pc=0xffffffff8717c593` with `CR2=0xffff8b3c788bc000` is unattributed; the next run's terminal-record annotations plus the targeted disassembly must map it to a kernel symbol before any boot-path change.
2. A kernel writing to a direct-map address ~233 GiB beyond guest RAM suggests a bad early memory-map interpretation (e820/EFI memmap, memblock sizing, or PHYSICAL_MASK/CPUID phys-bits under `-cpu qemu64`); investigate these before touching Limine or initramfs.
3. The run #1029 "Install build dependencies" apt failure (exit 100) is environmental; retry, and only act if it reproduces.
4. The x86-64 baseline stack (PRs #88, #89, #90 and this PR) stays draft until the full BIOS/UEFI boot matrix passes.
5. AYUI DRM/KMS backend, least-privilege desktop sessions, production package trust, and the network platform remain unimplemented; do not represent them as existing.

### Next run priorities
1. Read the exact-head userland and image/boot results for this branch; confirm the new fixtures pass and the terminal-fault annotations appear.
2. Use the terminal PC's targeted disassembly to attribute the fatal write to a kernel symbol, then design a narrowly scoped boot fix with a regression test.
3. Keep the stacked PRs draft until BIOS and UEFI each independently reach the rootfs hand-off and compositor readiness markers.
