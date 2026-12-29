# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

PAC is PocketLink's native audio path for eligible local Android music queues. Flutter retains queue/UI ownership; Rust handles decoding, DSD conversion and the RAW processing plan; JNI writes PCM/DoP into direct buffers; Kotlin owns AudioTrack lifecycle. MPV remains the queue/position shadow and automatic fallback. PAC is integrated into production playback, but it is not yet a complete replacement for MPV or physically validated against USB DAC hardware.

## Current implementation

- Validated signed little-endian PCM contracts: S16, packed S24 and S32; mono, stereo, 5.1 and 7.1 layouts are represented in the Rust contract.
- Session-scoped output lifecycle contracts and monotonically increasing session IDs.
- Fixed-capacity SPSC byte queue using rtrb; transfers avoid queue-side allocations.
- Specialized RIFF/WAVE PCM reader and seekable reader for S16, packed S24 and S32 integer PCM, with structural validation.
- Specialized AIFF integer PCM reader.
- Symphonia 0.6.1 decoder adapter for enabled AAC-LC, ADPCM, ALAC, FLAC, MP3, PCM and Vorbis codec families and enabled WAV, AIFF, OGG and ISO/MP4 containers. Opus uses the separate Symphonia Opus adapter; WavPack uses the BSD-licensed native libwavpack adapter.
- Symphonia adapter accepts positioned mono/stereo, emits S32LE PCM, and treats missing duration metadata as unknown. Integer samples are extended to 32-bit; floating samples are quantized. PAC also reads bounded ReplayGain track/album gain tags from Symphonia metadata (track gain takes precedence).
- Capability-based RAW, Adaptive and Custom format planning. RAW rejects conversion; Adaptive preserves the source format when supported and otherwise makes conversions explicit; Custom requires explicit permission for each conversion.
- Integer PCM decode/encode conversion, saturation and clipping reporting, and opt-in deterministic TPDF dither.
- Stateful bounded polyphase sinc resampling with chunk continuity, anti-alias cutoff for downsampling, and end-of-stream tail draining.
- DSF and DSDIFF/DFF container parsing, including uncompressed DSD payload layout, DST frame extraction, frame-rate checks and optional DSDIFF DSTC CRC metadata. DSDIFF also has a seekable bounded-memory reader that indexes DST frames and reads DSD/DST payload chunks into caller-owned buffers, plus a sequential DSD/DST-to-PCM reader. DSF has a seekable channel-block reader and sequential DSD-to-PCM path with LSB-first bit reversal and partial final-byte handling.
- DSD-to-PCM FIR conversion for uncompressed DSD, plus a bounded streaming converter for decoded DSD chunks.
- DST frame decoding with bounded one-frame scratch storage, optional decoded-frame CRC verification, and incremental DST-to-PCM streaming. CI fetches the CC0 synthetic DST feature corpus at test time, decodes real arithmetic-coded compressed DST frames and compares PCM sample-for-sample against independently extracted uncompressed DSD references. The fixture is not copied into the repository.
- Bounded producer-worker processing pipeline, source reader, SPSC queue and session epoch/cancellation checks. Queue backpressure is preflighted before source consumption, and stale workers are prevented from publishing.
- Streaming reader entry points accept seekable media readers without requiring whole-file loading. The byte-slice convenience entry point may copy compressed input into memory.
- Monkey's Audio (APE) uses the MIT OR Apache-2.0 pure-Rust ape-decoder 0.3.2 through a bounded frame-at-a-time PAC source. Standard little-endian integer mono/stereo is supported for 8/16/24/32-bit files; 8-bit unsigned PCM is expanded to S16, while 16/24/32-bit source precision is preserved. Sample-level seeking is supported. Floating-point, big-endian, signed-8-bit and multichannel APE variants are rejected explicitly.
- WavPack decoding uses the BSD-3-Clause libwavpack 5.6.0 C library through the wavpack 0.4.0 Rust wrapper, a bounded seekable reader, fixed 4,096-frame scratch buffer and S32LE output. Integer PCM is decoded without reducing source precision. DSD-flagged WavPack streams are decoded to PCM through PAC's streaming FIR and can also be streamed as DoP when an exact Android USB BIT_PERFECT profile is configured. Floating-point and hybrid streams without their .wvc correction data are rejected, as are unknown channel masks. Native DSD output is not provided.
- WavPack integer PCM decoding supports 5.1/7.1 layouts end-to-end through the production PacPlaybackSession and Android AudioTrack channel masks. Symphonia and DSD PCM playback remain mono/stereo; DSF and uncompressed DSDIFF DSD-to-PCM playback support phase-aware FIR-reconstructed seeking; DSDIFF DST seeking safely replays indexed frames from the start to rebuild DST decoder and FIR history (linear-time seek); WavPack DSD/DoP remain sequential. Integer WavPack PCM seeking is implemented.
- The native PAC playback session and AudioTrack output are connected to the production Flutter `PersistentAudioPlayer` for eligible Android local music queues. MPV remains the queue/position shadow and automatic fallback.
- Android JNI decoder bridge is implemented and the Rust shared library is built for Android ARM64. Native reads write decoded PCM into caller-owned direct ByteBuffers; PCM does not cross the Flutter/Dart boundary. The JNI bridge dispatches APE to its frame-streaming decoder, DSF and DSDIFF/DFF to their bounded DSD/DST-to-PCM readers, and WavPack to the bounded libwavpack reader.
- Android descriptor source adapter accepts seekable ParcelFileDescriptor and AssetFileDescriptor inputs. AssetFileDescriptor start offset and declared length are enforced in native code, including bounded seeks.
- Kotlin playback session connects the native decoder to Android AudioTrack and covers play, pause, resume, seek, stop, completion and failure cleanup. Android AudioTrack uses native S16 and, on API 31+, packed S24/S32; Android 11 converts S24/S32 to PCM_FLOAT without reducing the decoder's source precision before the output conversion. On API 34+, DoP is attempted only for an exact configured USB BIT_PERFECT mixer profile and matching packed-S24 carrier.
- Android tests cover local WAV decode/seek, descriptor-bounded decode/seek, non-seekable descriptor rejection, output lifecycle and active-seek cancellation.

## Remaining limitations and hardware validation

PAC is integrated into production playback for eligible Android local music queues, but it is not yet a complete replacement for MPV. Remaining work:

- Optional ReplayGain is applied in the PCM pipeline for Symphonia, custom WAV/AIFF, and WavPack PCM sources. Symphonia reads standard ReplayGain metadata; WAV/AIFF readers inspect ID3v2.3/v2.4 TXXX frames in ID3 chunks; WavPack reads its text metadata tags. Track gain takes precedence over album gain, with only its matching track/album sample peak paired to the selected gain. Positive gain is capped using valid sample-peak metadata with a 1 dB margin; without a valid matching peak it is capped at 0 dB. This is a metadata-based sample-peak ceiling, not measured peak analysis or true-peak limiting, and does not guarantee inter-sample clipping prevention. Unsupported or malformed ID3 variants are ignored. Untagged sources retain the RAW path; DoP/DSD and APE remain excluded.
- The JNI decoder handle executes the Rust `PcmProcessingPipeline` with a RAW-preserving format plan. Adaptive/Custom conversion is not yet connected to Android output capability negotiation or user settings.
- The Rust SPSC producer-worker scheduler remains a tested primitive. The production Kotlin session currently uses one bounded worker for decoder reads and non-blocking AudioTrack writes.
- DSF and uncompressed DSDIFF/DFF DSD-to-PCM support FIR-reconstructed seeking. DSDIFF DST seeking is supported by replaying compressed frames from the beginning to reconstruct decoder and FIR state, so seek latency grows with the target position. WavPack DSD/DoP streams remain sequential. Multichannel DSD output remains unsupported by the current Android session. Multichannel WavPack integer PCM is supported by the production Android session for 5.1 and 7.1 layouts.
- DoP is available for WavPack DSD, DSF and DSDIFF/DST only when Android 14+ exposes and accepts an exact USB BIT_PERFECT mixer profile. The current AudioTrack format contract supports DSD64/128 DoP carriers. This is Android-managed USB output, not a custom direct-USB driver.
- Native DSD output, direct USB UAC transport and physical DAC validation are not implemented. No physical DAC signal-path verification has been performed. See [PAC DSD Output and Hardware Validation](../../../../docs/PAC_DSD_OUTPUT_VALIDATION.md) for the DoP/native-DSD boundary and the physical-device test procedure.
- MPV still supplies queue timing and track transitions; PAC-owned gapless transitions and a PAC-native queue clock remain incomplete.
- Full audio-focus, foreground/background playback, notification/MediaSession and interruption parity remains to be validated.
- End-to-end codec, seek, gapless, queue, recovery and sustained playback tests on physical Android devices remain required.

The current Symphonia adapter is mono/stereo only. Specialized WAV/AIFF readers support their documented integer layouts and encodings; they do not imply support for every WAV variant (including RF64, IEEE-float, unsigned 8-bit PCM or 24-valid-bit samples in 32-bit containers).

## Data flow and boundary

PCM remains in native memory. Flutter/Dart should carry playback commands, control metadata and state events only—not PCM frame payloads through platform channels. Source reading, decode, processing and queue publication belong to producer workers; the eventual render callback must not perform blocking I/O, decoding or allocation.

## Validation

Run from the Rust crate directory or with these commands:

```sh
cargo test --manifest-path upstream/engine/pac/rust/Cargo.toml
cargo clippy --all-targets --manifest-path upstream/engine/pac/rust/Cargo.toml -- -D warnings
```

CI also builds the PAC native Android library, checks the Android ARM64 target, runs Kotlin native unit tests and runs Android instrumentation tests. A successful cross-target build or emulator test does not establish physical-device output quality or USB DAC signal-path verification.

## References and licensing

PAC uses independent implementation work. Reference-project study is documented in [PAC Reference Study](../../../../docs/PAC_REFERENCE_STUDY.md); architecture and milestone goals are in [PAC Engine Independent Architecture Blueprint](../../../../docs/PAC_ENGINE_BLUEPRINT.md). Third-party licensing is tracked in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Symphonia 0.6.1 is pinned and MPL-2.0; the project notice and license copy are maintained with the crate. rtrb is MIT OR Apache-2.0.

**Developed by Augztn.**


## Canonical PAC source

The Rust engine is maintained in [Pocket Audio Core](https://github.com/augztn/Pocket-Audio-Core) and pinned here as the `upstream` Git submodule at `upstream/engine/pac/rust`. The submodule pointer is an explicit engine revision; update it only after the corresponding PAC revision has passed its own checks and the PocketLink JNI contract has been verified. Kotlin, Android output lifecycle, Flutter integration and app policy remain owned by PocketLink.
