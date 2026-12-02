# Changelog

All notable changes to `sceneview/ar-emulator-action` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). The floating `v1` tag moves to the latest `v1.x.y` release after CI verification.

## [Unreleased]

### Added

- Composite GitHub Action (`action.yml`) running ARCore apps on a GitHub-hosted `x86_64` Android emulator (API 30 default, `virtualscene` camera, `guest` GPU, KVM).
- Runtime download and sideload of Google Play Services for AR (`google-ar/arcore-android-sdk`, pinned to `1.57.0` by default) with camera ID 0 verification.
- Fresh `adb uninstall` + `adb install -t` flow with `Success` verification (avoiding CI debug-key signature collisions) and automatic `aapt2` package / launch activity resolution.
- Zero-config default verification: grants `CAMERA` permission, launches the app, monitors process health and ARCore session/tracking logcat signals, holds for `hold-seconds` (default 25 s), and captures `last-frame.png` + `logcat.txt`.
- Optional `test-apk` instrumentation mode and custom `command` mode with `verdict.txt` override support.
- `pass` / `fail` / `infra` classification with one automatic retry on infrastructure failures and non-blocking "not measured" warning unless `fail-on-infra: true`.
- GitHub job summary with verdict, one-line reason, emulator/ARCore metadata, and clickable artifact link.
- Self-test workflow (`.github/workflows/self-test.yml`) building and testing a minimal SceneView `4.79.0` ARCore app (`test-app/`).
- Dependabot configuration (`.github/dependabot.yml`) for GitHub Actions and `SECURITY.md` linking to the SceneView Security Policy.
