# PocketLink Audio Core (PAC)

**Engine:** PAC Engine  
**Developer:** Augztn

PAC is PocketLink's native audio subsystem. Its boundary is deliberately independent of the Flutter presentation layer: Flutter owns application interaction and queue presentation, while PAC will own native decoding, PCM processing, output backends and device lifecycle.

## Architecture contract

- Audio sources are resolved by PocketLink and passed to a native source/decoder implementation with their required headers and access context.
- Decoders produce continuous interleaved PCM. PCM buffers remain native; they must not be copied through Flutter platform channels.
- A single PCM format contract describes sample rate, channel layout and integer sample encoding.
- Output backends consume the same PCM contract. Android-managed AudioTrack and direct USB UAC output are separate backends.
- DSP is an explicit processing stage. An untouched path must bypass gain, resampling, channel remapping and other sample-changing processing.
- Queue, lyrics, MediaSession, notifications, lock-screen controls and mini-player remain PocketLink application responsibilities and must be preserved through an adapter.
- Video playback remains on the existing video engine.

## Implemented foundation

`PacAudioCore.kt` currently provides:

- A validated signed little-endian interleaved PCM format contract for 16-bit, packed 24-bit and 32-bit integer PCM.
- Frame-alignment validation and checked frame-size calculation.
- A native output-backend interface.
- An Android-managed streaming AudioTrack backend.
- A serialized output lifecycle (`prepare`, `writePcm`, `play`, `pause`, `flush`, `stop`).
- Unit tests for format validation and lifecycle transitions.

The AudioTrack backend is only an Android-managed output implementation. It does not claim direct USB access, bit-perfect delivery, or verification of the post-HAL DAC format. Android's AudioTrack support for packed 24-bit and 32-bit integer PCM is gated to API 31+.

## Decoder engine

The Rust decoder entry point is `open_audio_reader` in `rust/src/decoder.rs`. It streams from seekable local files and SAF-backed file descriptors through Symphonia 0.6.1, normalizing decoded audio to interleaved signed 32-bit little-endian PCM. The enabled Symphonia feature set covers AAC, ADPCM, ALAC, FLAC, MPEG Layer I/II/III, PCM, Vorbis, WAV, AIFF, CAF, ISO/MP4, Matroska/WebM and OGG. Opus is registered through the pure-Rust `symphonia-opus` decoder.

Positioned mono, stereo, 5.1 rear, 5.1 side and 7.1 layouts are mapped to PAC's explicit channel order. Discrete, ambisonic and other unrecognized channel masks fail closed rather than being silently reordered or mislabeled.

WavPack is not included: the available `symphonia-codec-wavpack` crate is GPL-3.0-or-later, which is incompatible with PocketLink's current MIT licensing without a deliberate licensing change. DSD/DSF/DFF decoding and DoP/native DSD output are not integrated. The WavPack codec's raw DSD mode is not treated as PCM.

## Not yet implemented

- DSD/DSF/DFF decoding, DSD decimation and DoP/native DSD output.
- WavPack decoding under the current project licensing policy.
- Native source resolution beyond the existing local-path and SAF descriptor decoder entry points.
- Native queue, gapless transitions, seek and stream buffering.
- DSP and source-format-preserving processing.
- USB host permission and device interface ownership.
- UAC1/UAC2 descriptor parsing, alternate-setting and clock negotiation.
- Isochronous USB transfer scheduling, underrun recovery and detach/reconnect.
- DSD decoding and DoP/native DSD transport.
- Flutter-to-PAC command/state adapter and production engine selection.
- End-to-end output verification with physical USB DAC hardware.

## Integration rule

The existing MPV-backed player remains the production fallback until PAC demonstrates decoder parity, queue/session parity, reliable background operation and output recovery. Do not route mpv_audio_kit visualization PCM into PAC: it is not a continuous source-precision decoder output.

## Upstream research and licensing

Flick is an MIT-licensed technical reference for its native Rust audio and Android direct-USB work. Its modules are coupled to its own Rust crate, Flutter Rust Bridge setup and Android JNI entry points; the public UAC2 Dart-facing API contains placeholder operations. Do not treat it as a drop-in dependency or claim its direct USB implementation is production-ready without auditing the actual Android direct path and transfer loop.

Mornye and Timbre have separate copyleft obligations. Their code must not be copied into PAC without a deliberate licence review. miniaudio_player remains an alternative engine/decoder reference, not proof of a direct UAC USB transport.

## Acceptance gates

1. Decode local and authenticated network sources into native PCM without Flutter buffer copies.
2. Preserve the source format when the selected output backend supports it; otherwise report the exact conversion.
3. Pass direct USB device permission, format negotiation and transfer tests on supported DACs.
4. Recover cleanly from DAC detach, permission denial, unsupported formats and USB transfer failures.
5. Preserve PocketLink queue, seek, background, audio-focus, MediaSession, notification and mini-player behavior.
6. Never report bit-perfect unless the active backend can establish that no sample-changing operation occurred and the selected transport's output format is verified.
7. Run automated tests and physical-device tests before enabling PAC as the default engine.


## Updated upstream integration finding (2026-11-30)

A deeper source inspection of Flick's current `rust/` crate shows that it contains a complete native playback engine, not only a UAC2 transport:

- `audio/decoder.rs` uses Symphonia for file decoding and includes HTTP media-source support.
- `audio/source.rs` provides per-source PCM ring buffers and source lifecycle.
- `audio/engine.rs` owns the render callback, DSP/passthrough modes, output configuration and runtime diagnostics.
- `audio/manager.rs` manages native engine creation and lifecycle.
- `uac2/android_direct.rs` implements Android direct USB registration and the native USB transfer path.
- `api/audio_api.rs` exposes playback control and engine state through Flutter Rust Bridge.

The crate manifest is MIT-compatible at the top-level package and enables `native_audio` and `uac2` by default. It also contains path-based vendored dependencies (including CPAL and codec/processing FFI crates), so integration must account for the complete `rust/` tree rather than copying a few UAC2 files.

A further audit of the live Android path confirms that Flick's Rust engine has a real native direct-USB implementation behind the engine integration: `audio/engine.rs` calls the Android USB backend, while `uac2/android_direct.rs` contains libusb isochronous transfer submission/completion handling, UAC clock negotiation and verification, format/transport selection, stream-loss accounting, hardware volume control and teardown coordination. The Kotlin activity opens the Android USB device, claims the selected audio interfaces, and passes the file descriptor plus claimed interface IDs through JNI. The JNI registration entry point in `rust/src/lib.rs` constructs and registers the native USB device.

Important distinction: `api/uac2_api.rs` still contains public convenience operations whose bodies are placeholders (for example, select/start/stop/volume calls return success or fixed values without performing those operations). PAC must integrate through the actual engine/backend lifecycle and verified native APIs, not treat those convenience functions as implemented controls. The native transport is substantial and coupled to the engine, so a selective extraction requires a dependency and call-graph audit rather than a blind directory copy.

The upstream repository's root `LICENSE` is MIT and names Flick Player Contributors as copyright holders. If PAC incorporates any substantial upstream code, retain that copyright and permission notice alongside PAC's own developer credit to Augztn. Vendored components have their own notices (including CPAL, WavPack, Opus and SoundTouch); each must be audited and preserved independently before redistribution.

### Third-party licence gate (verified source files)

The upstream Rust tree contains 664 files, including 525 files under `rust/vendor/`. The root MIT licence alone is not the complete redistribution picture. The following bundled native components have their own licence obligations:

| Component | Bundled licence | Integration consequence |
|---|---|---|
| Flick Rust crate | MIT (Flick Player Contributors) | Preserve the upstream copyright and permission notice for reused code |
| CPAL 0.15.3 | Apache-2.0 | Preserve its licence and applicable NOTICE/attribution material |
| libopus source in `opus-sys` | BSD 3-Clause | Preserve the Xiph/contributor copyright, conditions and disclaimer |
| WavPack 5.7.0 | BSD 3-Clause | Preserve David Bryant's copyright, conditions and disclaimer |
| SoundTouch source | LGPL-2.1 | Separate copyleft compliance gate; do not treat the complete PAC binary as MIT-only |

SoundTouch is not merely an optional runtime download in the inspected build: `soundtouch-sys/build.rs` compiles bundled C++ source with Cargo's `cc` crate into a static `soundtouch` archive, and `audio/pitch_shifter.rs` links to that FFI. If this module is carried into PAC's Android shared library, distribution must satisfy LGPL-2.1 requirements, including the required notices and recipients' ability to replace/relink the LGPL library as applicable. Before redistributing PAC binaries, either implement and verify a compliant relinking/source-delivery arrangement or exclude SoundTouch and its pitch-shifter integration from the PAC build. Do not silently inherit it under the top-level MIT label.

This is a source-level licence inventory, not legal advice or a complete transitive Cargo SBOM. A release build still needs a generated dependency/licence inventory for the exact locked dependency graph and all shipped native binaries.

### Revised integration direction

Prefer adapting the complete native Rust audio core as PAC's foundation over independently rebuilding decoder, buffering, DSP and USB subsystems. Keep PocketLink's Flutter UI, queue model and MediaSession integration through a narrow Dart adapter. Do not ship Flick's Flutter UI or application identity.

Before adoption, audit and adapt:
1. All JNI symbols currently named for Flick's `com.mossapps.flick.MainActivity` and the Android USB permission/claimed-interface handoff.
2. Flutter Rust Bridge generated bindings and build scripts.
3. Android ABI outputs, NDK/Cargo toolchain, C++ shared runtime packaging and Gradle integration.
4. Rust API coverage for PocketLink source URLs, authentication headers, seek, queue, repeat, gapless, volume and playback state.
5. License files for the crate and every vendored/path dependency.
6. UAC2 session ownership, device detach, app lifecycle, audio focus and foreground playback behavior.

The first `PacAudioCore.kt` implementation remains a small independent Android-managed PCM output contract and testable lifecycle scaffold. It is not the chosen long-term decoder architecture if the Rust engine is adopted. Do not connect it to the Rust engine by routing PCM through Flutter or by maintaining two competing output clocks.

### Build integration constraint

PocketLink's tracked Flutter package currently contains an Android library plugin, but the repository tree does not contain a Flutter host app's `android/app` project. A PAC Rust build must therefore be packaged as native libraries through a reproducible Android build pipeline and loaded by the plugin; the actual host app must also include the resulting ABI libraries and required shared runtimes. Until this is verified, do not claim that Rust is integrated or that direct USB playback works.


### Concrete Android build pattern verified in Flick

Flick packages its Rust crate as a separate Flutter FFI plugin (`rust_builder`) and uses Cargokit's Gradle integration to compile the Rust crate with the Android NDK. Its `rust/cargokit.yaml` enables the `uac2` feature in debug and release. The app declares the FFI plugin as a path dependency and configures Android ABI filters plus `c++_shared` packaging. The Rust crate exposes JNI entry points from `lib.rs`; the Android activity handles USB permission, opens the device, claims the interfaces and passes the file descriptor and claimed interface IDs to Rust.

This gives PAC a concrete integration blueprint:
- Create a dedicated `pac_engine` Flutter FFI plugin with its own Rust crate and generated bridge.
- Adapt the JNI entry points and USB permission/claim flow to PocketLink's plugin/application integration; never retain Flick's application package names.
- Integrate Cargokit and NDK ABI packaging into the actual PocketLink Android host build. The tracked repository currently has no host `android/app` project, so host packaging must be verified in the consuming build environment.
- Keep Rust audio callbacks and USB transfers entirely native. Flutter Rust Bridge carries commands, metadata and events, not PCM frames.

A minimal PAC-owned Rust crate now exists at clients/flutter/packages/pac_engine/rust. It defines validated PCM formats, a native output-backend trait, lifecycle ownership and unit tests. It has no platform backend, decoder, render callback, FFI bindings or Android packaging yet. Flick's full Rust crate and vendored dependencies have not been copied. This remains a native contract foundation, not a working engine build.

### PAC adoption decision (2026-11-30)

**Decision: do not vendor Flick's Rust crate wholesale as the first PAC implementation.** The upstream engine is a valuable implementation reference, but its audio/engine.rs directly owns a PitchShifter backed by soundtouch-sys; the SoundTouch build script compiles bundled LGPL-2.1 C++ into a static archive. Merely disabling a user-facing pitch control would not remove that linkage. A wholesale copy would therefore pull a copyleft component into the native build and require a verified LGPL-compliant distribution/relinking strategy.

The preferred initial PAC scope is a separately named Rust crate with a narrow native API and explicit feature boundaries:

1. Keep the real-time render callback, source ring buffer, decoder and output ownership native. Do not move PCM through Dart, JNI byte arrays or platform channels.
2. Implement Android-managed output first as the reliable fallback, then add a separate UAC direct backend. Backend selection and output verification must be explicit; managed output must never be labelled bit-perfect.
3. Exclude pitch-shifting from the initial PAC feature set rather than silently linking SoundTouch. If pitch-shifting is added later, choose either a separately replaceable LGPL shared component with a tested compliance/relinking process, or an independently licensed implementation.
4. Reuse only individually audited upstream modules. For every reused module, record the exact upstream commit, file paths, copyright notices, licence and required dependency notices in a PAC third-party notices inventory.
5. Keep the PocketLink adapter responsible for queue, lyrics, MediaSession, audio focus, notification and mini-player compatibility. The PAC native engine owns decode/render/output and device recovery.

This is an architecture decision, not an implementation claim. PocketLink now contains the Kotlin AudioTrack output scaffold and a separate Rust PCM/lifecycle contract crate. The Rust crate is not yet connected to a platform output backend, FFI bindings, Android ABI packaging or device tests.

### Next implementation gates

- Establish a minimal PAC Rust crate and reproducible Android NDK/Cargokit build in CI before importing the full upstream engine.
- Add a native PCM source contract and a bounded ring buffer with deterministic stop/flush semantics.
- Prove Android-managed playback through the PAC FFI bridge before adding direct USB.
- Integrate USB permission, interface claiming and detach handling through PocketLink's existing Android plugin; JNI symbols must use PocketLink package names and must not depend on Flick's Activity class.
- Run Rust unit tests, Android ABI build checks and physical DAC tests. Keep MPV as the production player until queue/session parity and repeated USB attach/detach tests pass.
