

## 2026-11-28 run 14 — Exact-head CI recheck: musl gate passes, image builds, BIOS boot still fails in userspace

### Exact-head CI evidence for PR #72 head e3ab4152e15c0809a1705515428b71c243491233
- Userland Validation run #46108383980 (pull_request, synchronize #72): **success**, total duration 2m 53s.
- Full image/boot run #46108383910 (pull_request, synchronize #72): **failure**, total duration 20m 33s, with 1 diagnostic artifact (`aweos-build-and-boot-diagnostics`, 1.34 MB).
- This is the first run in the stack where the musl archive verification gate passed completely: the data-only member policy and the compatibility-archive allowlist worked. `Build AWEOS images` completed and the workflow reached the BIOS/UEFI QEMU boot stage — the failure moved from build-time to boot-time.
- Run-page annotations show the BIOS QEMU boot failing again in userspace with the targeted user ISA trace captured. Retained register tails include a fault context with CR2=00007f03dd127000, CR3=0000000001f8c000, and user-mode-looking register values (RDX=00007fe7befb4020, RDI=000000000000007f). The exact SIGILL/fault class, RIP, and instruction bytes were not readable from the public run page in this run (logs require sign-in); the artifact must be inspected before changing any userspace component.
- The full serial and trace logs are in the run artifact; no boot success is claimed.

### What this proves
- Pinned musl 1.2.5 builds and every member of all its static archives is verified under the v4 policy.
- Static BusyBox build, rootfs, initramfs, ISO, and disk-image assembly reached completion without a build-stage failure on this stack.
- The remaining blocker is a single userspace fault during BIOS boot; UEFI was again not reached independently.

### No code changes in this run
- No files were modified in this run: the required next action is evidence inspection (artifact), not a speculative fix. No files under `linux/` were touched. No force push, branch deletion, or merge.

### Next run priorities
1. Download artifact `aweos-build-and-boot-diagnostics` from run #46108383910 and read `qemu-bios.log` plus `qemu-bios-debug.log`: identify the exact fault (SIGILL vs page fault), RIP, and instruction bytes.
2. If it is another VEX/non-baseline instruction, map the RIP to its ELF (retain the built BusyBox ELF in the artifact) and fix that component for the x86-64 baseline without weakening flags or QEMU CPU features.
3. If the fault is a page fault instead of SIGILL, shift diagnosis from ISA to rootfs/init memory layout before touching anything.
4. Run UEFI independently once BIOS passes; require rootfs hand-off and AYUI compositor first-frame markers in both modes.
5. Then continue the security backlog: signed AOSIN packages, unprivileged AYUI session, and the Linux sync index/worktree failure (separate branch).
