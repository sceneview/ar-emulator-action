#!/usr/bin/env bash
# resolve-apk.sh — extract package name or launchable activity from an APK using aapt2.
#
# Usage:
#   resolve-apk.sh package <apk-path>
#   resolve-apk.sh activity <apk-path>

set -euo pipefail

MODE="${1:?usage: resolve-apk.sh <package|activity> <apk-path>}"
APK="${2:?usage: resolve-apk.sh <package|activity> <apk-path>}"

find_aapt2() {
  if command -v aapt2 >/dev/null 2>&1; then
    command -v aapt2
    return 0
  fi
  local sdk_root="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
  if [[ -n "$sdk_root" && -d "$sdk_root/build-tools" ]]; then
    local candidate
    candidate="$(find "$sdk_root/build-tools" -maxdepth 2 -name aapt2 -type f 2>/dev/null \
      | sort -V | tail -1 || true)"
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      echo "$candidate"
      return 0
    fi
  fi
  return 1
}

AAPT2="$(find_aapt2)" || {
  echo "[resolve-apk] aapt2 not found in PATH or ANDROID_SDK_ROOT/build-tools" >&2
  exit 1
}

BADGING="$("$AAPT2" dump badging "$APK" 2>/dev/null || true)"
if [[ -z "$BADGING" ]]; then
  echo "[resolve-apk] aapt2 dump badging returned empty output for $APK" >&2
  exit 1
fi

case "$MODE" in
  package)
    printf '%s\n' "$BADGING" | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1
    ;;
  activity)
    printf '%s\n' "$BADGING" | sed -n "s/^launchable-activity: name='\([^']*\)'.*/\1/p" | head -1
    ;;
  *)
    echo "[resolve-apk] unknown mode: $MODE" >&2
    exit 1
    ;;
esac
