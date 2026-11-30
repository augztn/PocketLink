# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

This package is the home of PocketLink's native audio engine.

The Rust crate currently provides a validated interleaved PCM format contract and a backend lifecycle boundary. It does not yet decode audio, render callbacks, open AudioTrack, claim USB interfaces, submit isochronous transfers, or expose Flutter FFI bindings.

PCM must remain in native memory. Flutter/Dart may send playback commands and receive metadata/state events, but must never carry PCM frames through platform channels.

The existing MPV-backed player remains PocketLink's production fallback until PAC proves playback, queue/session, background, output negotiation and recovery parity.

Run native contract tests:

```sh
cargo test --manifest-path rust/Cargo.toml
```

Developed by **Augztn**.

## Architecture

See [PAC Engine Independent Architecture Blueprint](../../../../docs/PAC_ENGINE_BLUEPRINT.md) for the original engine design, subsystem boundaries, measurable reliability goals, reference-study conclusions and implementation sequence. Reference projects inform engineering decisions only; PAC source is authored independently.
Reference research and provenance: [PAC Reference Study](../../../../docs/PAC_REFERENCE_STUDY.md). It records design lessons and limitations from Flick, Mornye, Timbre and miniaudio_player. No source code is copied from those projects.
