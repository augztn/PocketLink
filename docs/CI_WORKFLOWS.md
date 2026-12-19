# CI workflows and build caches

PocketLink's GitHub Actions workflow is defined in `.github/workflows/flutter.yml`.

## What runs

The workflow detects changed project areas and runs only the validation lanes that consume the changed code for ordinary pushes and pull requests. The detector uses a shallow checkout and fetches only the exact base commit needed for the comparison; if that commit is unavailable (for example, after a force-push), it safely falls back to the complete validation matrix.

- Flutter source, asset, build-script, manifest, and package changes outside the PAC engine package: Dart formatting, Flutter analysis, all three Flutter test shards, Android native unit tests and APK packaging, and the Linux AppImage build. Markdown-only (`.md`, `.mdx`, or `.markdown`) edits under `clients/flutter/` are excluded by the push and pull-request path filters, except `clients/flutter/packages/pac_engine/THIRD_PARTY_NOTICES.md`, which starts only the legal-metadata validation lane. Android 11 instrumentation runs only when Android platform/plugin code, the emulator preflight, or relevant Flutter dependency manifests/lockfiles change.
- PAC Rust crate changes (clients/flutter/packages/pac_engine/rust/**): Rust formatting, tests, Clippy, and Android ARM64 compilation, plus the Android APK lane because it rebuilds PAC for the supported Android ABIs. Dart analysis/test shards, Linux AppImage, and Android HTTP instrumentation are not run for Rust-only changes because those lanes do not consume the PAC JNI implementation.
- Server application or dependency changes (server/app/** or server/requirements-saf.txt): Python dependency validation and server compilation checks. Server documentation-only edits do not install Python dependencies.
- Licensing metadata changes: GPL project metadata and legal-notice validation. Ordinary documentation edits do not run this check; only docs/LICENSING.md and files explicitly inspected by the licensing checker do.
- API/MCP and other non-licensing documentation edits do not start build jobs; no code changed, and the workflow currently has no documentation-specific test lane.
- Cloudflare Worker source, tests, package manifest, and Wrangler configuration run the isolated Node relay tests and a Wrangler dry-run bundle/configuration validation. Worker license metadata changes also run the licensing check; unrelated Worker documentation does not start CI.

Workflow configuration edits, manual runs, scheduled runs, version-tag runs, and unavailable comparison history intentionally enable the complete validation matrix. The Linux AppImage job remains part of normal push and pull-request validation; it is not limited to releases or manual runs. The Android APK build retries at most twice for explicit transient dependency/network failures (HTTP 429/5xx, timeouts, connection resets, or DNS failures); source/configuration failures are not retried.

## Run concurrency

Runs are grouped by Git ref. When a newer push arrives for the same ref, GitHub cancels the active run so the latest revision can start without waiting for an outdated validation to finish. Only the newest revision needs to consume the full CI resources.

This improves feedback time during frequent pushes, but it can discard partially completed Android emulator, APK, and Linux AppImage work. A cancelled run is not a validation result for the newer commit; the newer run must complete its own checks.

## Build caches

The workflow reuses caches where practical:

- Flutter SDK and Pub package cache through `subosito/flutter-action`.
- Gradle dependencies through `gradle/actions/setup-gradle`; the Android 11 instrumentation job can write its cache only on pushes to `testing-ground`, while pull requests and other refs remain read-only.
- Android NDK and CMake toolchain directories through `actions/cache`.
- Rust Cargo registry, Git dependencies, the pinned `cargo-ndk` 4.1.2 executables, and PAC build output. The Android APK cache pins `cargo-ndk` 4.1.2 and hashes the PAC Rust manifest, source, tests, and vendored dependencies without hashing generated `target/` output. It saves immediately after the successful multi-ABI PAC native build, before Cloudflared, Gradle, or APK packaging, so a later failure does not discard the expensive build cache. The instrumentation cache stores Cargo registry/Git data, the `cargo-ndk` 4.1.2 executables, and the PAC Rust target directory at their repository-root-relative paths. Its source hash includes the PAC Rust manifest and lockfile, source, tests, and vendored dependencies, but excludes the generated `target/` directory so dependency-resolution changes invalidate the cache while early-save and restore keys remain stable across the build. The instrumentation job also saves this cache immediately after a successful PAC native build, before emulator startup and tests, so a later emulator/test failure does not discard the expensive build cache.
- Cloudflared Go modules/build cache and prebuilt Android runtime libraries.

The Android and PAC jobs print cache-hit status in their logs. A cache miss is not a validation failure: the job installs or builds the required components and can save a cache for later runs. Cache keys intentionally include toolchain or source-version inputs where reusing an older binary would be unsafe.

Caches accelerate dependency and toolchain preparation; they do not replace compilation, tests, ABI checks, emulator validation, or packaging.

## Required platform checks

The workflow retains Android 11 (API 30) emulator validation, Android APK packaging, PAC Android ABI compilation, Flutter tests, and Linux x86_64 AppImage packaging. Cache or concurrency changes must not remove or weaken these checks.

Android APK packaging and native Android unit tests run on the Ubuntu 24.04 job. Android 11 instrumentation runs in a separate `macos-15-intel` job, where the Android Emulator uses Apple's Hypervisor.framework. It runs only when Android platform code, the `pocketlink_saf` Android plugin, the emulator preflight script, or Flutter dependency manifests/lockfile change. Ordinary Dart/UI-only changes still run Flutter analysis, all Flutter test shards, Android APK packaging, and Linux AppImage packaging, but do not pay the emulator startup cost. Workflow edits, manual runs, scheduled runs, and version-tag runs deliberately enable the complete validation matrix, including instrumentation.

The instrumentation job caches its API 30/API 37 platforms, build tools, NDK, CMake, emulator binaries, and Android 11 Google APIs x86_64 system image on the macOS runner. It also builds the PAC JNI library for the emulator's x86_64 ABI with the macOS NDK before running decoder instrumentation tests. Cargo registry, Git dependencies, the pinned `cargo-ndk` 4.1.2 executables, and PAC target output are cached together under the PAC instrumentation cache. This avoids recompiling the `cargo-ndk` tool on every run while keeping its version explicit and reproducible. The cache key is pinned to the installed toolchain versions; a cache miss still installs and verifies every required package. The macOS preflight uses a small Bash wrapper around the runner's built-in Perl alarm to bound ADB health checks; it does not install Homebrew packages or depend on GNU coreutils. The emulator health check still verifies boot completion and Android activity, package, and settings services before Gradle starts the instrumentation suite.

## Inspecting a slow run

1. Open the repository's **Actions** tab and select the **Flutter CI** run.
2. Check **Android APK Build** for NDK, Rust, Cloudflared, Gradle, native unit-test, and APK timings; check **Android 11 Native HTTP Instrumentation** separately for emulator boot and instrumentation timings.
3. Check the **Linux AppImage Build** job for package installation, Flutter build, and AppImage packaging timings.
4. In the Android and PAC logs, find **Report Android build cache status** and **Report PAC dependency cache status**. A `true` cache hit means the exact cache key was restored; `false` or an empty value means the job should be treated as a miss or fallback restore.
5. Compare several runs on the same branch and similar changes. A single run can be slower because hosted runner load, dependency downloads, or emulator startup vary.

Workflow source: `.github/workflows/flutter.yml`.
