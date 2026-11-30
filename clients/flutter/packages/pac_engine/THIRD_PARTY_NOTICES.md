# Third-party notices

PocketLink Audio Core is developed by Augztn. The following third-party dependency is used by the native Rust core:

## rtrb 0.4.1

- Purpose: bounded, real-time-safe single-producer/single-consumer ring buffer used for PCM byte transport.
- Source: https://github.com/mgeier/rtrb
- Package: https://crates.io/crates/rtrb
- SPDX license expression: MIT OR Apache-2.0
- Scope: linked as a Cargo dependency; PAC does not copy or modify rtrb source.
- License texts: the upstream package distributes its MIT and Apache-2.0 license texts. The selected license terms and notices must be preserved in redistributed builds.

The dependency is deliberately limited to the SPSC queue primitive. PAC owns its PCM format model, session coordination, output contracts, platform integration and tests.

## Symphonia 0.6.1

- Purpose: pure-Rust container probing, demuxing and audio decoding for PAC's compressed-codec source adapter.
- Source: https://github.com/pdeljanov/Symphonia
- Package: https://crates.io/crates/symphonia/0.6.1
- SPDX license: MPL-2.0
- Enabled features: AAC-LC, ADPCM, AIFF, ALAC, FLAC, ISO/MP4, MP3, OGG, PCM, Vorbis and WAV.
- Scope: consumed as an unmodified Cargo dependency; PAC does not copy Symphonia source files.
- License text: included at `licenses/MPL-2.0.txt`.
- Distribution: retain the MPL-2.0 license and required notices, and make the corresponding Symphonia 0.6.1 source available to recipients of distributed builds as required by the license. Review the complete dependency tree and notices for each release.

Symphonia 0.6.1 requires Rust 1.85; the PAC crate's declared minimum Rust version is therefore 1.85. Opus is not included in this dependency feature set.
