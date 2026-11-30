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

## Not yet implemented

- Native source resolution and audio decoding.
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
