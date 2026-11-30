# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

This package is the home of PocketLink's native audio engine.

The PAC decoder registry opens RIFF/WAVE PCM and uncompressed AIFF integer PCM through specialized validated readers, then uses Symphonia 0.6.1 for additional compressed and container formats. Enabled Symphonia codecs are FLAC, MP3, AAC-LC, ALAC, Vorbis, ADPCM and PCM; enabled containers are WAV, AIFF, OGG and ISO/MP4. AAC-LC and ALAC are available through MP4/M4A. Opus, WavPack and DSD are not enabled. Symphonia's PAC adapter currently accepts mono/stereo tracks and emits signed 32-bit little-endian interleaved PCM. Integer decoder samples are extended to 32-bit; floating decoder samples are quantized to signed 32-bit. The dedicated WAV/AIFF integer readers retain their native S16/packed-S24/S32 formats and channel layouts. `open_audio_reader` accepts a seekable `MediaSource` and streams packets without loading the entire file; the byte-slice convenience entry point copies unsupported-by-specialized-reader sources into owned memory.

The Rust crate declares Rust 1.85 to match Symphonia 0.6.1's minimum compiler requirement. It currently provides validated signed little-endian interleaved PCM formats (including explicit mono/stereo/5.1/7.1 channel order), valid-bit/container-bit metadata, frame-alignment checks, an output-backend lifecycle contract, monotonically increasing session IDs, and a bounded SPSC PCM byte ring. Session-scoped writes and queue operations reject stale callbacks. The queue uses rtrb (MIT OR Apache-2.0); it is fixed-capacity, wait-free for its single producer and consumer, and performs no queue-side allocation during transfers. It now also includes a zero-copy RIFF/WAVE PCM source parser for signed 16-bit, packed 24-bit and 32-bit PCM, with classic and extensible format validation, supported channel masks, chunk bounds/padding checks, byte-rate/block-align checks and frame-count/duration metadata. The parser borrows the input PCM data and does not allocate or resample. A generic SeekableWavReader also parses RIFF metadata from Read + Seek inputs and streams PCM frames on demand, so large WAV tracks do not need to be loaded into memory. A pull-based PcmSource contract now exposes format, frame count, seek and caller-buffer reads; WavPcmReader implements it with frame-accurate seeking and no read-time allocation. A producer-worker pump now moves bounded frame-aligned blocks from any PcmSource into the SPSC queue, checks session and format identity before consuming source data, and applies queue backpressure without losing frames. The first capability-driven format planner distinguishes strict RAW preservation from adaptive/custom output planning, records required resampling and sample-encoding transforms, rejects unsupported channel-layout changes, and never treats a plan as proof of hardware output. The specialized WAV reader does not handle IEEE-float WAV, RF64, 8-bit unsigned PCM or 24-valid-bits-in-32 containers. Symphonia currently supplies a general compressed decoder path, but its PAC adapter is mono/stereo only. It does not yet render a hardware callback, open AudioTrack from Rust, claim USB interfaces, submit isochronous transfers, or expose Flutter FFI bindings.

PCM must remain in native memory. Flutter/Dart may send playback commands and receive metadata/state events, but must never carry PCM frames through platform channels.

The existing MPV-backed player remains PocketLink's production fallback until PAC proves playback, queue/session, background, output negotiation and recovery parity.

Run native contract tests and strict linting:

```sh
cargo test --manifest-path rust/Cargo.toml
cargo clippy --all-targets --manifest-path rust/Cargo.toml -- -D warnings
```

The CI pipeline also checks the Rust crate for the Android ARM64 target (`aarch64-linux-android`). This is a cross-target compile check, not yet a linked Android shared library or an installed-device playback test.

Developed by **Augztn**.

## Architecture

See [PAC Engine Independent Architecture Blueprint](../../../../docs/PAC_ENGINE_BLUEPRINT.md) for the original engine design, subsystem boundaries, measurable reliability goals, reference-study conclusions and implementation sequence. Reference projects inform engineering decisions only; PAC source is authored independently.
Reference research and provenance: [PAC Reference Study](../../../../docs/PAC_REFERENCE_STUDY.md). It records design lessons and limitations from Flick, Mornye, Timbre and miniaudio_player. No source code is copied from those projects. Third-party package licensing is tracked in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).


Producer workers can use `PcmCancellation` with `pump_source_once_cancellable` to stop stale track/session work before source I/O and to prevent publishing PCM after cancellation. Blocking source I/O remains on the producer worker, never the real-time render callback.

### Format planning

The Rust format planner is capability-driven and deliberately separate from DSP execution. RAW mode requires an exact backend format match. Adaptive mode preserves the source format when possible and otherwise returns an explicit conversion plan. Custom mode requires a supported target and explicit permission for each conversion. The current planner handles sample-rate and sample-encoding planning only; it does not execute conversions, perform channel mapping, negotiate hardware or prove bit-perfect output.

### Resampling foundation

PAC now includes a precomputed polyphase windowed-sinc resampling primitive for interleaved Float32 PCM. Its coefficient table is built once; processing uses caller-owned buffers, applies a reduced Nyquist cutoff when downsampling, normalizes edge kernels to preserve DC, and reports filter look-ahead separately from hardware latency. Tests cover DC preservation, anti-alias rejection, passband preservation, channel independence, validation and common-rate frame mapping.

This is a bounded-memory block primitive, not yet a streaming playback node. The live pipeline still needs a stateful chunk adapter with bounded look-ahead, end-of-stream draining, cancellation and session-epoch checks. It is not wired into production playback, and no integer PCM decode/encode stage or dither is implied.

### Stateful streaming resampler

PAC now includes a stateful streaming adapter that retains FIR history and fractional phase across arbitrary chunk boundaries. It uses a bounded preallocated staging buffer, accepts caller-owned output buffers, rejects oversized chunks and insufficient output capacity without consuming input, and drains the final FIR tail when the caller marks end-of-stream. Equal-rate operation bypasses the FIR and preserves samples exactly. Cancellation is checked by the owning session worker between bounded calls; the adapter does not own session policy.

The streaming adapter is still a tested native primitive, not connected to PocketLink's production playback graph. Production integration remains gated on format-plan authorization, cancellation/epoch wiring, decoder coverage and output-backend validation.

### Integer PCM conversion

PAC now provides explicit signed little-endian 16-bit, packed 24-bit and 32-bit PCM conversion to/from normalized Float64 samples. The f64 intermediate preserves every signed 32-bit integer exactly when round-tripped without processing or dither. Encoding uses nearest rounding, saturates out-of-range samples and reports clipping. Optional TPDF dither is deterministic from a caller-owned seed and is never enabled implicitly. This conversion module is not used by RAW playback.

### Unified PCM processing pipeline

The bounded `PcmProcessingPipeline` executes a validated `FormatPlan`. RAW and already-compatible Adaptive plans copy source bytes unchanged. Processed plans decode signed integer PCM, perform stateful polyphase resampling when declared, then encode the negotiated output representation. TPDF dither is explicit and permitted only for a declared reduction in integer bit depth. Scratch buffers are preallocated, input chunks are bounded, and output capacity can be queried before a call. The pipeline is a native producer-worker primitive; it is not yet connected to the production MPV playback session or Android output backend.


### Epoch-safe processing sessions

The native session worker now owns a source, validated processing pipeline and bounded SPSC producer. A shared atomic session epoch rejects stale work before source reads, after source reads and before queue publication; cancellation is checked at the same boundaries. Queue capacity is preflighted before consuming source frames, and the worker sizes chunks to the available bounded queue capacity. End-of-stream is finalized through the processing pipeline so pending FIR output is drained before the session reports completion. The worker is producer-thread code only; it does not perform blocking source I/O or processing on the render callback. Android output integration, hardware route negotiation and production-player replacement remain separate verification gates.
