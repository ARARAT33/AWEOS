# AWEOS AI Development Log - 2026-12-25 run (dated companion file; the main log is too large to push inline from this connector environment)

## 2026-12-25 run - fail-closed failure attribution: every red step becomes publicly readable

### Session audit (start state)
- Primary branch head: e763548f (Linux sync bot on top of c6d13b29). No main ref exists; master remains the primary branch treated as "main".
- The 2026-12-24 exact-head diagnostic run (Validate AWEOS Userland #986 on c6d13b29) FAILED, but its result is still anonymous from public tooling: the commit page for c6d13b29 shows 0 commit comments (neither the cargo nor the shell mirror ever posted), and the commit /checks page renders only the unrelated "integrate" workflow, without the userland check-run or annotations. The concrete failing step is therefore still unknown.
- Workspace manifests were reviewed locally for a dependency-resolution-level cause of the fast anonymous cargo exit-101: all 13 member manifests parse; every pinned external requirement (smithay 0.7, wayland-protocols 0.31/0.32 dual, calloop 0.14, xkbcommon 0.9, pwhash 1.0, nix 0.27) resolves against crates.io (xkbcommon 0.9.0 and smithay 0.7.1 verified to exist). No manifest-level resolution error was found. The failing step remains unattributed - exactly the gap this run closes.
- No local Rust toolchain or shell harness exists in this connector environment (no gcc, no make); CI stays the only validation authority.

### Change (direct commit on master; no branches, PRs, force-pushes; no files under /linux touched)
1. Both workflows (validate-userland.yml, build-aweos-x86_64.yml) now maintain a step-status ledger (build-step-status.log): every critical step (checkout, toolchain, apt, limine, linux-readonly, shell tests, cargo metadata, cargo test, image build, QEMU boot tests, artifact verification) appends "ok: <step>" on success and the per-step diagnostics steps append "FAILED: <step>".
2. New catch-all "Publish failure attribution (catch-all)" step with if: failure() in both workflows: it mirrors the ledger plus the step-summary tail into a public commit comment on the pushed SHA (contents: write, non-fatal; on API failure it emits the attribution inline as ::error:: annotations). Failures in steps that previously had no diagnostics at all (apt, Limine build, toolchain, checkout) can no longer stay anonymous: the ledger names the furthest-completed step.
3. build-step-status.log is added to the QEMU diagnostics artifact.
4. scripts/test-ci-diagnostics.sh: three new contract assertions pin the ledger, the attribution step and the ledger mirroring in both workflows.
5. This commit touches scripts/** and both workflow files, so both pipelines re-run on an exact head carrying the full attribution chain: the next red run (whatever the failing step) must leave a public commit comment naming it.

### Validation status
- The workflow YAML was constructed and reviewed locally; no local execution was possible (no runner, no toolchain). CI is authoritative; no pass is claimed on this head.
- If the userland run on this head is green, the long-standing red state is resolved; if red, the attribution comment finally names the concrete failing step and error.

### Next priorities
1. Read this SHA's commit comments: the failure attribution (or a green run).
2. Fix the attributed error; if green, return to the standing priorities: terminal boot fault attribution, AYUI DRM/KMS backend, AOSIN registry, least-privilege session split.
