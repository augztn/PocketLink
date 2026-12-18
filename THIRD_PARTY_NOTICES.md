# PocketLink third-party notices

PocketLink's original first-party code is licensed under GPL-3.0-only. Third-party packages and native libraries retain their own upstream licences. Do not replace, remove or relabel their copyright and licence notices.

## Android runtime dependencies

| Dependency | Version | Upstream licence | Notice/source |
|---|---:|---|---|
| AndroidX DocumentFile | 1.1.0 | Apache-2.0 | https://github.com/androidx/androidx |
| AndroidX Core KTX | 1.19.1 | Apache-2.0 | https://github.com/androidx/androidx |
| AndroidX Media | 1.8.0 | Apache-2.0 | https://github.com/androidx/media |
| AndroidX Media3 Common, Effect, Transformer | 1.11.1 | Apache-2.0 | https://github.com/androidx/media |
| NanoHTTPD | 2.3.1 | BSD-3-Clause | https://github.com/NanoHttpd/nanohttpd |
| NewPipeExtractor | v0.27.1 | GPL-3.0-or-later | https://github.com/TeamNewPipe/NewPipeExtractor |
| InnerTubeX | v0.14.0 | GPL-3.0 | https://github.com/MetrolistGroup/innertubex |
| QuackJS (InnerTubeX transitive dependency) | 0.1.4 | GPL-3.0 | https://github.com/MetrolistGroup/quackjs |
| Ktor CIO client (InnerTubeX transport engine) | 3.6.2 | Apache-2.0 | https://github.com/ktorio/ktor |
| OkHttp | 5.5.1 | Apache-2.0 | https://github.com/square/okhttp |
| RE2J | 1.9 | Apache-2.0 | https://github.com/google/re2j |
| cloudflared | 2026.11.2 | Apache-2.0 | https://github.com/cloudflare/cloudflared — built from upstream source for Android ARM64; upstream LICENSE is packaged at `assets/cloudflared/LICENSE` |

Android test-only dependencies are not shipped as runtime components; their licences still apply to source/test distribution and must be preserved.

## Flutter/Dart direct dependencies

The app's pubspec.yaml and pubspec.lock pin the dependency graph. Common direct package licences include BSD-3-Clause, MIT and Apache-2.0; the exact version and all transitive packages must be included in each release inventory. Notable packages:

- material_ui 1.11.1 — BSD-3-Clause.
- media_kit 1.2.6 and media_kit_video 2.0.1 — MIT.
- mpv_audio_kit 0.8.1 — BSD-3-Clause wrapper; bundled libmpv is documented as LGPL-3.0-or-later. The package documents a replaceable libmpv binary and corresponding source archive. Verify and ship all applicable FFmpeg/libmpv and codec notices/source for the exact platform build.
- progressive_background_blur 1.0.1 — Apache-2.0.

The Flutter About screen's Third-party licenses view exposes Flutter/Dart LicenseRegistry entries. This does not replace the need to include Android-native and bundled binary notices in release packages.

## PAC Rust dependencies

See clients/flutter/packages/pac_engine/THIRD_PARTY_NOTICES.md and the licence texts under clients/flutter/packages/pac_engine/licenses and clients/flutter/packages/pac_engine/rust/licenses. The vendored WavPack wrapper retains its BSD-3-Clause LICENSE.

## Python server dependencies

The server declares HTTPX in server/requirements-saf.txt; the resolved transitive dependency set must be recorded and audited for each server release.

## Release requirement

This file is an initial inventory, not a complete Software Bill of Materials (SBOM). For each release, generate a platform-specific SBOM and verify every resolved direct/transitive package and bundled native binary. Include all applicable upstream licence texts and notices alongside the distributed source/binaries. See docs/LICENSING.md.