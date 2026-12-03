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

## Expanded reference set — 2026-12-04

This section records the additional repositories supplied for PAC evaluation. Duplicate URLs have been collapsed. Inclusion is not an endorsement, dependency decision or claim that the repository's advertised features have been independently verified.

### Android output and USB DAC transport

| Reference | Evaluation focus | Current disposition |
|---|---|---|
| [usbdac](https://github.com/johnneerdael/usbdac) | Rust USB DAC transport, PCM/DoP/native-DSD separation, capability reporting, USB ownership and clock handling | Highest-priority candidate for a pinned technical and licence evaluation; do not integrate before reviewing exact revision and API |
| [libusbdac](https://github.com/ostrichbat2k/libusbdac) | Android USB Audio Class descriptor parsing, interface lifecycle and streaming boundaries | Study descriptor/ownership design; its README describes DSD descriptor discovery without a completed DSD playback path |
| [BitPerfect Android DAC](https://github.com/AnnChongS/BitPerfect-Android-DAC) | Android bit-perfect USB output behavior and device integration | Read-only comparison; validate claims against Android API behavior and hardware |
| [UsbAudioBridge](https://github.com/Flopster101/UsbAudioBridge) | Android USB gadget-mode experiments | Not a host-side USB DAC backend; do not use as PAC's external-DAC transport |
| [AAudio topic](https://github.com/topics/aaudio) | Native Android audio examples and implementation patterns | Discover candidates; topic membership is not evidence of quality or maintenance |
| [Google Oboe](https://github.com/google/oboe) | Android low-latency PCM output, stream lifecycle, sharing mode and device routing | Evaluate as a separate Android-managed PCM backend; exclusive mode is not direct USB or proof of bit-perfect delivery |
| [AQLoss](https://github.com/nokarin-dev/aqloss) | Rust playback/output architecture and format-policy comparison | Candidate for focused source and test review |
| [Flick](https://github.com/moss-apps/Flick) | Flutter/Rust player architecture, decoder separation, USB and DSP integration | Continue architecture review; do not copy code or generated bindings |
| [Timbre](https://github.com/sksalapur/Timbre) | Signal-path telemetry, route state, output diagnostics and playback continuity | Use as a UX/diagnostic reference; preserve PAC's independent implementation |
| [Decent Player](https://github.com/Ma145/decent-player) | Android player and USB output separation | Candidate for targeted review |
| [Compás Player](https://github.com/Starnished66/compas-player) | Android playback architecture and output integration | Candidate for targeted review |

### Playback engines and player behavior

| Reference | Evaluation focus |
|---|---|
| [piCorePlayer](https://github.com/piCorePlayer) | Dedicated audio appliance architecture, service lifecycle and output configuration |
| [Symphony](https://github.com/zyrouge/symphony) | Player architecture, library/queue behavior and playback UX |
| [Transient](https://github.com/adssaketh/Transient) | Player architecture and playback controls |
| [Playdepth Music](https://github.com/daoquan1002/playdepth-music) | Playback and library UX |
| [Trossa](https://github.com/yukaatsu/tsrossa) | Playback implementation and audio pipeline patterns |
| [flutter_audio_fx](https://pub.dev/packages/flutter_audio_fx) | Flutter-facing audio-effects integration; DSP must remain opt-in and must declare that output is no longer bit-perfect |
| [JamesDSPManager](https://github.com/ShadoV90/JamesDSPManager/tree/tests) | DSP control and effect-management UX; not a reference for PAC's bit-perfect path |

### Apple platform references

| Reference | Evaluation focus | PAC disposition |
|---|---|---|
| [Crest](https://github.com/Jond-ie/crest) | iOS hi-res playback and output behavior | Candidate for Apple platform review |
| [SFBAudioEngine](https://github.com/sbooth/SFBAudioEngine) | Native Apple decoding/playback abstractions and format handling | High-priority architecture reference for an eventual iOS backend |
| [AudioKit](https://github.com/AudioKit/AudioKit) | Apple audio graph, DSP and realtime processing | Evaluate for optional DSP/graph capabilities, not as an Android backend |

### Normative platform boundary

- Android Oboe/AAudio is a low-latency Android-managed output option. It does not replace a USB Audio Class host transport and does not by itself establish a bit-perfect signal path.
- Android USB host output must be designed around USB Audio Class descriptors, interface/alternate-setting ownership, endpoint service intervals, clock selection/feedback, isochronous transfer completion, detach and permission revocation.
- DoP remains DSD payload framed inside PCM samples. Native DSD is a separate USB transport mode and must have independent negotiation and hardware evidence.
- iOS requires a native Apple output backend based on supported Apple audio APIs. Do not attempt to reuse Android AudioTrack, AAudio or Oboe as the iOS backend.
- DSP/effects must be a distinct opt-in processing stage. The UI must stop describing the path as bit-perfect whenever sample values or format are modified.

### Updated PAC evaluation order

1. **usbdac:** inspect exact current revision, workspace members, Android integration, transport modes, tests, device matrix, licence and dependency graph. Produce a written adopt/adapt/reject decision before adding a dependency.
2. **libusbdac and Flick:** compare USB ownership, descriptor parsing, route lifecycle, clocking, transfer scheduling and recovery against the PAC transport requirements. Use only independently implemented code.
3. **Oboe/AAudio:** prototype and benchmark a separate managed PCM backend against AudioTrack on supported Android versions. Record actual sharing mode, format, sample rate, route, underruns, latency and fallback reason.
4. **Timbre and player references:** compare signal-path diagnostics, queue continuity, route-change UX and playback state handling. Avoid importing unrelated UI or DSP features into the realtime core.
5. **SFBAudioEngine, Crest and AudioKit:** design an independent iOS backend and optional DSP layer only after the Android backend contract is stable.
6. **Remaining players:** review only for a concrete unanswered design question; do not add dependencies merely because they appear in the reference list.

### Evidence status

The expanded list is an evaluation register, not a completed audit of every repository. The prior static study of Flick, Mornye, Timbre and miniaudio_player remains the only broader source review recorded above. The current PAC code inspection confirms that the Rust SPSC worker/queue is tested but is not yet the production renderer: the Android playback session still reads the JNI decoder on its Kotlin worker and writes directly to AudioTrack. This production integration gap remains a priority before introducing another output backend.

No code from these references is copied into PAC. Every dependency candidate requires a version-pinned source review, SPDX/licence and notice review, native build/ABI review, security/maintenance review, and an explicit replacement/fallback strategy.

## Focused source review — usbdac (2026-12-04)

The current public johnneerdael/usbdac tree was inspected at the repository revision linked from its current README. This is a static review of its README, workspace manifest, SDK architecture/integration documents, output selector, transport and USB handoff references. It is not an independent hardware test of the upstream project.

### Architecture worth learning from

The upstream design exposes one application-facing PCM output contract while keeping transport-specific ownership behind it:

- OutputSelector returns a ready output plus a structured decision. The decision records the selected route, the guarantee level, and why higher-priority routes were not selected.
- The documented route order is direct USB, Android-managed bit-perfect mixer output, exclusive AAudio, then ordinary Android output. The selector is a pre-playback decision, not a per-buffer or render-callback operation.
- The output contract distinguishes direct USB, managed AudioTrack and AAudio exclusive. A common PcmOutput does not erase the additional controls or guarantees available only on a selected direct-USB session.
- The documentation distinguishes library-verified transport, a platform-requested mode, exclusive mode granted but unverifiable, and ordinary output with no bit-perfect guarantee.
- The USB transport reports loss, clock and payload evidence. Its bit-perfect result is not simply a boolean copied from a user setting.
- The USB stream has explicit ring capacity, transfer depth, feedback/clock pacing and loss accounting. The README describes adaptive transfer depth and explicit/implicit feedback paths.
- Device selection and interface ownership are explicit. The Android sample keeps the UsbDeviceConnection alive while the native DAC session owns claimed interfaces; teardown must release interfaces and hand ownership back in a controlled order.
- Route changes are not performed in the middle of an active stream. The documented handoff drains and retires the old output before opening the next one, retaining playback position and cleanup ownership.
- The project treats startup hardware volume as a safety concern and documents restoring/handing back volume state on close.

### Important evidence boundary

The current upstream README reports 166 exact-format playback cases across eight DACs, including PCM, DoP and native DSD, with no reported underruns or lost frames. This is an upstream-published result, not a result reproduced by PocketLink. The same README explicitly says implicit-feedback and UAC3/BADD paths have not yet run on a physical DAC. PAC must retain its own hardware test records and must not inherit upstream pass claims.

### Licence and provenance

The current usbdac workspace manifest declares GPL-3.0-only. Its NOTICE states that the project is derived from the direct USB DAC output driver of Flick, which is identified there as MIT-licensed. PAC's Rust crate currently declares GPL-3.0-only, but this does not remove the need to review exact files, third-party notices, generated artifacts, native dependencies and distribution obligations before any future dependency decision.

The fact that usbdac is derived from Flick also means these two references are not independent implementations of every USB transport design. Compare their evolution and documentation, but do not count matching design details as independent corroboration.

### PAC decisions from this review

1. Keep PAC's own PcmOutputBackend and Rust processing/session model. Do not import the upstream selector, transport or generated JNI bindings.
2. Add a PAC-owned OutputDecision model that distinguishes route, requested mode, selected mode, guarantee/evidence level, fallback reason and whether conversion occurred.
3. Separate route selection from stream rendering. Select and prepare an output before playback; never enumerate DACs, request permission or negotiate clocks from the render worker.
4. Add an explicit output handoff state machine: stop accepting source data, drain or discard according to the transition policy, retire the old output, release USB ownership, open the replacement, rebuild the format plan and resume at the preserved media position.
5. Keep source fidelity and transport verification as separate evidence dimensions. A byte-exact source-to-output conversion does not prove USB packet delivery; verified USB payload does not prove DAC decoding or analog output.
6. Treat clock lock, feedback freshness, lost frames, underruns, payload verification, hardware volume and cleanup/hand-back as first-class diagnostic fields.
7. Reimplement these behaviors from public USB Audio Class specifications and Android APIs. No upstream source, snippets, tests, fixtures, generated bindings or project-specific algorithms are copied.

The next PAC implementation milestone remains the production output scheduler and output-state/route contract. Direct USB work should begin only after that contract has explicit ownership, cancellation, drain, failure and handoff semantics.
