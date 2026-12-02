#!/usr/bin/env bash
# write-summary.sh — write the GitHub Actions job summary and enforce the final exit code.
#
# Env:
#   FINAL_VERDICT   pass | fail | infra
#   AR_OUT          Output directory of the final attempt
#   ATTEMPTS        1 or 2
#   API_LEVEL       Emulator API level
#   ARCORE_VERSION  Requested ARCore version
#   HOLD_SECONDS    Configured hold duration
#   FAIL_ON_INFRA   "true" or "false"
#   ARTIFACT_NAME   Uploaded artifact name
#   ARTIFACT_URL    Optional direct URL from actions/upload-artifact

set -uo pipefail

VERDICT="${FINAL_VERDICT:-infra}"
OUT="${AR_OUT:?AR_OUT is required}"
ATTEMPTS="${ATTEMPTS:-1}"
API_LEVEL="${API_LEVEL:-30}"
ARCORE_REQ="${ARCORE_VERSION:-1.57.0}"
HOLD="${HOLD_SECONDS:-25}"
FAIL_ON_INFRA="${FAIL_ON_INFRA:-false}"
ARTIFACT_NAME="${ARTIFACT_NAME:-ar-emulator-results}"
ARTIFACT_URL="${ARTIFACT_URL:-}"

REASON=""
[[ -s "$OUT/reason.txt" ]] && REASON="$(head -1 "$OUT/reason.txt" | tr -d '\r')"
ARCORE_INSTALLED=""
[[ -s "$OUT/arcore-version.txt" ]] && ARCORE_INSTALLED="$(head -1 "$OUT/arcore-version.txt" | tr -d '\r')"
AR_SIGNAL=""
[[ -s "$OUT/ar-signal.txt" ]] && AR_SIGNAL="$(head -1 "$OUT/ar-signal.txt" | tr -d '\r')"
PKG=""
[[ -s "$OUT/package.txt" ]] && PKG="$(head -1 "$OUT/package.txt" | tr -d '\r')"

SHOT_FILE=""
if [[ -s "$OUT/last-frame.png" ]]; then
  SHOT_FILE="last-frame.png"
else
  first_png="$(find "$OUT" -maxdepth 2 -name '*.png' -size +0c 2>/dev/null | sort | head -1 || true)"
  [[ -n "$first_png" ]] && SHOT_FILE="$(basename "$first_png")"
fi

case "$VERDICT" in
  pass)
    ICON="✅"
    LABEL="PASS"
    [[ -n "$REASON" ]] || REASON="AR session passed on the emulator."
    ;;
  fail)
    ICON="❌"
    LABEL="FAIL"
    [[ -n "$REASON" ]] || REASON="AR check failed: inspect the uploaded screenshot and logcat."
    ;;
  *)
    VERDICT="infra"
    ICON="⚠️"
    LABEL="INFRA (not measured)"
    [[ -n "$REASON" ]] || REASON="Infrastructure failure after ${ATTEMPTS} attempt(s) (emulator, KVM, camera, ARCore, or install). Not an AR verdict."
    ;;
esac

if [[ -n "$ARTIFACT_URL" ]]; then
  ARTIFACT_LINE="[Download \`${ARTIFACT_NAME}\`](${ARTIFACT_URL})"
  if [[ -n "$SHOT_FILE" ]]; then
    ARTIFACT_LINE="${ARTIFACT_LINE} (includes \`${SHOT_FILE}\` and \`logcat.txt\`)"
  else
    ARTIFACT_LINE="${ARTIFACT_LINE} (logs and diagnostics)"
  fi
else
  ARTIFACT_LINE="\`${ARTIFACT_NAME}\` (see workflow run artifacts)"
fi

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### ${ICON} AR Emulator Test: ${LABEL}"
    echo ""
    echo "**Reason:** ${REASON}"
    echo ""
    echo "| Field | Value |"
    echo "| --- | --- |"
    [[ -n "$PKG" ]] && echo "| Package | \`${PKG}\` |"
    echo "| Verdict | \`${VERDICT}\` (attempts: ${ATTEMPTS}) |"
    echo "| Emulator | x86_64 API ${API_LEVEL}, \`virtualscene\` camera, \`guest\` GPU |"
    echo "| ARCore | \`${ARCORE_INSTALLED:-$ARCORE_REQ}\` |"
    echo "| Hold | ${HOLD}s |"
    [[ -n "$AR_SIGNAL" ]] && echo "| AR Signal | \`${AR_SIGNAL}\` |"
    echo "| Artifact | ${ARTIFACT_LINE} |"
    echo ""
  } >> "$GITHUB_STEP_SUMMARY"
fi

echo "[ar-emulator] verdict=${VERDICT} attempts=${ATTEMPTS} reason=${REASON}"

case "$VERDICT" in
  pass)
    exit 0
    ;;
  fail)
    echo "::error::AR emulator test failed: ${REASON}"
    exit 1
    ;;
  infra)
    if [[ "$FAIL_ON_INFRA" == "true" ]]; then
      echo "::error::AR emulator test not measured (fail-on-infra=true): ${REASON}"
      exit 1
    fi
    echo "::warning::AR emulator test not measured (infrastructure failure): ${REASON}"
    exit 0
    ;;
esac
