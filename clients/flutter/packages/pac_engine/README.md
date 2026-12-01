# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

PAC is PocketLink's independent native audio-core project. Its Rust decoder and Android playback scaffold are being validated separately from the production player. The existing MPV playback path remains the production fallback until PAC reaches playback parity and passes physical-device validation.

## Current implementation

- Validated signed little-endian PCM contracts: S16, packed S24 and S32; mono, stereo, 5.1 and 7.1 layouts are represented in the Rust contract.
- Session-scoped output lifecycle contracts and monotonically increasing session IDs.
- Fixed-capacity SPSC byte queue using rtrb; transfers avoid queue-side allocations.
- Specialized RIFF/WAVE PCM reader and seekable reader for S16, packed S24 and S32 integer PCM, with structural validation.
- Specialized AIFF integer PCM reader.
- Symphonia 0.6.1 decoder adapter for enabled AAC-LC, ADPCM, ALAC, FLAC, MP3, PCM and Vorbis codec families and enabled WAV, AIFF, OGG and ISO/MP4 containers. Opus uses the separate Symphonia Opus adapter; WavPack uses the BSD-licensed native libwavpack adapter.
- Symphonia adapter accepts positioned mono/stereo, emits S32LE PCM, and treats missing duration metadata as unknown. Integer samples are extended to 32-bit; floating samples are quantized.
- Capability-based RAW, Adaptive and Custom format planning. RAW rejects conversion; Adaptive preserves the source format when supported and otherwise makes conversions explicit; Custom requires explicit permission for each conversion.
- Integer PCM decode/encode conversion, saturation and clipping reporting, and opt-in deterministic TPDF dither.
- Stateful bounded polyphase sinc resampling with chunk continuity, anti-alias cutoff for downsampling, and end-of-stream tail draining.
- DSF and DSDIFF/DFF container parsing, including uncompressed DSD payload layout, DST frame extraction, frame-rate checks and optional DSDIFF DSTC CRC metadata. DSDIFF also has a seekable bounded-memory reader that indexes DST frames and reads DSD/DST payload chunks into caller-owned buffers, plus a sequential DSD/DST-to-PCM reader. DSF has a seekable channel-block reader and sequential DSD-to-PCM path with LSB-first bit reversal and partial final-byte handling.
- DSD-to-PCM FIR conversion for uncompressed DSD, plus a bounded streaming converter for decoded DSD chunks.
- DST frame decoding with bounded one-frame scratch storage, optional decoded-frame CRC verification, and incremental DST-to-PCM streaming. Current end-to-end DST tests use synthetic plain/uncompressed DST frames; real arithmetic-coded compressed DST fixture interoperability is not yet validated.
- Bounded producer-worker processing pipeline, source reader, SPSC queue and session epoch/cancellation checks. Queue backpressure is preflighted before source consumption, and stale workers are prevented from publishing.
- Streaming reader entry points accept seekable media readers without requiring whole-file loading. The byte-slice convenience entry point may copy compressed input into memory.
- Monkey's Audio (APE) uses the MIT OR Apache-2.0 pure-Rust ape-decoder 0.3.2 through a bounded frame-at-a-time PAC source. Standard little-endian integer mono/stereo is supported for 8/16/24/32-bit files; 8-bit unsigned PCM is expanded to S16, while 16/24/32-bit source precision is preserved. Sample-level seeking is supported. Floating-point, big-endian, signed-8-bit and multichannel APE variants are rejected explicitly.
- WavPack decoding uses the BSD-3-Clause libwavpack 5.6.0 C library through a locally patched wavpack-rs 0.4.0 wrapper; the Android patch only corrects C ABI pointer types for binary tag APIs. through the wavpack 0.4.0 Rust wrapper, a bounded seekable reader, fixed 4,096-frame scratch buffer and S32LE output. Integer PCM is decoded without reducing source precision. DSD-flagged WavPack streams are read as native interleaved DSD bytes and converted by PAC's streaming FIR to PCM, capped at 176.4 kHz for Android output compatibility; a generated DSD64 fixture covers this path, while external real-world DSD fixture validation remains pending. Floating-point and hybrid streams without their .wvc correction data are rejected, as are unknown channel masks. Native DSD and DoP output are not provided.
- The Rust WavPack source can decode 5.1/7.1 layouts. The lower-level PacAndroidAudioTrackBackend can configure multichannel output, but the standalone PacPlaybackSession still uses the mono/stereo PacAudioTrackOutput; the multichannel backend is not connected to that session. DSF, DSDIFF and WavPack DSD-to-PCM playback remain sequential and do not support seeking yet; integer WavPack PCM seeking is implemented.
- The native PAC playback session and AudioTrack output are instrumented and unit-tested, but are not connected to the production Flutter `PersistentAudioPlayer`; MPV remains the production playback engine until that integration is completed.
- Android JNI decoder bridge is implemented and the Rust shared library is built for Android ARM64. Native reads write decoded PCM into caller-owned direct ByteBuffers; PCM does not cross the Flutter/Dart boundary. The JNI bridge dispatches APE to its frame-streaming decoder, DSF and DSDIFF/DFF to their bounded DSD/DST-to-PCM readers, and WavPack to the bounded libwavpack reader.
- Android descriptor source adapter accepts seekable ParcelFileDescriptor and AssetFileDescriptor inputs. AssetFileDescriptor start offset and declared length are enforced in native code, including bounded seeks.
- Kotlin playback session connects the native decoder to Android AudioTrack and covers play, pause, resume, seek, stop, completion and failure cleanup. Android AudioTrack uses native S16 and, on API 31+, packed S24/S32; Android 11 converts S24/S32 to PCM_FLOAT without reducing the decoder's source precision before the output conversion.
- Android tests cover local WAV decode/seek, descriptor-bounded decode/seek, non-seekable descriptor rejection, output lifecycle and active-seek cancellation.

## Not yet production-integrated or verified

PAC is **not yet a production playback replacement**. The Android JNI decoder and AudioTrack playback session are present, but the current Kotlin session is a validation path—not the final PAC runtime. In particular:

- The Kotlin playback session currently connects Symphonia and sequential DSF/DSDIFF decoder PCM directly to AudioTrack; it does not yet execute the Rust format planner, DSP pipeline, SPSC queue or producer-worker graph.
- DSF and DSDIFF/DFF are exposed through JNI for sequential mono/stereo PCM playback, but seeking and multichannel channel-order mapping are not implemented. DSF support is for uncompressed DSD; DSF DST compression is not supported.
- No Flutter playback-control bridge routes the existing production queue/player API through PAC. MPV remains the production engine.
- Production scheduler ownership, route changes, transactional backend handoff and recovery remain incomplete.
- PAC does not yet have full audio-focus, foreground/background playback, notification/MediaSession and interruption parity with the current player.
- Hardware and USB DAC output verification is not complete; no direct USB/UAC transport is implemented.
- End-to-end codec, seek, gapless, queue, recovery and sustained playback tests on physical Android devices remain required.
- Objective output-path verification is required before any bit-perfect or hardware-specific claims.

The current Symphonia adapter is mono/stereo only. Specialized WAV/AIFF readers support their documented integer layouts and encodings; they do not imply support for every WAV variant (including RF64, IEEE-float, unsigned 8-bit PCM or 24-valid-bit samples in 32-bit containers).

## Data flow and boundary

PCM remains in native memory. Flutter/Dart should carry playback commands, control metadata and state events only—not PCM frame payloads through platform channels. Source reading, decode, processing and queue publication belong to producer workers; the eventual render callback must not perform blocking I/O, decoding or allocation.

## Validation

Run from the Rust crate directory or with these commands:

```sh
cargo test --manifest-path rust/Cargo.toml
cargo clippy --all-targets --manifest-path rust/Cargo.toml -- -D warnings
```

CI also builds the PAC native Android library, checks the Android ARM64 target, runs Kotlin native unit tests and runs Android instrumentation tests. A successful cross-target build or emulator test does not establish physical-device output quality or USB DAC signal-path verification.

## References and licensing

PAC uses independent implementation work. Reference-project study is documented in [PAC Reference Study](../../../../docs/PAC_REFERENCE_STUDY.md); architecture and milestone goals are in [PAC Engine Independent Architecture Blueprint](../../../../docs/PAC_ENGINE_BLUEPRINT.md). Third-party licensing is tracked in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Symphonia 0.6.1 is pinned and MPL-2.0; the project notice and license copy are maintained with the crate. rtrb is MIT OR Apache-2.0.

**Developed by Augztn.**
