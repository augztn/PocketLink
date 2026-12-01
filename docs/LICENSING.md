# PocketLink licensing and redistribution notes

## First-party project code

Copyright © 2026 Augztn. Original PocketLink code in this repository is offered under **GNU GPL-3.0-only**. The canonical licence text is in the repository root [LICENSE](../LICENSE).

This applies to first-party code in the Flutter client, native Android plugin and browser UI, PAC Engine, backend, and first-party Cloudflare integration. A directory or file that contains third-party material remains subject to that material's upstream licence as well.

GPL-3.0-only permits commercial use and redistribution. When conveying covered binaries, provide the corresponding source and required notices under GPL-3.0 section 6. Merely running the server privately does not, by itself, trigger GPL network-source obligations; AGPL is a different licence.

## Third-party components

Third-party software is **not relicensed** by the root GPL notice. Preserve upstream copyright, licence, attribution and NOTICE files, and comply with each dependency's terms when redistributing.

### PAC Rust dependencies currently documented in the repository

| Component | Upstream licence | Repository notice |
|---|---|---|
| Symphonia 0.6.1 | MPL-2.0 | `clients/flutter/packages/pac_engine/licenses/MPL-2.0.txt` |
| symphonia-opus 0.1.1 | MPL-2.0 | Same MPL-2.0 text; package details in PAC third-party notices |
| rtrb 0.4.1 | MIT OR Apache-2.0 | `rust/licenses/rtrb-*` |
| jni 0.21.1 | MIT OR Apache-2.0 | `rust/licenses/jni-*` |
| ape-decoder 0.3.2 | MIT OR Apache-2.0 | `rust/licenses/ape-decoder-*` |
| dst-decoder 0.1.2 | Apache-2.0 | `rust/licenses/dst-decoder-APACHE-2.0.txt` |
| wavpack-rs 0.4.0 and WavPack C library | BSD-3-Clause | `rust/vendor/wavpack/LICENSE` and `rust/licenses/wavpack-BSD-3-Clause.txt` |

See [PAC third-party notices](../clients/flutter/packages/pac_engine/THIRD_PARTY_NOTICES.md) for dependency purpose, source, version and distribution notes. The upstream licences remain in force for those components.

### Android and media dependencies

- NewPipeExtractor is GPL-3.0-or-later. Preserve its upstream notices; GPL-3.0 is an available version under that grant.
- AndroidX and OkHttp components generally use Apache-2.0; verify the exact resolved artifacts and versions in the release dependency report.
- NanoHTTPD and other Android dependencies retain their own upstream licences.
- Flutter/Dart packages retain their own upstream licences. In particular, packages such as media_kit and related wrappers have MIT notices, and mpv_audio_kit has its own BSD-3-Clause notice. The native mpv/FFmpeg libraries and build configurations can carry separate LGPL/GPL and codec notices; do not infer their licence solely from the Dart wrapper's licence.

## Release checklist

Before publishing an APK, AppImage, server package, or Cloudflare deployment:

1. Generate a complete resolved dependency inventory for the exact release commit and target platform (Dart/Flutter, Gradle/Maven, Cargo, Python, and native bundled libraries).
2. Review every direct and transitive dependency's SPDX expression and any bundled native libraries, data files, codecs, fonts, icons and fixtures.
3. Confirm GPL-3.0 compatibility for combined components. Do not assume every licence is compatible merely because the project root is GPL-3.0.
4. Include this GPL-3.0 text and all applicable third-party licence/NOTICE texts in the distribution.
5. Provide the corresponding source, build scripts and other GPL-required source materials for distributed covered binaries.
6. Keep app About/legal notices and the browser interface's legal notice available to users.
7. Record the exact dependency inventory and audit date with each release.

## Audit status

The root project licence, PAC crate SPDX metadata, Android About notice, browser legal notice and Linux AppStream metadata have been aligned to GPL-3.0-only. PAC Rust third-party notices are present in the repository.

**The complete resolved dependency audit is not yet certified.** In particular, all Flutter transitive packages, Android resolved artifacts, Python transitive dependencies, and bundled mpv/FFmpeg binaries must be checked against the exact release build before claiming full distribution compliance. The CI metadata check validates project declarations and notices; it is not a substitute for that full dependency audit.

This document is a technical compliance checklist, not legal advice.
