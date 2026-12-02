#!/usr/bin/env bash
# run-attempt.sh — execute one emulator attempt inside ReactiveCircus/android-emulator-runner.
#
# Invoked as a single line from action.yml because android-emulator-runner runs
# each line of its `script:` input in a separate `sh -c`.
#
# Infrastructure failures (boot, camera 0 missing, ARCore sideload, APK install)
# occur before `.command-started` or write `infra` to `$AR_OUT/verdict.txt`.
# Real app / AR failures write `fail` (or exit non-zero after `.command-started`).

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${AR_OUT:?AR_OUT is required}"
mkdir -p "$OUT"
rm -f "$OUT/verdict.txt" "$OUT/reason.txt" "$OUT/.command-started"

log() { echo "[ar-emulator] $*"; }
fail_infra() {
  local msg="$1"
  log "INFRA: $msg"
  echo "infra" > "$OUT/verdict.txt"
  echo "$msg" > "$OUT/reason.txt"
  exit 1
}

# 1. Boot check, camera 0 check, and ARCore sideload.
if ! bash "$HERE/prepare-emulator.sh" "$OUT"; then
  rc=$?
  if (( rc == 3 )); then
    fail_infra "Camera device 0 missing on emulator (requires API 27-33 x86_64 with virtualscene camera)."
  else
    fail_infra "Emulator preparation or ARCore sideload failed (exit $rc)."
  fi
fi

# 2. Validate app-apk and resolve package / launch-activity via aapt2 if omitted.
APP_APK="${APP_APK:?APP_APK is required}"
if [[ ! -f "$APP_APK" ]]; then
  fail_infra "app-apk not found: $APP_APK"
fi

PKG="${APP_PACKAGE:-}"
if [[ -z "$PKG" ]]; then
  PKG="$(bash "$HERE/resolve-apk.sh" package "$APP_APK" || true)"
fi
if [[ -z "$PKG" ]]; then
  fail_infra "Could not determine application package from $APP_APK (pass the 'package' input explicitly)."
fi

ACT="${LAUNCH_ACTIVITY:-}"
if [[ -z "$ACT" ]]; then
  ACT="$(bash "$HERE/resolve-apk.sh" activity "$APP_APK" || true)"
fi

log "package=$PKG activity=${ACT:-<auto>}"
echo "$PKG" > "$OUT/package.txt"

# 3. Uninstall then install app-apk (NEVER `install -r` through a pipe: each CI
#    run signs with a fresh debug key, and a piped install hides signature errors).
install_apk_fresh() {
  local pkg_to_remove="$1"
  local apk_file="$2"
  local log_file="$3"

  if [[ -n "$pkg_to_remove" ]]; then
    timeout 60 adb uninstall "$pkg_to_remove" >/dev/null 2>&1 || true
  fi
  if ! timeout 300 adb install -t "$apk_file" > "$log_file" 2>&1; then
    cat "$log_file"
    if grep -q "INSTALL_FAILED_NO_MATCHING_ABIS" "$log_file"; then
      fail_infra "APK install failed (INSTALL_FAILED_NO_MATCHING_ABIS): build your debug APK with x86_64 ABI support."
    fi
    fail_infra "adb install failed for $(basename "$apk_file"): $(tail -1 "$log_file" | tr -d '\r')"
  fi
  cat "$log_file"
  if ! grep -q "Success" "$log_file"; then
    fail_infra "adb install did not report Success for $(basename "$apk_file")."
  fi
}

install_apk_fresh "$PKG" "$APP_APK" "$OUT/install-app.txt"

TEST_PKG=""
if [[ -n "${TEST_APK:-}" ]]; then
  if [[ ! -f "$TEST_APK" ]]; then
    fail_infra "test-apk not found: $TEST_APK"
  fi
  TEST_PKG="$(bash "$HERE/resolve-apk.sh" package "$TEST_APK" || true)"
  [[ -n "$TEST_PKG" ]] || TEST_PKG="${PKG}.test"
  install_apk_fresh "$TEST_PKG" "$TEST_APK" "$OUT/install-test.txt"
fi

# 4. Grant CAMERA permission upfront so permission dialogs do not block AR.
timeout 30 adb shell pm grant "$PKG" android.permission.CAMERA >/dev/null 2>&1 || true

# Infrastructure setup is complete. Failures after this point are app/AR verdicts
# unless the command explicitly writes `infra` to $AR_OUT/verdict.txt.
touch "$OUT/.command-started"

export APP_APK TEST_APK AR_OUT="$OUT" APP_PACKAGE="$PKG" LAUNCH_ACTIVITY="$ACT"
export APK_DIR
APK_DIR="$(cd "$(dirname "$APP_APK")" && pwd)"

# 5. Dispatch: custom command, instrumentation test-apk, or default verification.
if [[ -n "${AR_COMMAND:-}" ]]; then
  log "running custom command"
  set +e
  bash -c "$AR_COMMAND"
  cmd_rc=$?
  set -e

  # Ensure logcat and a screenshot exist for post-run inspection even if command failed early.
  if [[ ! -s "$OUT/logcat.txt" ]]; then
    timeout 20 adb logcat -d -v threadtime > "$OUT/logcat.txt" 2>/dev/null || true
  fi
  if [[ ! -s "$OUT/crash.txt" ]]; then
    timeout 15 adb logcat -d -b crash > "$OUT/crash.txt" 2>/dev/null || true
  fi
  if ! find "$OUT" -maxdepth 2 -name '*.png' -size +0c 2>/dev/null | grep -q .; then
    timeout 20 adb exec-out screencap -p > "$OUT/last-frame.png" 2>/dev/null || true
  fi

  if [[ ! -s "$OUT/verdict.txt" ]]; then
    if (( cmd_rc == 0 )); then
      echo "pass" > "$OUT/verdict.txt"
      [[ -s "$OUT/reason.txt" ]] || echo "Custom command succeeded (exit 0)." > "$OUT/reason.txt"
    else
      echo "fail" > "$OUT/verdict.txt"
      [[ -s "$OUT/reason.txt" ]] || echo "Custom command failed (exit $cmd_rc)." > "$OUT/reason.txt"
    fi
  fi
  exit "$cmd_rc"
fi

if [[ -n "${TEST_APK:-}" ]]; then
  log "running instrumentation tests from $TEST_PKG"
  RUNNER="$(timeout 20 adb shell pm list instrumentation 2>/dev/null \
    | sed -n "s/^instrumentation:\(${TEST_PKG}\/[^ ]*\).*/\1/p" | head -1 | tr -d '\r\n' || true)"
  if [[ -z "$RUNNER" ]]; then
    RUNNER="${TEST_PKG}/androidx.test.runner.AndroidJUnitRunner"
  fi
  log "instrumentation runner: $RUNNER"

  timeout 10 adb logcat -c >/dev/null 2>&1 || true
  adb logcat -v threadtime > "$OUT/logcat.txt" 2>&1 &
  LOGCAT_PID=$!

  set +e
  timeout 900 adb shell am instrument -w "$RUNNER" > "$OUT/instrumentation.txt" 2>&1
  inst_rc=$?
  set -e
  cat "$OUT/instrumentation.txt"

  timeout 20 adb exec-out screencap -p > "$OUT/last-frame.png" 2>/dev/null || true
  timeout 15 adb logcat -d -b crash > "$OUT/crash.txt" 2>/dev/null || true
  kill "$LOGCAT_PID" >/dev/null 2>&1 || true
  wait "$LOGCAT_PID" 2>/dev/null || true

  if (( inst_rc != 0 )) \
      || grep -qE 'FAILURES!!!|INSTRUMENTATION_FAILED|Process crashed|SHORTMSG=Process crashed' "$OUT/instrumentation.txt"; then
    echo "fail" > "$OUT/verdict.txt"
    echo "Instrumentation tests failed (see instrumentation.txt and logcat.txt)." > "$OUT/reason.txt"
    exit 1
  fi
  if ! grep -qE '^OK \([0-9]+ test' "$OUT/instrumentation.txt"; then
    echo "fail" > "$OUT/verdict.txt"
    echo "Instrumentation did not report OK test summary (see instrumentation.txt)." > "$OUT/reason.txt"
    exit 1
  fi

  ok_line="$(grep -m1 -E '^OK \([0-9]+ test' "$OUT/instrumentation.txt" | tr -d '\r')"
  echo "pass" > "$OUT/verdict.txt"
  echo "Instrumentation passed: $ok_line" > "$OUT/reason.txt"
  exit 0
fi

# Default zero-config behaviour (only app-apk provided).
exec bash "$HERE/default-verify.sh"
