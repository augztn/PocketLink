# CI workflows and build caches

PocketLink's GitHub Actions workflow is defined in `.github/workflows/flutter.yml`.

## What runs

The workflow detects changed project areas and runs only the relevant validation lanes for ordinary pushes and pull requests:

- Flutter changes: Dart formatting checks, Flutter analysis, three Flutter test shards, Android APK/native checks, and the Linux AppImage build.
- PAC changes: Rust formatting, tests, Clippy, and the Android ARM64 compile check. The Android build lane also compiles PAC for its supported Android ABIs.
- Server changes: Python dependency validation and server compilation checks.
- Documentation and licensing changes: GPL project metadata and legal-notice validation.

Workflow edits, manual runs, scheduled runs, and version-tag runs intentionally enable the full validation matrix. The Linux AppImage job remains part of normal push and pull-request validation; it is not limited to releases or manual runs.

## Run concurrency

Runs are grouped by Git ref. When a newer push arrives for the same ref, GitHub cancels the active run so the latest revision can start without waiting for an outdated validation to finish. Only the newest revision needs to consume the full CI resources.

This improves feedback time during frequent pushes, but it can discard partially completed Android emulator, APK, and Linux AppImage work. A cancelled run is not a validation result for the newer commit; the newer run must complete its own checks.

## Build caches

The workflow reuses caches where practical:

- Flutter SDK and Pub package cache through `subosito/flutter-action`.
- Gradle dependencies through `gradle/actions/setup-gradle`.
- Android NDK and CMake toolchain directories through `actions/cache`.
- Rust Cargo registry, Git dependencies, `cargo-ndk`, and PAC build output.
- Cloudflared Go modules/build cache and prebuilt Android runtime libraries.

The Android and PAC jobs print cache-hit status in their logs. A cache miss is not a validation failure: the job installs or builds the required components and can save a cache for later runs. Cache keys intentionally include toolchain or source-version inputs where reusing an older binary would be unsafe.

Caches accelerate dependency and toolchain preparation; they do not replace compilation, tests, ABI checks, emulator validation, or packaging.

## Required platform checks

The workflow retains Android 11 (API 30) emulator validation, Android APK packaging, PAC Android ABI compilation, Flutter tests, and Linux x86_64 AppImage packaging. Cache or concurrency changes must not remove or weaken these checks.

The Android emulator job explicitly enables access to the hosted runner's /dev/kvm device before launching the API 30 emulator. The emulator must use hardware acceleration rather than the TCG software CPU fallback; this keeps the Android 11 instrumentation lane practical and avoids treating an emulator boot failure as an application-test failure. The workflow verifies that the KVM device exists and is readable and writable before starting the emulator.

## Inspecting a slow run

1. Open the repository's **Actions** tab and select the **Flutter CI** run.
2. Check the **Android APK Build** job first for NDK, Rust, Cloudflared, Gradle, emulator, and APK timings.
3. Check the **Linux AppImage Build** job for package installation, Flutter build, and AppImage packaging timings.
4. In the Android and PAC logs, find **Report Android build cache status** and **Report PAC dependency cache status**. A `true` cache hit means the exact cache key was restored; `false` or an empty value means the job should be treated as a miss or fallback restore.
5. Compare several runs on the same branch and similar changes. A single run can be slower because hosted runner load, dependency downloads, or emulator startup vary.

Workflow source: `.github/workflows/flutter.yml`.
