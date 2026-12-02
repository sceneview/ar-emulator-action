#!/usr/bin/env bash
# sideload-arcore.sh — download and install Google Play Services for AR on a running emulator.
#
# Downloads the official x86_for_emulator APK at runtime from google-ar/arcore-android-sdk
# GitHub Releases (never committed to this repository).
#
# Env:
#   ARCORE_VERSION  Pinned ARCore release tag (default: 1.57.0) or "latest".
#   GITHUB_TOKEN    Optional token to avoid anonymous GitHub API rate limits.
#   EMU_SERIAL      Optional adb serial override.
#
# Exit codes:
#   0  ARCore installed (freshly sideloaded or already present)
#   1  Could not resolve, download, or install the ARCore APK
#   2  No running emulator found on adb

set -euo pipefail

log() { echo "[sideload-arcore] $*"; }

ADB_BIN="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}/platform-tools/adb"
[[ -x "$ADB_BIN" ]] || ADB_BIN="adb"

SERIAL="${EMU_SERIAL:-$("$ADB_BIN" devices 2>/dev/null \
  | awk '/^emulator-[0-9]+/ && $2=="device" {print $1; exit}')}"
if [[ -z "$SERIAL" ]]; then
  log "no emulator on adb — nothing to sideload onto"
  exit 2
fi

if "$ADB_BIN" -s "$SERIAL" shell pm list packages 2>/dev/null \
    | grep -q '^package:com\.google\.ar\.core\b'; then
  log "ARCore (com.google.ar.core) already installed on $SERIAL"
  exit 0
fi

ABI="$("$ADB_BIN" -s "$SERIAL" shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r\n')"
case "$ABI" in
  x86_64|x86) WANT_X86=1 ;;
  *)          WANT_X86=0 ;;
esac

VERSION="${ARCORE_VERSION:-1.57.0}"
VERSION_CLEAN="${VERSION#v}"
TMP_APK="${RUNNER_TEMP:-/tmp}/arcore-for-emulator.apk"
rm -f "$TMP_APK"

download_via_github_api() {
  local endpoint="$1"
  local gh_auth=()
  [[ -n "${GITHUB_TOKEN:-}" ]] && gh_auth=(-H "Authorization: Bearer $GITHUB_TOKEN")

  local url
  url="$(curl -fsSL ${gh_auth[@]+"${gh_auth[@]}"} \
    -H "Accept: application/vnd.github+json" \
    "$endpoint" 2>/dev/null \
    | WANT_X86="$WANT_X86" python3 -c '
import json, os, sys
data = json.load(sys.stdin)
want_x86 = os.environ.get("WANT_X86") == "1"
assets = data.get("assets", [])
for asset in assets:
    name = asset.get("name", "")
    if want_x86 and "x86_for_emulator" in name and name.endswith(".apk"):
        print(asset["browser_download_url"])
        sys.exit(0)
for asset in assets:
    name = asset.get("name", "")
    if name.startswith("Google_Play_Services_for_AR_") and name.endswith(".apk") and "x86_for_emulator" not in name:
        print(asset["browser_download_url"])
        sys.exit(0)
' 2>/dev/null || true)"

  if [[ -z "$url" ]]; then
    return 1
  fi
  log "downloading $url"
  curl -fsSL --retry 3 --retry-delay 2 -o "$TMP_APK" "$url"
}

if [[ "$VERSION" == "latest" ]]; then
  log "resolving latest ARCore APK from google-ar/arcore-android-sdk (abi=$ABI)"
  download_via_github_api "https://api.github.com/repos/google-ar/arcore-android-sdk/releases/latest" \
    || { log "could not resolve or download latest ARCore APK"; exit 1; }
else
  if [[ "$WANT_X86" == "1" ]]; then
    ASSET="Google_Play_Services_for_AR_${VERSION_CLEAN}_x86_for_emulator.apk"
  else
    ASSET="Google_Play_Services_for_AR_${VERSION_CLEAN}.apk"
  fi
  DIRECT_URL="https://github.com/google-ar/arcore-android-sdk/releases/download/${VERSION_CLEAN}/${ASSET}"
  log "downloading ARCore ${VERSION_CLEAN} (abi=$ABI) from $DIRECT_URL"
  if ! curl -fsSL --retry 3 --retry-delay 2 -o "$TMP_APK" "$DIRECT_URL" 2>/dev/null; then
    log "direct download failed for ${VERSION_CLEAN}; falling back to GitHub Releases API"
    download_via_github_api "https://api.github.com/repos/google-ar/arcore-android-sdk/releases/tags/${VERSION}" \
      || download_via_github_api "https://api.github.com/repos/google-ar/arcore-android-sdk/releases/tags/${VERSION_CLEAN}" \
      || { log "could not resolve or download ARCore ${VERSION}"; exit 1; }
  fi
fi

if [[ ! -s "$TMP_APK" ]]; then
  log "downloaded ARCore APK is empty"
  exit 1
fi

log "installing ARCore on $SERIAL ($(wc -c < "$TMP_APK" | tr -d ' ') bytes)"
INSTALL_OUT="${RUNNER_TEMP:-/tmp}/arcore-install.txt"
if ! timeout 180 "$ADB_BIN" -s "$SERIAL" install -r "$TMP_APK" > "$INSTALL_OUT" 2>&1; then
  cat "$INSTALL_OUT"
  log "ARCore install command failed"
  exit 1
fi
cat "$INSTALL_OUT"
if ! grep -q "Success" "$INSTALL_OUT"; then
  log "ARCore install did not report Success"
  exit 1
fi
rm -f "$TMP_APK"

log "ARCore installed OK on $SERIAL"
