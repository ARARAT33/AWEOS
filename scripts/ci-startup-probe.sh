#!/bin/sh
# ci-startup-probe.sh - CI startup-failure bisect helper (diagnostic only).
#
# This file exists under scripts/** so that every push of it retriggers
# validate-userland.yml and build-aweos-x86_64.yml on an exact head,
# because those two workflows do not trigger on .github/workflows/** file
# additions other than their own. It performs no repository validation.
#
# Evidence so far (see docs/AI-DEVELOPMENT-LOG-2026-12-27-run.md):
# - runs #985-#989 (validate-userland) and #1055-#1059 (build-aweos-x86_64)
#   report Failure with no duration and no executed steps: startup failure.
# - 66be5a1 removed the step-level permissions blocks (root cause of the
#   2026-12-23..25 startup failures); the YAML of both workflows at that
#   head diffs clean against the last executing version (41cea19).
# - The startup failure nevertheless persisted on 66be5a1 (runs #989,
#   #1059), so .github/workflows/ci-probe.yml was added to bisect the
#   cause: runner/repository-level vs workflow-file-level.
#
# Exit status contract: always 0 when invoked; it must never itself become
# the reason a CI run is red.

echo "AWEOS ci-startup-probe: retrigger marker for ${GITHUB_SHA:-unknown}"
exit 0
