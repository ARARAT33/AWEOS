#!/usr/bin/env bash
# Ensure BIOS and UEFI are independent required checks in the image workflow.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
WORKFLOW="$SCRIPT_DIR/../.github/workflows/build-aweos-x86_64.yml"
fail() { echo "ERROR: $1" >&2; exit 1; }

[ -s "$WORKFLOW" ] || fail "missing x86-64 build workflow"
for marker in \
    "id: image_build" \
    "id: linux_after_build" \
    "id: qemu_bios" \
    "id: qemu_uefi" \
    "run: bash ./scripts/run-qemu-tests.sh build bios" \
    "run: bash ./scripts/run-qemu-tests.sh build uefi"; do
    grep -Fq "$marker" "$WORKFLOW" || fail "workflow is missing required marker: $marker"
done

condition="if: always() && steps.image_build.outcome == 'success' && steps.linux_after_build.outcome == 'success'"
count="$(grep -Fc "$condition" "$WORKFLOW")"
[ "$count" -eq 2 ] || fail "BIOS and UEFI must each run after image integrity succeeds, even if the other firmware test fails."

post_qemu="$(awk '
    /name: Verify \/linux after QEMU tests/ { capture = 1 }
    capture { print }
    capture && /run:/ { exit }
' "$WORKFLOW")"
grep -Fq 'if: always()' <<< "$post_qemu" || fail "post-QEMU /linux integrity verification must run after boot-test failures."

echo "PASS: BIOS and UEFI QEMU checks run independently and /linux integrity is rechecked after failures."
