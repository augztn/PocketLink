# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

PAC is PocketLink's independent native audio-core project. Its Rust foundation is being built and validated separately from the production player, with the existing MPV playback path retained as fallback until integration and device parity are proven.

## Current implementation

- Validated signed little-endian PCM contracts: S16, packed S24 and S32; mono, stereo, 5.1 and 7.1 layouts are represented.
- Session-scoped output lifecycle contracts and monotonically increasing session IDs.
- Fixed-capacity SPSC byte queue using rtrb; transfers avoid queue-side allocations.
- Specialized RIFF/WAVE PCM reader and seekable reader for S16, packed S24 and S32 integer PCM, with structural validation.
- Specialized AIFF integer PCM reader.
- Symphonia 0.6.1 decoder adapter for enabled AAC-LC, ADPCM, ALAC, FLAC, MP3, PCM and Vorbis codec families and enabled WAV, AIFF, OGG and ISO/MP4 containers. Opus, WavPack and DSD are not enabled.
- Symphonia adapter accepts positioned mono/stereo, emits S32LE PCM, and treats missing duration metadata as unknown. Integer samples are extended to 32-bit; floating samples are quantized.
- Capability-based RAW, Adaptive and Custom format planning. RAW rejects conversion; Adaptive preserves the source format when supported and otherwise makes conversions explicit; Custom requires explicit permission for each conversion.
- Integer PCM decode/encode conversion, saturation and clipping reporting, and opt-in deterministic TPDF dither.
- Stateful bounded polyphase sinc resampling with chunk continuity, anti-alias cutoff for downsampling, and end-of-stream tail draining.
- Bounded producer-worker processing pipeline, source reader, SPSC queue and session epoch/cancellation checks. Queue backpressure is preflighted before source consumption, and stale workers are prevented from publishing.
- Streaming reader entry points accept seekable media readers without requiring whole-file loading. The byte-slice convenience entry point may copy compressed input into memory.

## Not yet production-integrated or verified

PAC is **not yet a production playback replacement**. This crate currently builds as an Rust library contract/foundation, not a linked Android native playback library. Remaining integration and verification work includes:

- JNI/FFI integration with the Flutter Android application and playback state lifecycle.
- Production scheduler/worker ownership, route changes and recovery.
- A real Android output backend wired to the PAC pipeline.
- Audio focus, notification/MediaSession, background playback, interruptions and device lifecycle parity.
- Hardware and USB DAC output verification; no direct USB/UAC transport is implemented.
- End-to-end codec, seek, gapless, queue, recovery and sustained playback tests on physical Android devices.
- Objective output-path verification before any bit-perfect or hardware-specific claims.

The current Symphonia adapter is mono/stereo only. Specialized WAV/AIFF readers support their documented integer layouts and encodings; they do not imply support for every WAV variant (including RF64, IEEE-float, unsigned 8-bit PCM or 24-valid-bit samples in 32-bit containers).

## Data flow and boundary

PCM remains in native memory. Flutter/Dart should carry playback commands, control metadata and state events only—not PCM frame payloads through platform channels. Source reading, decode, processing and queue publication belong to producer workers; the eventual render callback must not perform blocking I/O, decoding or allocation.

## Validation

Run from the Rust crate directory or with these commands:

```sh
cargo test --manifest-path rust/Cargo.toml
cargo clippy --all-targets --manifest-path rust/Cargo.toml -- -D warnings
```

CI also performs an Android ARM64 cross-target check (`aarch64-linux-android`). This check does not establish a linked Android library, installation, device playback or hardware output validation.

## References and licensing

PAC uses independent implementation work. Reference-project study is documented in [PAC Reference Study](../../../../docs/PAC_REFERENCE_STUDY.md); architecture and milestone goals are in [PAC Engine Independent Architecture Blueprint](../../../../docs/PAC_ENGINE_BLUEPRINT.md). Third-party licensing is tracked in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Symphonia 0.6.1 is pinned and MPL-2.0; the project notice and license copy are maintained with the crate. rtrb is MIT OR Apache-2.0.

**Developed by Augztn.**
