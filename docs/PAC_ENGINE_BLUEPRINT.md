# PAC Engine — Independent Architecture Blueprint

**Product:** PocketLink Audio Core (PAC)  
**Engine name:** PAC Engine  
**Developer:** Augztn  
**Status:** Architecture baseline; PAC is partially production-integrated but not yet playback-complete or physically validated.

## Mission

Build an original, native-first Android audio engine for PocketLink. Study public implementations for engineering lessons, but write PAC's implementation independently. Do not copy source files, code, UI, assets, branding, or generated bindings from reference projects. Publicly documented protocols and observable platform behavior may inform the design. Maintain provenance for every design decision.

“Better than every engine” is not a testable acceptance criterion. PAC will target measurable advantages: reliable device recovery, transparent signal-path reporting, bounded real-time behavior, low glitch rate, source-format preservation where hardware permits, broad decoder coverage, and predictable resource use. Compare those claims against named baselines with repeatable tests; do not claim universal superiority without evidence.

## Study scope and lessons

- Flick — Rust decoder/render engine, native Android output and USB UAC path, DSD/DoP, DSP, gapless and library integration.
- Mornye — Rust backend with Android/iOS bridges, USB/hi-res output, network sources (SMB, WebDAV, HTTP and Subsonic), ReplayGain, library and extension architecture.
- Timbre — Android/Media3 and userspace USB experimentation, explicit Bluetooth-vs-USB signal-path messaging, source priority and stream continuity work.
- miniaudio_player — miniaudio-based playback, codec/stream/DSP and native output API surface; useful comparison for embedding and control boundaries, not proof of direct USB UAC.

Lessons to adopt as design principles:
1. Native decode/render/output avoids PCM copies through Dart and reduces scheduling jitter.
2. Direct USB is a complete device lifecycle and clocking problem, not simply writing bytes to a file descriptor.
3. Format negotiation includes encoding, sample rate, channel layout, endpoint alternate setting, packet capacity and clock state.
4. Queue lookahead and bounded prefetch improve transitions, but audio bandwidth and artwork/network work need separate resource budgets.
5. Route changes and Bluetooth codec reporting need one source of truth to prevent recursive event loops and false quality labels.
6. Gapless, crossfade, DSP, DSD, remote streaming and USB must be independently testable subsystems.
7. Real hardware coverage is essential. A successful compile or DAC advertised maximum does not prove active output format.

These are architectural observations, not code reuse. PAC will implement its own modules, data structures, APIs, tests and documentation.

## Core architecture

PocketLink Flutter UI / Queue / Lyrics / MediaSession / Notifications
                         |
                  PAC command adapter
                         |
             Native session coordinator
        (track epochs, state machine, cancellation)
                         |
        +----------------+----------------+
        |                |                |
   Source layer      Decoder graph    Metadata/probe
        |                |
   HTTP(S), SAF,     Native PCM blocks
   local, SMB*            |
                    DSP graph (optional)
                         |
                Format/clock planner
                         |
              Bounded native audio queue
                         |
                 Output scheduler
             /           |            \
       Android API    USB UAC       DSD transport
       AudioTrack     1/2 PCM       DoP/native
             \           |            /
                 Route manager
                         |
                Output telemetry

* SMB and other remote protocols are enabled only when a supported source adapter is implemented and tested.

### 1. Session coordinator

Owns one playback session and serializes lifecycle commands. Every track transition receives a monotonically increasing epoch/generation. Late decoder, network or USB callbacks from an older epoch are discarded. Commands are idempotent where possible. States: idle → resolving → preparing → ready → playing ↔ paused → stopping → idle; errors transition through recovery or terminal failure.

Queue ordering, repeat/shuffle policy, lyrics presentation, MediaSession and notifications remain in PocketLink. PAC receives the current item and preloaded next-item handles; it does not become a second queue authority.

Current Rust foundation: `PcmSessionEpoch` is a shared atomic generation guard. `PcmProcessingWorker` owns one `PcmSource`, one validated `PcmProcessingPipeline` and one bounded SPSC producer. It checks cancellation and epoch identity before source reads, after reads and before publishing output; it sizes bounded chunks against available queue capacity before consuming source frames; and it finalizes the processing pipeline to drain pending FIR output. It rejects queue configurations too small for progress or final drain. Sources with unknown duration are read until they return EOF rather than being treated as empty because their frame count is unknown. This remains a tested worker primitive, not yet a spawned production scheduler. The production JNI decoder handle now executes a validated RAW format plan through `PcmProcessingPipeline` on the Kotlin playback worker; the SPSC worker/queue graph is not yet the production scheduler. Source reads are synchronous on the caller's worker thread and cannot be interrupted mid-read by the current cancellation token.

### 2. Source adapters

A source adapter returns a seekable or explicitly non-seekable byte source plus length, MIME/container hints, headers/credentials, Range capability and cancellation. Initial adapters: local file descriptor/SAF URI and authenticated HTTP(S) with Range support. Do not log authorization headers or signed URLs. Remote protocols are separate adapters, never hidden inside the decoder.

Network buffering uses bounded byte windows, read-ahead, retry budgets and cancellation. It must not stall the render thread. A source that cannot seek reports that capability rather than pretending seek is supported.

### 3. Decoder registry

Container/codec probing is separate from decoder instances. Decoder output declares the actual decoded format and timestamps.

Current implementation: specialized signature-based readers open RIFF/WAVE integer PCM (S16, packed S24, S32) and uncompressed AIFF integer PCM (S16, packed S24, S32), preserving those source representations and converting AIFF big-endian samples to PAC little-endian PCM. A Symphonia 0.6.1 adapter now supplies FLAC, MP3, AAC-LC, ALAC, Vorbis, ADPCM and PCM decoding, with WAV, AIFF, OGG and ISO/MP4 container features enabled. AAC-LC and ALAC are enabled for MP4/M4A. The Symphonia adapter currently supports mono/stereo and normalizes decoded samples to signed 32-bit little-endian PCM; integer inputs are extended to 32-bit, while floating-point decoder outputs are quantized to signed 32-bit. `open_audio_reader` accepts a seekable `MediaSource` and streams packets without loading the whole source. The byte-slice convenience registry copies Symphonia-backed input into owned memory. Dedicated adapters now cover APE, WavPack integer PCM, WavPack DSD-to-PCM, DSF, DSDIFF/DFF and DST. DSF/DSDIFF/WavPack DSD can also be framed as DoP when Android 14+ exposes an exact configured USB BIT_PERFECT mixer profile. Multichannel Symphonia output, float-preserving PCM, native DSD and a production SPSC scheduler remain unsupported. Symphonia is MPL-2.0 and PAC records the dependency/version and enabled feature set in THIRD_PARTY_NOTICES.md.

Decoder errors include unsupported codec/profile, corrupt packet, truncated stream, authentication failure and I/O timeout. Each decoder must support cancellation and bounded memory. Decoder threads never own the hardware output device.

### 4. PCM model and memory ownership

Replace loosely typed byte slices at subsystem boundaries with a validated format:
- sample representation (signed integer, float, packed integer, DSD payload),
- valid bits and container bits,
- sample rate,
- channel layout/mask (not just a channel count),
- interleaving/planar layout,
- byte order,
- frame count and timestamp domain.

All PCM blocks carry format identity and track epoch. Frame alignment and checked arithmetic are mandatory. Real-time paths use preallocated bounded buffers; no unbounded queues, blocking locks, file/network I/O, logging allocations or heap growth in the output callback.

Use a dedicated single-producer/single-consumer ring between decode/DSP and output when the ownership topology is SPSC. Other topologies must use a deliberately selected bounded queue. Buffer overflow policy is explicit; never silently overwrite audio. Underruns are counted and surfaced.

### 5. DSP graph

DSP is opt-in and represented as a graph with declared input/output formats and latency. Candidate nodes: parametric EQ, ReplayGain/preamp, limiter, crossfeed, convolution, resampler, channel mapper and crossfade. Each node declares whether it changes samples, bit depth, rate, channel layout and latency.

A true untouched path bypasses the graph, gain, dither, resampling, channel mapping and software volume. Do not call a float32 path bit-perfect. If a user enables sample-changing DSP, report the exact processing state and resulting output format.

### 6. Format and clock planner

Plan output before opening the backend. Inputs: decoded source format, requested mode, backend capabilities, active endpoint descriptor, negotiated alternate setting, endpoint service interval/packet capacity, clock source/range and Android API/device constraints.

Choose the source native PCM format when the output supports it. Otherwise select a documented conversion path and expose the reason. Do not upsample to a higher advertised DAC rate. Do not claim an Android AudioTrack request equals physical DAC output. Keep requested, accepted, active and verified output formats as separate fields.

For USB, support UAC1 and UAC2 through separately validated descriptor/clock paths. Handle asynchronous, adaptive and synchronous endpoint clock models explicitly. Re-negotiate after attach, detach, permission changes, interface reset and route loss. Device capability cache is keyed by stable descriptor identity and invalidated on firmware/route changes.

### 7. Output backends

- Android-managed backend: stable default/fallback using supported Android APIs. Reports framework-managed output and only the format Android exposes as accepted/active. On API 34+, a matching USB `AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT` profile can carry DoP-over-PCM without framework mixing, volume adjustment or effects; this is not a direct USB driver and does not provide native DSD.
- USB direct PCM backend: owns USB permission, interface claim/release, endpoint configuration, isochronous scheduling, clock negotiation, transfer completion and detach recovery. A dedicated transfer scheduler maintains target queue depth and never blocks decode.
- DSD backend: native DSD only when endpoint transport is proven; DoP only when DAC advertises and accepts relevant DoP mode. Distinguish DSD source decode, DoP packing and native DSD transport in telemetry.

Only one backend owns a physical output route at a time. Route handoff is transactional: pause/hold, drain or discard by policy, release old backend, negotiate new backend, prime buffers, resume at the correct media timestamp. Failure rolls back to a known safe backend or reports playback stopped.

### 8. Telemetry and truth model

Expose structured, timestamped diagnostics:
- source container/codec and decoded format,
- DSP nodes and whether they are active,
- requested/accepted/active/verified output format,
- backend and route identity,
- USB UAC version, endpoint and clock details when available,
- buffer occupancy, underruns, transfer errors and recovery count,
- resampling/remapping/volume/dither flags,
- evidence level and reason for every quality verdict.

Quality labels are evidence-based: Framework output, USB direct (format negotiated), Unverified hardware output, or Bit-exact verified. A bit-exact verdict requires source-to-endpoint proof that no sample-changing stage ran and that actual selected transport format is verified. If Android or hardware does not expose enough evidence, show unknown, not an invented value.

### 9. Reliability and performance

- Output callback/USB transfer completion must be real-time safe and bounded.
- All queues have hard capacity and occupancy metrics.
- No network, disk, UI, JNI allocation-heavy or metadata work on render thread.
- Every asynchronous operation is cancellable and tied to a session epoch.
- USB disconnect, app backgrounding, audio focus loss, permission denial, malformed descriptors, unsupported rates, short writes, transfer timeouts and clock drift have deterministic recovery behavior.
- Diagnostics are redacted by default; never include tokens, headers, signed URLs or private file paths.

## Initial measurable quality gates

These are targets to validate, not current performance claims:
- Zero PCM payload copies across the Flutter/Dart boundary.
- Zero unbounded audio queues.
- No blocking mutex, network or disk operation in render callback.
- No stale callback may mutate a newer track session.
- Deterministic tests for every state transition and failure path.
- Stress tests for rapid seek/skip, long streams, network jitter, repeated USB attach/detach and background/foreground cycles.
- Report underrun rate and recovery latency under fixed conditions; set numeric budgets after baseline measurements on the target Samsung device and at least two USB DAC/controller combinations.
- Gapless transition tests use sample/timestamp continuity, not subjective claims alone.
- Bit-perfect tests use loopback/capture or protocol-level evidence where available; UI labels alone are not evidence.

## Reference boundaries and provenance

No source code from Flick, Mornye, Timbre, miniaudio_player or BitChord is copied into PAC by this design. Their names are references only. The PAC implementation must be authored independently. Any future third-party dependency must have exact package/version/source URL, SPDX licence and notices, feature-level justification, Android ABI validation, SBOM entry and a replacement strategy.

## Build sequence

1. Implemented: pure-Rust PCM type model (signed LE 16/24-packed/32-bit, mono/stereo/5.1/7.1 channel order), frame validation and session epoch/state machine. CI runs native contract tests, strict Clippy and an Android ARM64 cross-target check; latest result must be verified before calling this gate green.
2. Implemented: fixed-capacity SPSC PCM byte queue using rtrb, with complete-frame writes, non-blocking reads into caller-owned buffers, overflow rejection and session-token validation. Queue tests cover bounded capacity and stale sessions.
3. Implemented source and decoder foundations: validated RIFF/WAVE and uncompressed AIFF integer PCM readers; a seekable streaming WAV reader; a pull-based PcmSource contract; Symphonia 0.6.1 decoding for the enabled FLAC, MP3, AAC-LC, ALAC, Vorbis, ADPCM and PCM features; a bounded source-to-pipeline worker with backpressure, cancellation, session epochs, FIR tail draining and unknown-duration EOF handling. The Symphonia adapter is mono/stereo and emits S32LE. Next: add real compressed-codec fixtures and validate decoder seeking, duration and packet behavior across each enabled codec; then add SAF/local-file and authenticated HTTP Range source adapters.
4. Next: build a PAC-owned Android FFI/native library and connect the Rust processing graph to the Android-managed output backend. Add device-level audio focus, background playback, interruption and route-change tests. Keep the MPV production player as fallback until parity is demonstrated.
5. Add a USB descriptor parser and negotiation model with fixture-driven UAC1/UAC2 tests before physical hardware.
6. Implement USB permission/interface/transfer lifecycle and isochronous scheduling, then run a hardware matrix.
7. Add an optional DSP graph with a guaranteed untouched RAW bypass.
8. Add DSD/DoP only after PCM direct transport is reliable and independently verified.
9. Integrate the PocketLink player adapter and run parity tests; MPV remains fallback until all gates pass.

## Current limitations

The repository currently contains a Rust PCM contract with explicit channel layouts, output-session epochs, a bounded SPSC PCM ring, strict WAV/AIFF integer readers, a streaming WAV reader, a Symphonia-backed compressed decoder adapter, a capability-driven format planner, integer PCM conversion, block and streaming resamplers, a bounded processing pipeline, and an epoch-safe producer worker. Unknown-duration streams are supported by reading to EOF. The Rust JNI decoder, RAW processing pipeline, Kotlin AudioTrack session and Flutter PersistentAudioPlayer are now connected for eligible Android local music queues. MPV remains the queue/position shadow and automatic fallback. The repository still lacks a spawned Rust SPSC playback scheduler, PAC-owned queue clock/gapless transitions, direct USB/UAC transport, native DSD output and a physically verified hardware signal path. This architecture remains the target for the work not yet implemented; production integration does not imply complete playback parity.

**Developed by Augztn — PocketLink Audio Core (PAC).**

## Capability-driven format planning contract

PAC treats four formats as separate facts: the decoded source format, the user's requested output policy, the backend's declared supported formats, and the format later accepted/active/verified by the output path. A plan is not an output claim.

The first Rust planner exposes three explicit policies:

- **RAW:** accept only an exact source-format match. If the backend cannot accept it, fail with a reason; do not silently resample, change encoding or remap channels.
- **Adaptive:** preserve the source format whenever possible. If it is unavailable, select a deterministic compatible backend format and list every required conversion. The initial planner may resample and/or convert the sample encoding, but it will not silently change channel layout.
- **Custom:** honor an explicit target only when the backend advertises it and the caller has allowed every required conversion.

The planner remains separate from execution, but the current `PcmProcessingPipeline` executes the supported validated transform list: unchanged byte copies for RAW and compatible plans; integer PCM decode to normalized Float64; optional stateful polyphase resampling; integer PCM encoding; and opt-in TPDF dither only for an explicit bit-depth reduction. Channel-layout changes remain rejected because a tested speaker-position mapper is not implemented. The production JNI decoder handle now executes this pipeline with a RAW-preserving plan before returning frames to Kotlin; the separate SPSC producer-worker scheduler remains a tested primitive and is not yet the production scheduler.

Adaptive selection is deterministic: it prefers preserving sample encoding, then the closest supported sample rate, with stable tie-breaks. This is a policy decision, not a claim that a numerically higher rate sounds better. No upsampling is performed merely because a DAC advertises a higher maximum rate.

Every plan exposes source format, target format and ordered transforms. Later session telemetry must separately report planned, negotiated, active and verified output formats. A RAW-preserved plan only means PAC scheduled no PCM format transforms; it does not prove Android mixer bypass or bit-exact physical DAC output.

## Capability and adaptation manager

The long-term capability manager is a registry of immutable capability snapshots, not a collection of device-name heuristics. A snapshot should include backend identity/version, supported PCM formats, channel layouts, route identity, USB descriptor/alternate-setting/clock constraints where relevant, and the evidence source plus timestamp. Route changes, USB detach/reattach, permission loss and device/firmware changes invalidate the affected snapshot.

The planner consumes a snapshot and a user policy; it does not open devices or mutate global playback state. Backend negotiation remains a separate transaction. This keeps policy deterministic and unit-testable while allowing Android AudioTrack, USB UAC1/UAC2 and future output transports to publish different capability models.

### Adaptation invariants

1. RAW is the default user policy and never means "best available conversion."
2. Adaptive conversion is explicit in the plan and in user-facing signal-path telemetry.
3. No format is reported as accepted, active or verified until the corresponding backend evidence exists.
4. Channel-layout changes, DSD/DoP transport, clock conversion and hardware volume are separate capabilities; they are not inferred from PCM rate/bit-depth support.
5. A backend capability claim must identify its source and evidence level; unknown capability is not treated as supported.
6. Capability snapshots are invalidated on route identity or device lifecycle changes.

## Resampler implementation baseline

The initial resampling primitive is a precomputed polyphase windowed-sinc FIR for interleaved Float32 PCM. Coefficients are generated once at construction; the block processor uses caller-owned buffers and performs no heap allocation. Downsampling lowers the normalized cutoff to the output Nyquist region, and per-output edge normalization preserves DC near block boundaries. Configuration bounds tap count and phase-table size. Filter look-ahead is reported in input frames and nanoseconds, separately from hardware output latency.

PAC now has both a block resampling primitive and a stateful streaming adapter. The streaming adapter preserves fractional phase and FIR history across chunks, uses bounded preallocated staging memory, rejects oversized chunks or insufficient output capacity without consuming input, and drains the final output-duration tail at end-of-stream. The owning session worker checks cancellation and session epochs between bounded calls. Resampling remains excluded from RAW mode and is used only when the validated output plan explicitly requests it.

## Stateful resampling execution contract

The streaming polyphase FIR adapter retains fractional phase and FIR history across input chunk boundaries. It preallocates a bounded staging buffer at construction, limits each input chunk, writes into caller-owned output memory, and does not consume input when output capacity is insufficient. The final input call explicitly drains the output-duration tail. Equal-rate processing bypasses filtering and is sample-exact.

The adapter is a native DSP primitive only. A session worker must check cancellation and session epoch between calls, and the format planner must explicitly authorize resampling before the adapter is inserted into the processing graph. It is not a render-callback API: source I/O, decoding, cancellation coordination and queue publication remain outside the real-time output callback.

## Integer PCM conversion and quantization

The integer PCM conversion stage supports signed little-endian 16-bit, packed 24-bit and 32-bit samples. Its normalized Float64 representation can round-trip all signed 32-bit integer values exactly when no processing or dither is applied. Encoding uses explicit nearest rounding and saturation, reports clipped samples, and offers opt-in TPDF dither with deterministic caller-owned PRNG state. Dither remains disabled by default and must never be silently inserted into RAW mode. This primitive is separate from the current Float32 resampler; any graph edge between them must explicitly declare the precision change.

## Unified PCM processing executor

The native `PcmProcessingPipeline` is the execution counterpart to the descriptive format planner. It validates that the transform list exactly matches source and output formats, rejects channel-layout changes, and executes only declared transforms. RAW and already-compatible Adaptive plans copy the original PCM bytes without decoding or quantization. Processed plans decode integer PCM to normalized Float64, convert to Float32 only for the polyphase resampler, retain streaming filter state across chunks, and encode to the negotiated output format. Optional TPDF dither is accepted only for an explicit reduction in integer bit depth.

The executor allocates bounded scratch memory at construction, exposes output-capacity preflight, and rejects oversized input or undersized output buffers before consuming a chunk. It runs on a producer/worker thread, not the real-time render callback. Session cancellation/epoch checks and bounded output-queue publication remain responsibilities of the owning session coordinator. This executor is wired into the production JNI read path for RAW plans. Adaptive/Custom conversion remains opt-in at the Rust API level and is not yet exposed by the Flutter player.
