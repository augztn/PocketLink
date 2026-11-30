# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

This package is the home of PocketLink's native audio engine.

The Rust crate currently provides validated signed little-endian interleaved PCM formats (including explicit mono/stereo/5.1/7.1 channel order), valid-bit/container-bit metadata, frame-alignment checks, an output-backend lifecycle contract, monotonically increasing session IDs, and a bounded SPSC PCM byte ring. Session-scoped writes and queue operations reject stale callbacks. The queue uses rtrb (MIT OR Apache-2.0); it is fixed-capacity, wait-free for its single producer and consumer, and performs no queue-side allocation during transfers. It does not yet decode audio, render a hardware callback, open AudioTrack from Rust, claim USB interfaces, submit isochronous transfers, or expose Flutter FFI bindings.

PCM must remain in native memory. Flutter/Dart may send playback commands and receive metadata/state events, but must never carry PCM frames through platform channels.

The existing MPV-backed player remains PocketLink's production fallback until PAC proves playback, queue/session, background, output negotiation and recovery parity.

Run native contract tests:

```sh
cargo test --manifest-path rust/Cargo.toml
```

Developed by **Augztn**.

## Architecture

See [PAC Engine Independent Architecture Blueprint](../../../../docs/PAC_ENGINE_BLUEPRINT.md) for the original engine design, subsystem boundaries, measurable reliability goals, reference-study conclusions and implementation sequence. Reference projects inform engineering decisions only; PAC source is authored independently.
Reference research and provenance: [PAC Reference Study](../../../../docs/PAC_REFERENCE_STUDY.md). It records design lessons and limitations from Flick, Mornye, Timbre and miniaudio_player. No source code is copied from those projects. Third-party package licensing is tracked in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
