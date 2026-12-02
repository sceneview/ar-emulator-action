# ARCore Emulator Action

Run your Android ARCore app on a GitHub-hosted `ubuntu-latest` emulator on every pull request — free, with no account, no API key, and no physical phone. On each run, the action enables KVM, boots an `x86_64` Android emulator with the `virtualscene` back camera and `guest` GPU, downloads and sideloads Google Play Services for AR at runtime, installs your debug APK cleanly, grants camera permission, launches your app, verifies that it stays alive with an active ARCore session, waits for rendering to settle, and uploads the final frame (`last-frame.png`) and `logcat.txt` as a workflow artifact alongside a clear `pass` / `fail` / `infra` job summary.

## Quick start

Add `.github/workflows/ar-test.yml` to your Android repository:

```yaml
name: AR Emulator Test

on:
  pull_request:

jobs:
  ar-test:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v7

      - uses: actions/setup-java@v6
        with:
          distribution: temurin
          java-version: '21'

      - uses: gradle/actions/setup-gradle@v6

      - name: Build debug APK
        run: ./gradlew :app:assembleDebug

      - name: Run ARCore test on emulator
        uses: sceneview/ar-emulator-action@v1
        with:
          app-apk: app/build/outputs/apk/debug/app-debug.apk
```

> **Note on ABIs:** The emulator runs on `x86_64`. If your `build.gradle` restricts `ndk.abiFilters` to `arm64-v8a` only, include `x86_64` for debug builds (for example via a Gradle property in CI), otherwise `adb install` fails with `INSTALL_FAILED_NO_MATCHING_ABIS` or native libraries crash under ARM translation.

## Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `app-apk` | Yes | — | Path to the Android debug APK to test (must support `x86_64`). |
| `test-apk` | No | `''` | Optional path to an `androidTest` instrumentation APK. When set (and `command` is empty), the action runs `am instrument -w` instead of the default launch check. |
| `package` | No | `''` | Android `applicationId`. Automatically extracted from `app-apk` using `aapt2` when omitted. |
| `launch-activity` | No | `''` | Activity to launch (for example `.ArActivity` or `com.example/.ArActivity`). Automatically resolved from the APK manifest when omitted. Set this if your launcher activity is not the AR screen. |
| `command` | No | `''` | Optional shell command replacing the default launch, tracking check, and hold. Receives `APP_APK`, `TEST_APK`, `APK_DIR`, `APP_PACKAGE`, `LAUNCH_ACTIVITY`, `AR_OUT`, and `HOLD_SECONDS`. |
| `api-level` | No | `30` | Android API level for the `x86_64` emulator image. API `27`–`33` are supported; API `30` is measured most reliable. |
| `hold-seconds` | No | `25` | Seconds to keep the app alive after ARCore initializes before taking `last-frame.png`. At ~1 fps on the guest GPU, 3D models typically appear 30–45 s after launch. |
| `arcore-version` | No | `1.57.0` | Release tag of `google-ar/arcore-android-sdk` downloaded at runtime (never bundled in this repo). Set to `latest` to track the newest release. |
| `fail-on-infra` | No | `false` | When `true`, infrastructure failures fail the job instead of ending as a `not measured` warning. |
| `artifact-name` | No | `ar-emulator-results` | Name of the uploaded GitHub Actions artifact containing `last-frame.png`, `logcat.txt`, and diagnostics. Set a unique value when running in a matrix. |

## Outputs

| Output | Description |
| --- | --- |
| `verdict` | Final classification: `pass`, `fail`, or `infra`. |
| `artifact-dir` | Absolute path to the output directory containing `last-frame.png`, `logcat.txt`, `crash.txt`, `camera-dumpsys.txt`, `getprop.txt`, and `verdict.txt`. |

## Verdicts: `pass`, `fail`, and `infra`

| Verdict | Meaning | Job status |
| --- | --- | --- |
| `pass` | The emulator, camera 0, and ARCore initialized cleanly; the app installed, ran without crashing, initialized an ARCore session (or passed your `test-apk` / `command`), and produced a valid `last-frame.png`. | Green (`exit 0`) |
| `fail` | A real app or AR check failure: the process crashed, ARCore reported a fatal session error, no ARCore session started, `last-frame.png` was empty, or your `test-apk` / `command` returned non-zero. | Red (`exit 1`) |
| `infra` | An infrastructure failure before your app check ran: emulator failed to boot, KVM or camera ID 0 unavailable, ARCore download/sideload failed, or `adb install` failed. | Retried **once** on a fresh emulator; if it happens twice, ends as a warning (`not measured`, `exit 0`) unless `fail-on-infra: true`. |

**Inspect the screenshot, not just the green check.** Numeric counters and logs can report green while a 3D model is invisible or unanchored. The action always holds before capturing `last-frame.png` and links the uploaded artifact directly from the job summary so you can see the rendered room and scene.

## Recorded-session replay and custom commands

Out of the box, the action uses the emulator's built-in `virtualscene` camera — no video clip is required and no third-party media is shipped in this repository.

If your app supports [ARCore Recording and Playback](https://developers.google.com/ar/develop/java/recording-and-playback/developer-guide) (`Session.setPlaybackDatasetUri` or SceneView's `ARReplayProbe`), pass a `command` script that launches your app with its recorded dataset. Your script can override the verdict by writing `pass`, `fail`, or `infra` to `$AR_OUT/verdict.txt` (and a one-line explanation to `$AR_OUT/reason.txt`).

> **API 30 storage note:** On the API 30 `google_apis` image, `adb push` and `run-as` cannot write directly into `/sdcard/Android/data/<package>/files/` (`Permission denied`). Bundle your `.mp4` dataset in `src/debug/assets/` at CI build time and have a debug-only helper copy it into `getExternalFilesDir(null)` inside the app.

The action also always runs `adb uninstall` before `adb install -t` (never `adb install -r` through a pipe) and verifies `Success`, avoiding silent signature mismatches across CI debug builds.

## Honest limits

- **`x86_64` image only:** Your debug APK must include `x86_64` native libraries (Filament, ARCore, Unity, etc.). ARM-only APKs fail to install or crash under translation.
- **API 27–33 only:** API 30 is the default and measured most reliable. API 34+ `x86_64` emulator images do not expose camera ID 0, which prevents ARCore from opening a session.
- **~1 fps rendering (`-gpu guest`):** Software `guest` rendering draws both the camera feed and 3D models (unlike `swiftshader_indirect`, which leaves 3D views blank), at roughly one frame per second. Give models 30–45 s from launch (`hold-seconds: 25` after ARCore initializes).
- **No real Depth API or Geospatial API:** The emulator has no real depth sensor or VPS/GPS environment. Features that strictly require live Depth or Geospatial fail unless you replay a recorded dataset that includes those tracks.
- **An emulator does not replace a real phone.** Use this action to catch crashes and ARCore session startup regressions on every PR (and broken placement, when you replay a recorded session through `command`); still validate lighting, tracking quality, and performance on physical hardware before shipping.

## Versioning

Use the floating major tag `@v1` to receive backwards-compatible fixes and updates automatically:

```yaml
uses: sceneview/ar-emulator-action@v1
```

For strict reproducibility, pin a full semantic version tag (for example `@v1.0.0`) or a commit SHA. See [CHANGELOG.md](CHANGELOG.md) for release notes.

## AI agents

Add this exact workflow file at `.github/workflows/ar-test.yml` in a single edit (adjust `app-apk` if your Gradle module is not `:app`, and add `launch-activity` if your AR screen is not the launcher activity):

```yaml
name: AR Emulator Test

on:
  pull_request:

permissions:
  contents: read

jobs:
  ar-test:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v7
      - uses: actions/setup-java@v6
        with:
          distribution: temurin
          java-version: '21'
      - uses: gradle/actions/setup-gradle@v6
      - name: Build debug APK
        run: ./gradlew :app:assembleDebug
      - name: Run ARCore test on emulator
        uses: sceneview/ar-emulator-action@v1
        with:
          app-apk: app/build/outputs/apk/debug/app-debug.apk
```

---

Made by [SceneView](https://sceneview.github.io) · Licensed under [Apache-2.0](LICENSE)
