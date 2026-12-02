#!/usr/bin/env bash
# prepare-emulator.sh — verify a booted x86_64 emulator is ready for ARCore.
#
# 1. Waits for adb and sys.boot_completed=1.
# 2. Saves camera-dumpsys.txt and getprop.txt into $1.
# 3. Checks that Camera device 0 exists (required by ARCore; API 34+ x86_64
#    images and AVDs without `-camera-back virtualscene` lack camera 0).
# 4. Sideloads Google Play Services for AR for the emulator.
#
# Exit codes:
#   0  Emulator, camera 0, and ARCore are ready
#   2  Emulator boot or ARCore sideload failed (infra)
#   3  Camera device 0 missing (infra)

set -uo pipefail

OUT="${1:-ar-emulator-out}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$OUT"
log() { echo "[prepare-emulator] $*"; }

timeout 180 adb wait-for-device || { log "emulator never came online"; exit 2; }

booted=0
for _ in $(seq 1 90); do
  if [[ "$(timeout 15 adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r\n')" == "1" ]]; then
    booted=1
    break
  fi
  sleep 2
done
if [[ "$booted" != "1" ]]; then
  log "emulator did not finish booting within 180s"
  exit 2
fi

timeout 30 adb shell dumpsys media.camera > "$OUT/camera-dumpsys.txt" 2>&1 || true
timeout 30 adb shell getprop > "$OUT/getprop.txt" 2>&1 || true

IDS="$(grep -oE '== Camera device [0-9]+' "$OUT/camera-dumpsys.txt" 2>/dev/null \
  | grep -oE '[0-9]+$' | sort -u | tr '\n' ' ' || true)"
API="$(timeout 15 adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r\n' || echo '?')"
ABI="$(timeout 15 adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r\n' || echo '?')"
GL="$(timeout 15 adb shell dumpsys SurfaceFlinger 2>/dev/null | grep -m1 -E 'GLES:' | tr -d '\r' || true)"

log "camera ids: ${IDS:-none} | api: $API | abi: $ABI"
[[ -n "$GL" ]] && log "renderer: $GL"

if ! grep -qE '== Camera device 0\b' "$OUT/camera-dumpsys.txt"; then
  log "NO CAMERA 0: ARCore cannot create a session (requires -camera-back virtualscene on API 27-33)."
  exit 3
fi

bash "$HERE/sideload-arcore.sh" || { log "ARCore sideload failed"; exit 2; }

ARCORE_VER="$(timeout 20 adb shell dumpsys package com.google.ar.core 2>/dev/null \
  | grep -m1 -E 'versionName=' | sed 's/^[[:space:]]*//' | tr -d '\r' || true)"
if [[ -n "$ARCORE_VER" ]]; then
  log "arcore: $ARCORE_VER"
  echo "$ARCORE_VER" > "$OUT/arcore-version.txt"
fi
