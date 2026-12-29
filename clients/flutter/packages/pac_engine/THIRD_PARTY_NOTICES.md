# Third-party notices

PocketLink Audio Core is developed by Augztn. The following third-party dependency is used by the native Rust core:

## rtrb 0.4.1

- Purpose: bounded, real-time-safe single-producer/single-consumer ring buffer used for PCM byte transport.
- Source: https://github.com/mgeier/rtrb
- Package: https://crates.io/crates/rtrb
- SPDX license expression: MIT OR Apache-2.0
- Scope: linked as a Cargo dependency; PAC does not copy or modify rtrb source.
- License texts: included at `upstream/engine/pac/rust/licenses/rtrb-MIT.txt` and `upstream/engine/pac/rust/licenses/rtrb-APACHE-2.0.txt`.

The dependency is deliberately limited to the SPSC queue primitive. PAC owns its PCM format model, session coordination, output contracts, platform integration and tests.

## Symphonia 0.6.1

- Purpose: pure-Rust container probing, demuxing and audio decoding for PAC's compressed-codec source adapter.
- Source: https://github.com/pdeljanov/Symphonia
- Package: https://crates.io/crates/symphonia/0.6.1
- SPDX license: MPL-2.0
- Enabled features: AAC-LC, ADPCM, AIFF, ALAC, FLAC, ISO/MP4, MP3, OGG, PCM, Vorbis and WAV.
- Scope: consumed as an unmodified Cargo dependency; PAC does not copy Symphonia source files.
- License text: included at `upstream/engine/pac/licenses/MPL-2.0.txt`.
- Distribution: retain the MPL-2.0 license and required notices, and make the corresponding Symphonia 0.6.1 source available to recipients of distributed builds as required by the license. Review the complete dependency tree and notices for each release.

Symphonia 0.6.1 requires Rust 1.85; the PAC crate's declared minimum Rust version is therefore 1.85. Opus is not included in this dependency feature set.

## symphonia-opus 0.1.1

- Purpose: pure-Rust Opus decoder adapter registered separately with Symphonia 0.6.1.
- Source: https://github.com/jiztastamablastamarang/symphonia-opus
- Package: https://crates.io/crates/symphonia-opus/0.1.1
- SPDX license: MPL-2.0.
- Scope: consumed as an unmodified Cargo dependency; PAC registers its decoder in the Symphonia codec registry and does not copy its source.
- License text: the MPL-2.0 text is included at `upstream/engine/pac/licenses/MPL-2.0.txt`.
- Distribution: retain the MPL-2.0 license and required notices, and make the corresponding `symphonia-opus` 0.1.1 source available to recipients of distributed builds as required by the license. This is separate from Symphonia's built-in codec feature set.



## ape-decoder 0.3.2

- Purpose: pure-Rust Monkey's Audio (APE) lossless decoder used by PAC's streaming APE source adapter.
- Source: https://github.com/OMBS-IO/ape-decoder
- Package: https://crates.io/crates/ape-decoder/0.3.2
- SPDX license expression: MIT OR Apache-2.0.
- Scope: consumed as an unmodified Cargo dependency; PAC does not copy decoder implementation source.
- License texts: included at `upstream/engine/pac/rust/licenses/ape-decoder-MIT.txt` and `upstream/engine/pac/rust/licenses/ape-decoder-APACHE-2.0.txt`.
- Compatibility: upstream declares Rust 1.70; PAC keeps its Rust 1.85 minimum.

### APE decoder test fixtures

The small synthetic APE/WAV comparison fixtures in `upstream/engine/pac/rust/tests/fixtures/ape/` and `upstream/engine/pac/rust/tests/fixtures/ref/` are from OMBS-IO/ape-decoder (MIT OR Apache-2.0), specifically `short_16s_c2000.ape` and `short_16s_c2000.wav`. They are used only for bit-exact decoder regression tests.


## dst-decoder 0.1.2

- Purpose: pure-Rust MPEG-4 Part 3 Subpart 10 DST frame decoder used by PAC's DSDIFF DST streaming path.
- Source: https://github.com/bleggett/dst-decoder
- Package: https://crates.io/crates/dst-decoder/0.1.2
- SPDX license: Apache-2.0.
- Scope: consumed as an unmodified Cargo dependency; PAC owns its DSDIFF frame indexing, streaming, CRC verification and PCM conversion.
- License text: included at `upstream/engine/pac/rust/licenses/dst-decoder-APACHE-2.0.txt`.

## jni 0.22.5

- Purpose: Rust JNI bindings used by PAC's Android native decoder bridge.
- Source: https://github.com/jni-rs/jni-rs
- Package: https://crates.io/crates/jni/0.22.5
- SPDX license expression: MIT OR Apache-2.0.
- Scope: consumed as an unmodified Cargo dependency; PAC's JNI entry points are first-party code.
- License texts: included at `upstream/engine/pac/rust/licenses/jni-MIT.txt` and `upstream/engine/pac/rust/licenses/jni-APACHE-2.0.txt`.

## wavpack-rs 0.4.0

- Purpose: Rust API wrapper around the WavPack C library, used by PAC's bounded WavPack PCM/DSD source.
- Source: https://github.com/irh/wavpack-rs
- Package: https://crates.io/crates/wavpack/0.4.0
- SPDX license: BSD-3-Clause.
- Scope: the upstream `wavpack` wrapper crate is vendored under `upstream/engine/pac/rust/vendor/wavpack` with a minimal Android FFI pointer-type compatibility patch. The `wavpack-sys` 0.4.0 dependency remains an unmodified Cargo dependency and builds the BSD-licensed WavPack 5.6.0 C library.
- Patch: binary tag callbacks use bindgen's `std::os::raw::c_char` ABI; the C-string bridge casts only the raw pointer type required by `std::ffi::CStr`, without changing the underlying bytes. No decoder behavior or C library source is changed.
- License text: included at `upstream/engine/pac/rust/vendor/wavpack/LICENSE`; the bundled WavPack C library notice remains at `upstream/engine/pac/rust/licenses/wavpack-BSD-3-Clause.txt`.

## Project licence boundary

PAC's original first-party source is licensed under GPL-3.0-only. This does not relicense any third-party dependency. The notices and licence texts above remain applicable and must be preserved in source and binary distributions. Symphonia and symphonia-opus are MPL-2.0 components; rtrb and jni offer MIT OR Apache-2.0; ape-decoder offers MIT OR Apache-2.0; dst-decoder is Apache-2.0; and WavPack components are BSD-3-Clause. The project-level GPL-3.0-only grant applies to PocketLink's original work and any covered combined work only to the extent permitted by each upstream licence. Keep each upstream copyright and licence notice intact.
