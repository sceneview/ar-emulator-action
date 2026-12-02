#!/usr/bin/env bash
# classify-attempt.sh — classify an attempt into pass | fail | infra.
#
# Mirrors SceneView's ar-emulator-bench.yml classification:
#   - If $AR_OUT/verdict.txt exists and is non-empty, trust it (pass | fail | infra).
#   - Else if $AR_OUT/.command-started is absent, the failure happened before the
#     app check started (emulator, KVM, camera 0, ARCore, install) => infra.
#   - Else if step outcome == success => pass, otherwise => fail.

set -euo pipefail

OUT="${AR_OUT:?AR_OUT is required}"
OUTCOME="${ATTEMPT_OUTCOME:-failure}"

if [[ -s "$OUT/verdict.txt" ]]; then
  kind="$(tr -d '[:space:]' < "$OUT/verdict.txt")"
elif [[ ! -f "$OUT/.command-started" ]]; then
  kind="infra"
elif [[ "$OUTCOME" == "success" ]]; then
  kind="pass"
else
  kind="fail"
fi

case "$kind" in
  pass|fail|infra) ;;
  *) kind="fail" ;;
esac

if [[ ! -s "$OUT/reason.txt" ]]; then
  case "$kind" in
    pass)  echo "AR check passed." > "$OUT/reason.txt" ;;
    fail)  echo "AR check failed (attempt outcome: $OUTCOME)." > "$OUT/reason.txt" ;;
    infra) echo "Infrastructure failure before app check started (emulator, KVM, camera, ARCore, or adb)." > "$OUT/reason.txt" ;;
  esac
fi

echo "verdict=$kind" >> "$GITHUB_OUTPUT"
echo "[classify-attempt] outcome=$OUTCOME verdict=$kind"
