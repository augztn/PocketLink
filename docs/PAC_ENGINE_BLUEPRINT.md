# PAC Engine — Independent Architecture Blueprint

**Product:** PocketLink Audio Core (PAC)  
**Engine name:** PAC Engine  
**Developer:** Augztn  
**Status:** Architecture baseline; implementation is incremental and not yet playback-complete.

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

### 2. Source adapters

A source adapter returns a seekable or explicitly non-seekable byte source plus length, MIME/container hints, headers/credentials, Range capability and cancellation. Initial adapters: local file descriptor/SAF URI and authenticated HTTP(S) with Range support. Do not log authorization headers or signed URLs. Remote protocols are separate adapters, never hidden inside the decoder.

Network buffering uses bounded byte windows, read-ahead, retry budgets and cancellation. It must not stall the render thread. A source that cannot seek reports that capability rather than pretending seek is supported.

### 3. Decoder registry

Container/codec probing is separate from decoder instances. Decoder output declares the actual decoded format and timestamps. Initial target codecs: FLAC, WAV/PCM, AIFF, MP3, AAC, ALAC, Opus, Vorbis and supported WavPack profiles, subject to licensing and Android ABI support. DSD containers (DSF/DFF/WavPack DSD) are a separate capability path; do not advertise native DSD merely because a parser recognizes the file.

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

- Android-managed backend: stable default/fallback using supported Android APIs. Reports framework-managed output and only the format Android exposes as accepted/active.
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

1. Implemented: pure-Rust PCM type model (signed LE 16/24-packed/32-bit, mono/stereo/5.1/7.1 channel order), frame validation and session epoch/state machine. CI validation pending for the latest change.
2. Implemented: fixed-capacity SPSC PCM byte queue using rtrb, with complete-frame writes, non-blocking reads into caller-owned buffers, overflow rejection and session-token validation. Queue tests are included; CI validation pending.
3. Implemented initial source milestones: zero-copy RIFF/WAVE PCM parser for signed 16/24-packed/32-bit data, including extensible channel masks and strict chunk/frame validation; pull-based PcmSource contract; seekable WavPcmReader with caller-buffer reads and frame-accurate seek. Deterministic parser/read/seek tests are included. A bounded producer-worker pump now transfers source frames into the SPSC queue, verifies session/format identity before reading, and handles backpressure without consuming frames. Deterministic pump/backpressure tests are included. An additional generic SeekableWavReader now supports Read + Seek inputs and streams PCM on demand using bounded metadata parsing, avoiding whole-track memory loading. Next: cancellation-aware local/SAF and HTTP source adapters, followed by codec adapters.
4. Build Android-managed backend through a PAC-owned FFI plugin and test audio focus/background lifecycle.
5. Add USB descriptor parser and negotiation model with fixture-driven tests before physical hardware.
6. Implement USB permission/interface/transfer lifecycle, then hardware matrix tests.
7. Add DSP graph and format-transparent bypass.
8. Add DSD/DoP only after PCM direct transport is reliable.
9. Integrate PocketLink player adapter and run parity tests; MPV remains fallback until all gates pass.

## Current limitations

The repository now has a Rust PCM contract with explicit channel layouts, output-session epochs, a bounded SPSC PCM ring, a zero-copy RIFF/WAVE PCM parser, a pull-based PcmSource contract implemented by a seekable in-memory WavPcmReader, a streaming SeekableWavReader for Read + Seek sources, and a producer-worker pump that applies queue backpressure without losing source frames, plus a Kotlin AudioTrack scaffold. The WAV reader validates metadata and borrows PCM payload bytes; it is not yet a general codec decoder or integrated playback source. The repository still lacks source cancellation/streaming adapters, a real-time render scheduler/callback, PAC FFI plugin, Rust-owned Android output backend, direct USB transport and verified hardware signal path. The queue is a transport primitive, not a complete render pipeline. This architecture is the target, not a claim that playback is operational.

**Developed by Augztn — PocketLink Audio Core (PAC).**