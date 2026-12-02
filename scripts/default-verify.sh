#!/usr/bin/env bash
# default-verify.sh — launch an ARCore app on the prepared emulator, verify it
# stays alive and initializes ARCore, hold for rendering, and capture last-frame.png.
#
# Expected env:
#   APP_PACKAGE      Resolved Android package name (required)
#   LAUNCH_ACTIVITY  Optional launch activity (resolved via aapt2 / pm if empty)
#   AR_OUT           Output directory (required)
#   HOLD_SECONDS     Seconds to hold after ARCore starts before screenshot (default: 25)

set -uo pipefail

PKG="${APP_PACKAGE:?APP_PACKAGE is required}"
ACT="${LAUNCH_ACTIVITY:-}"
OUT="${AR_OUT:?AR_OUT is required}"
HOLD="${HOLD_SECONDS:-25}"
STARTUP_TIMEOUT="${AR_STARTUP_TIMEOUT:-45}"

mkdir -p "$OUT"
log() { echo "[default-verify] $*"; }

write_verdict() {
  local v="$1"
  local r="$2"
  echo "$v" > "$OUT/verdict.txt"
  echo "$r" > "$OUT/reason.txt"
}

LOGCAT_FILE="$OUT/logcat.txt"
LOGCAT_PID=""
cleanup() {
  if [[ -n "$LOGCAT_PID" ]]; then
    kill "$LOGCAT_PID" >/dev/null 2>&1 || true
    wait "$LOGCAT_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# Resolve launch activity from package manager if aapt2 did not provide one.
if [[ -z "$ACT" ]]; then
  ACT="$(timeout 20 adb shell cmd package resolve-activity --brief "$PKG" 2>/dev/null \
    | tail -1 | tr -d '\r\n' || true)"
  [[ "$ACT" == *"/"* ]] || ACT=""
fi

# Clear old logcat and stream continuously so ring-buffer rollover never drops early events.
timeout 10 adb logcat -c >/dev/null 2>&1 || true
adb logcat -v threadtime > "$LOGCAT_FILE" 2>&1 &
LOGCAT_PID=$!
sleep 1

# Launch WITHOUT -W: at ~1 fps under -gpu guest, `am start -W` can wait indefinitely.
if [[ -n "$ACT" ]]; then
  if [[ "$ACT" == *"/"* ]]; then
    COMPONENT="$ACT"
  else
    COMPONENT="$PKG/$ACT"
  fi
  log "launching $COMPONENT"
  timeout 30 adb shell am start -S -n "$COMPONENT" > "$OUT/launch.txt" 2>&1 || true
else
  log "launching $PKG via LAUNCHER intent"
  timeout 30 adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > "$OUT/launch.txt" 2>&1 || true
fi
cat "$OUT/launch.txt"

get_pid() {
  timeout 10 adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n' | awk '{print $1}' || true
}

has_crash() {
  local crash_dump
  crash_dump="$(timeout 15 adb logcat -d -b crash 2>/dev/null || true)"
  if [[ -n "$crash_dump" ]] && printf '%s\n' "$crash_dump" | grep -qE "Process: ${PKG}\b|${PKG}"; then
    return 0
  fi
  return 1
}

FATAL_ARCORE_RE='Unknown camera ID 0|UnavailableDeviceNotCompatibleException|UnavailableArcoreNotInstalledException|UnavailableApkTooOldException|UnavailableSdkTooOldException|UnavailableUserDeclinedInstallationException|CameraNotAvailableException|ARCore session update failed|Failed to create AR session'
SESSION_ARCORE_RE='Entering ArSession_create|Dynamite load ok|createImplementationWithFeaturesAndSettings|MotionTrackingContextConfig|\[Live DS\]|ARReplay|ARTracking'
TRACKING_SIGNAL_RE='ARReplay.*frames=[1-9]|ARTracking.*(TRACKING|planes=[1-9]|anchors=[1-9])|TrackingState[=: ]+TRACKING|tracking_state[=: ]+TRACKING|AR_TRACKING_STATE_TRACKING'

APP_PID=""
SEEN_PID=0
SESSION_SEEN=0
SESSION_SEEN_AT=0
TRACKING_SEEN=0
DIED_REASON=""

log "waiting for app startup and ARCore session (timeout=${STARTUP_TIMEOUT}s)"
elapsed=0
while (( elapsed < STARTUP_TIMEOUT )); do
  pid="$(get_pid)"
  if [[ -n "$pid" ]]; then
    APP_PID="$pid"
    SEEN_PID=1
  elif (( SEEN_PID == 1 )); then
    DIED_REASON="App process ($PKG) exited unexpectedly ${elapsed}s after launch"
    break
  elif (( elapsed >= 20 )); then
    DIED_REASON="App process ($PKG) was not running 20s after launch"
    break
  fi

  if has_crash; then
    DIED_REASON="App ($PKG) crashed (see crash.txt)"
    break
  fi

  if grep -qE "$FATAL_ARCORE_RE" "$LOGCAT_FILE" 2>/dev/null; then
    fatal_line="$(grep -m1 -E "$FATAL_ARCORE_RE" "$LOGCAT_FILE" | tr -d '\r' | cut -c1-160)"
    DIED_REASON="ARCore fatal error: $fatal_line"
    break
  fi

  if (( SESSION_SEEN == 0 )) && grep -qE "$SESSION_ARCORE_RE" "$LOGCAT_FILE" 2>/dev/null; then
    SESSION_SEEN=1
    SESSION_SEEN_AT=$elapsed
    log "ARCore session activity detected at ${elapsed}s (pid=${APP_PID:-?})"
  fi

  if (( TRACKING_SEEN == 0 )) && grep -qE "$TRACKING_SIGNAL_RE" "$LOGCAT_FILE" 2>/dev/null; then
    TRACKING_SEEN=1
    log "ARCore tracking signal detected at ${elapsed}s"
  fi

  if (( SESSION_SEEN == 1 && TRACKING_SEEN == 1 )); then
    break
  fi
  if (( SESSION_SEEN == 1 && elapsed - SESSION_SEEN_AT >= 12 )); then
    break
  fi

  sleep 2
  elapsed=$((elapsed + 2))
done

# Hold so the ~1 fps guest GPU renders the scene and any placed models before screenshot.
if [[ -z "$DIED_REASON" && "$HOLD" -gt 0 ]]; then
  log "holding for ${HOLD}s so guest GPU renders the final frame"
  held=0
  while (( held < HOLD )); do
    step=5
    (( HOLD - held < step )) && step=$((HOLD - held))
    sleep "$step"
    held=$((held + step))

    if [[ -z "$(get_pid)" ]]; then
      DIED_REASON="App process ($PKG) died during the ${HOLD}s hold (${held}s elapsed)"
      break
    fi
    if has_crash; then
      DIED_REASON="App ($PKG) crashed during the ${HOLD}s hold (see crash.txt)"
      break
    fi
    if (( TRACKING_SEEN == 0 )) && grep -qE "$TRACKING_SIGNAL_RE" "$LOGCAT_FILE" 2>/dev/null; then
      TRACKING_SEEN=1
      log "ARCore tracking signal detected during hold (${held}s)"
    fi
  done
fi

# Capture the final frame (bounded: screencap can hang on some GPU backends).
SHOT="$OUT/last-frame.png"
log "capturing $SHOT"
timeout 20 adb exec-out screencap -p > "$SHOT" 2>/dev/null || true

# Dump crash buffer before stopping the app.
timeout 20 adb logcat -d -b crash > "$OUT/crash.txt" 2>/dev/null || true

# Stop logcat stream cleanly and stop the app.
cleanup
LOGCAT_PID=""
timeout 20 adb shell am force-stop "$PKG" >/dev/null 2>&1 || true

# Validate PNG header and size.
SHOT_OK=0
if [[ -s "$SHOT" ]]; then
  if python3 - "$SHOT" <<'PY'
import sys
with open(sys.argv[1], "rb") as f:
    sig = f.read(8)
sys.exit(0 if sig == b"\x89PNG\r\n\x1a\n" else 1)
PY
  then
    SHOT_OK=1
    log "captured last-frame.png ($(wc -c < "$SHOT" | tr -d ' ') bytes)"
  else
    log "last-frame.png does not have a valid PNG header"
  fi
else
  log "last-frame.png is missing or empty"
fi

# Extract optional app-emitted ARReplay / ARTracking summary line for reporting.
LAST_REPLAY="$(grep -E 'ARReplay' "$LOGCAT_FILE" 2>/dev/null | grep -oE 'frames=.*' | tail -1 | tr -d '\r' || true)"
LAST_TRACKING="$(grep -E 'ARTracking' "$LOGCAT_FILE" 2>/dev/null | grep -oE 'ARTracking.*' | tail -1 | tr -d '\r' || true)"
if [[ -n "$LAST_REPLAY" ]]; then
  log "last ARReplay: $LAST_REPLAY"
  echo "ARReplay: $LAST_REPLAY" > "$OUT/ar-signal.txt"
elif [[ -n "$LAST_TRACKING" ]]; then
  log "last ARTracking: $LAST_TRACKING"
  echo "$LAST_TRACKING" > "$OUT/ar-signal.txt"
fi

# Final classification.
if [[ -n "$DIED_REASON" ]]; then
  log "FAIL: $DIED_REASON"
  write_verdict fail "$DIED_REASON"
  exit 1
fi

if [[ -s "$OUT/crash.txt" ]] && grep -qE "Process: ${PKG}\b|FATAL EXCEPTION|Fatal signal" "$OUT/crash.txt"; then
  if grep -q "$PKG" "$OUT/crash.txt"; then
    log "FAIL: crash buffer contains a fatal crash for $PKG"
    write_verdict fail "App crashed (see crash.txt in artifacts)"
    exit 1
  fi
fi

if grep -qE "$FATAL_ARCORE_RE" "$LOGCAT_FILE" 2>/dev/null; then
  fatal_line="$(grep -m1 -E "$FATAL_ARCORE_RE" "$LOGCAT_FILE" | tr -d '\r' | cut -c1-160)"
  log "FAIL: $fatal_line"
  write_verdict fail "ARCore fatal error: $fatal_line"
  exit 1
fi

if (( SESSION_SEEN == 0 )); then
  msg="App stayed alive, but no ARCore session was detected in logcat (set launch-activity or command to open your AR screen)"
  log "FAIL: $msg"
  write_verdict fail "$msg"
  exit 1
fi

if [[ -n "$LAST_REPLAY" && "$LAST_REPLAY" =~ frames=0([^0-9]|$) ]]; then
  msg="ARReplay reported 0 frames replayed ($LAST_REPLAY)"
  log "FAIL: $msg"
  write_verdict fail "$msg"
  exit 1
fi

if (( SHOT_OK == 0 )); then
  msg="Screenshot capture failed or produced an empty/invalid PNG"
  log "FAIL: $msg"
  write_verdict fail "$msg"
  exit 1
fi

if [[ -n "$LAST_REPLAY" ]]; then
  reason="ARCore session active ($LAST_REPLAY); app stayed alive for ${HOLD}s hold."
elif [[ -n "$LAST_TRACKING" ]]; then
  reason="ARCore session active ($LAST_TRACKING); app stayed alive for ${HOLD}s hold."
elif (( TRACKING_SEEN == 1 )); then
  reason="ARCore session reached tracking and app stayed alive for ${HOLD}s hold."
else
  reason="ARCore session initialized on virtualscene and app stayed alive for ${HOLD}s hold."
fi

log "PASS: $reason"
write_verdict pass "$reason"
exit 0
