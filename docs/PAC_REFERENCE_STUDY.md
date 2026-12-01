# PAC Reference Study — Independent Design Notes

**Engine:** PocketLink Audio Core (PAC)  
**Developer:** Augztn  
**Study date:** 2026-11-30

## Method and evidence boundary

This pass used read-only inspection of public GitHub source trees, manifests, READMEs and licence files for the four reference projects supplied during PAC planning. It was a static source review. The REA workflow skill was consulted, but an installed REA CLI/provider session was not available in this execution environment; therefore this document does not claim REA-generated binary or runtime findings. No target APKs were acquired or dynamically instrumented in this pass.

Reference sources:
- https://github.com/moss-apps/Flick
- https://github.com/mornyeapp/Mornye
- https://github.com/sksalapur/Timbre
- https://pub.dev/packages/miniaudio_player

## Findings by project

### Flick

Public project documentation describes a Flutter frontend with a Rust backend using Symphonia, rusb, CPAL/Oboe and flutter_rust_bridge. The README advertises USB UAC2 PCM, native DSD/DoP, DAP hi-res output, DSP, gapless playback and Android framework fallback.

Inspected source locations include rust/Cargo.toml, rust/src/audio/decoder.rs, rust/src/audio/source.rs, rust/src/audio/engine.rs, rust/src/audio/manager.rs, rust/src/uac2/android_direct.rs, rust/src/api/audio_api.rs and rust/src/lib.rs.

Useful design observations:
- Separate source decoding, PCM buffering, render engine, device manager and USB transport rather than coupling everything to the UI.
- Native Android USB permission/interface ownership is handed into Rust through a narrow descriptor/interface boundary.
- USB transport must track clock negotiation, isochronous completion, stream loss and teardown.
- The top-level project is MIT, but vendored components have independent licences. The inspected Cargo manifest enables SoundTouch in the native_audio feature; the bundled SoundTouch source has LGPL-2.1 obligations. Other bundled components include CPAL (Apache-2.0), Opus (BSD-3-Clause) and WavPack (BSD-3-Clause).

PAC decision: use these as behavioral and systems-design references only. Do not copy Flick source or generated bindings. PAC must have its own source adapters, PCM model, session scheduler, USB descriptor/clock planner and output lifecycle. The full upstream dependency/licence graph is not inherited.

### Mornye

Public README describes a Flutter/Dart UI, Rust backend and thin Android/iOS bridges. Feature claims include USB bit-perfect playback on Android 14+, AAudio exclusive output for DAPs, direct USB with native DSD, ReplayGain, local library, and network sources including SMB, WebDAV, HTTP(S) and Subsonic/OpenSubsonic.

Useful design observations:
- Source adapters should cover local and remote sources without mixing network protocol handling into decoders.
- Capability reporting must be platform/API-aware; the same output route is not available on every Android release.
- DSP/loudness and direct output need explicit separation.
- Extension-based metadata and lyrics discovery is a product layer, not a real-time audio-engine responsibility.

Licence observation: the repository root licence inspected in this pass is LGPL-3.0. PAC will not copy Mornye implementation code.

### Timbre

Public README describes a Media3-based Android player with a userspace USB output effort, lossless source resolution, route/codec telemetry and a detailed signal-path inspector. Its documented Bluetooth messaging distinguishes lossy Bluetooth framework paths from direct USB output. The README also describes fixes for route-change feedback loops, queue lookahead and stream continuity.

Useful design observations:
- Treat Bluetooth codec state, Android framework output and USB direct output as different route classes with distinct evidence.
- Avoid recursive route-observer/service feedback loops; use a single route-state owner and debounced events.
- Queue lookahead and artwork prefetch need independent bandwidth scheduling so they do not starve audio source resolution.
- Lossless source selection should expose fallback reason and wait policy rather than silently downgrade.

Licence observation: the repository root licence inspected in this pass is GPL-3.0. PAC will not copy Timbre or its BitChord-derived code.

### miniaudio_player

The pub.dev package is a Flutter-facing miniaudio wrapper. It is useful as a reference for a compact native engine embedding, decoder/output API and Dart/native control boundary. Package-level documentation is not sufficient evidence of Android userspace USB UAC isochronous transport or bit-perfect delivery.

Licence observation: package metadata identifies MIT. PAC will not copy its implementation; any future use of the upstream miniaudio library itself would be a separate dependency and licence review.

### mpv — audio-output and playback-core reference

Source reviewed: https://github.com/mpv-player/mpv (master), with static inspection of `audio/out/ao.c`, `audio/out/ao_audiotrack.c`, `audio/out/internal.h`, `audio/out/buffer.c`, `audio/format.c` and `player/audio.c`.

Useful engineering patterns identified:

- **Output probing and negotiation:** mpv tries eligible output drivers in a defined order. A driver can reject a requested format or negotiate a supported format and report the actual result. A forced device selection is treated differently from automatic probing; a forced route failure is not silently disguised as success.
- **One output contract across drivers:** push-style outputs and callback/pull-style outputs share a common lifecycle and state contract. The core owns buffering and synchronization while the driver owns device-specific behavior.
- **Bounded output queue and worker:** the push path uses an asynchronous queue and a dedicated refill thread. Writes are bounded by device-reported free space; the core tracks pending frames instead of assuming a whole block was consumed at once.
- **Real output state:** drivers report free samples, queued samples, delay and whether the device is actually playing. Android AudioTrack support also obtains playback timestamps/head position and latency rather than treating successful writes as proof that samples reached the listener.
- **Explicit lifecycle and recovery:** pause, reset, start and uninitialization have defined semantics. Device hotplug/reload is represented as an event that causes the core to recreate the output path, rather than allowing a stale output object to continue.
- **Underrun is not EOF:** the output layer distinguishes a temporary lack of queued samples from end-of-stream and wakes the owning playback state machine when playback stops unexpectedly.
- **Format conversion is scored:** conversion selection accounts for precision loss and incompatible representations; conversion is not treated as a generic fallback with no quality cost.

PAC adoption decisions:

1. Keep the source format immutable and introduce a separate negotiated output format. The negotiation result must include the actual sample rate, encoding, channel layout, buffer geometry and conversion requirements.
2. Build the Rust processing pipeline from that exact source-to-output plan. Never let AudioTrack silently choose a different format behind the pipeline's back.
3. Add a PAC output-state contract for queued/free frames, playback head/timestamp, latency and playing/underrun state. Use it for a PAC clock only after Android measurements are validated; until then MPV remains the queue/timeline shadow.
4. Move production rendering toward a bounded producer queue plus a dedicated output consumer. The current Kotlin worker reads the decoder and writes AudioTrack serially; the Rust SPSC primitive is not yet the production transport.
5. Model output pause/reset/recreate and route-change events explicitly. A route change must invalidate queued data and rebuild the output/pipeline contract under a new session generation.
6. Distinguish decoder EOF, temporary starvation, AudioTrack write failure and dead output device in session events and diagnostics.
7. Preserve a strict quality policy: try exact source-format output first; only select a conversion when the selected PAC mode permits it and the resulting pipeline is rebuilt for the negotiated format.

Licence boundary: the mpv repository identifies GPL-2.0 and LGPL-2.1 licensing; its README states the default is GPLv2-or-later, or LGPLv2.1-or-later when built with `-Dgpl=false`. This review is architectural only. No mpv source, snippets, generated bindings or project-specific algorithms are copied into PAC. Any future dependency on mpv or one of its components requires a separate version-specific licence and distribution review.

## Cross-project conclusions

1. The differentiator is not a long feature checklist. It is a correct ownership model: source I/O, decoding, DSP, clocking, transport and UI state must not compete for real-time responsibilities.
2. USB direct output needs a formal state machine and clock/endpoint model. Treating it as a byte sink is insufficient.
3. Android-managed output is a necessary fallback but cannot be presented as hardware bit-perfect.
4. DSP must declare its effect on samples and format; a Float32 intermediate is not proof of integer source preservation.
5. Quality reporting needs evidence levels and explicit unknown states.
6. Stream stability requires bounded buffering, backpressure, cancellation, epoch-based stale callback rejection and route recovery tests.
7. DSD, DoP, PCM, gapless, crossfade, DSP and remote streaming should be separately gated capabilities.
8. Physical DAC/controller diversity must be part of release qualification, not an afterthought.

## Clean implementation boundary

PAC will be written as a new implementation. Do not copy source files, snippets, generated bindings, assets, user interface, documentation prose or project-specific algorithms. Use public protocol specifications, Android API documentation, USB Audio Class specifications, and observable behavior as normative inputs. Keep this file as a record of design inspiration and technical risks, not as a source-code extraction map.

Before a future dependency is added, review its exact version, transitive graph, Android native build behavior, SPDX licence, notices, ABI footprint, maintenance status and replacement path. Generate a release SBOM from the exact lockfile and shipped native artifacts.

## What this study has not established

- It has not independently verified all README feature claims on physical hardware.
- It has not measured latency, jitter, CPU, memory, power, underrun rate or output fidelity for any reference app.
- It has not inspected release APK native binaries or run REA providers against them.
- It has not established that any advertised maximum DAC format is actually negotiated or active on a particular phone.
- It does not establish that PAC is currently better than any reference engine.

These are explicit future benchmark and validation tasks.