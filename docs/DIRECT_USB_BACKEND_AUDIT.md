# Direct USB audio backend audit

Date: 2026-11-30

## Decision

Do not connect PocketLink's current `mpv_audio_kit` PCM visualization stream to a USB writer, and do not claim direct USB or bit-perfect playback from Android device enumeration or mixer preferences.

The reviewed projects provide useful implementation references, but none is a drop-in direct-output dependency for PocketLink's current player:

- Flick has the strongest UAC2 transport reference (MIT), but its transport is coupled to Flick's Rust audio engine and Android JNI USB-interface ownership.
- Mornye has a second native USB implementation, but its repository is LGPL-3.0-only with GPL-3.0 terms in its license. Do not copy code into PocketLink without a deliberate copyleft compliance decision.
- Timbre's current direct-output implementation is incomplete; its direct output configuration path returns failure. Use it only for negotiation/telemetry study.
- `miniaudio_player` provides an audio engine and platform output backends, but its public package documentation does not establish Android USB Audio Class ownership or a direct integer-PCM UAC writer. Do not treat it as a USB-DAC backend.

## PocketLink's current boundary

Music playback is owned by the app-scoped `PersistentAudioPlayer` through `MpvAudioEngineAdapter` and `mpv_audio_kit`. Video remains on `media_kit`. The Android `pocketlink_saf` plugin currently exposes:

- Connected Android audio-device capabilities and expected media-route information.
- Android 14+ supported/preferred mixer-attribute inspection and preference requests.
- Media output changes over the `pocketlink/media` method channel.

These are useful for truthful status reporting, but they do not provide direct USB interface ownership or a native PCM writer.

The `mpv_audio_kit 0.8.1` `PlayerStream.pcm` stream is an overlapping Float32 visualization tap emitted after player DSP. It is not a continuous, source-precision PCM callback. `PcmSource` is an input API, not a decoded-output API. It cannot safely feed an integer USB transport.

## Flick source audit

Flick's UAC implementation is substantial and includes UAC descriptor parsing, endpoint and clock handling, format negotiation, isochronous scheduling/transfers, packet-completion diagnostics, reconnect handling and Android USB interface ownership.

However, the integration is not just a Rust library call:

1. `rust/src/uac2/android_direct.rs` consumes `AudioCallbackData` from Flick's own audio engine.
2. `rust/src/uac2/audio_sink.rs` and `audio_pipeline.rs` depend on Flick's `SourceProvider` and conversion pipeline.
3. Android must obtain a `UsbDeviceConnection`, claim the relevant interfaces, and register its file descriptor and claimed interface IDs through JNI. Flick's Android native registration function is in its Rust `lib.rs`; the Kotlin interface-claim helper is in `DirectUsbInterfaceClaims.kt`.
4. The Rust crate uses Flick-specific modules, vendored dependencies, Flutter Rust Bridge code generation and a Cargokit build integration. Copying only `rust/src/uac2` will not compile as a self-contained library.
5. The public `rust/src/api/uac2_api.rs` still contains placeholder operations for several apparent public controls (including stream start/stop, volume, mute, sampling frequency and connection state). The presence of API names and a completed checklist is not proof those Dart operations drive the native stream. The Android JNI direct path is a separate integration surface that must be traced and tested independently.

Flick's Android exclusive-routing notes also show why a simplistic claim/release implementation is unsafe: interface acquisition must roll back on partial failure; streaming transfers must be drained before release; control transfers must not race the isochronous completion worker; unplug/reconnect must invalidate the old session; and fallback must be explicit and observable.

## Mornye and other references

Mornye separates Android USB device permission/ownership, format negotiation and a native USB PCM transport, with Rust support code for descriptor parsing, framing, resampling and volume. It is a useful independent reference for validating transport design and edge cases. Its license is not compatible with casual code copying into a differently licensed project; perform a legal review before reuse.

Timbre is a useful reference for Android device probing and format telemetry, but its current direct-output path is not a working implementation to transplant.

`miniaudio_player` can be evaluated as an alternative playback engine for conventional Android output. Its documentation does not demonstrate direct UAC2 USB output, and switching engines would still require proving format-preserving decode and USB transport integration.

## Recommended PocketLink architecture

Keep the existing MPV engine as the default playback backend. Add a separate native direct-USB backend only when it can receive continuous decoded PCM without crossing the Flutter method channel for each buffer.

The engine boundary must preserve PocketLink's existing queue, source resolution (local files and authenticated/network streams), seek, playback speed, gapless transitions, app-scoped lifetime, audio focus, MediaSession, notification/lock-screen controls, lyrics and mini-player state. Video remains separate.

A direct-USB session must be opt-in because it takes exclusive ownership of the DAC and can suppress Android/system audio. It must have explicit states: unavailable, device detected, permission required, connecting, format negotiated, streaming, recovering and failed. On disconnect or transfer failure it must stop safely and report the actual state; fallback to Android output must never be silently described as direct USB.

Format selection must be source-aware and conservative:
- Preserve the source rate and precision when the DAC supports them.
- Down-convert only when required by the selected DAC format.
- Do not upsample merely because the DAC advertises a higher rate.
- Distinguish source format, decoder PCM, requested USB format and confirmed transport format.
- Float32 internal processing is not proof of integer PCM or bit-perfect delivery.
- Advertised descriptors are not proof that a stream is active or stable.
- A bit-perfect claim requires verified format negotiation and clean transport completion evidence for the active stream.

## Required implementation sequence

1. Establish the actual Android host application and reproducible NDK/Rust build configuration. The tracked PocketLink tree currently has the Flutter client and Android library plugin but no tracked Flutter host `android/app` Gradle project or `settings.gradle(.kts)`; the consuming host's effective minSdk and native build configuration cannot be verified from this repository.
2. Define a small native audio-backend contract that mirrors the current player operations and state, without exposing PCM buffers to Dart.
3. Select or implement a native decoder that supplies continuous integer PCM. Verify local files, authenticated server streams, seek, gapless transitions and queue behavior before connecting USB.
4. Implement Android USB host permission, descriptor parsing, exclusive interface claims, clock/alternate-setting negotiation and an isochronous writer. Use Flick's MIT code as a reference or evaluate a clean-room implementation; do not transplant Mornye code without license review.
5. Add bounded transfer queues, completion/loss diagnostics, safe cancellation, disconnect handling and explicit Android-output fallback.
6. Add native unit/instrumentation tests and hardware tests for at least one UAC2 DAC, including 16/44.1, 24/96, 24/192 and 32-bit where the device advertises those exact formats.
7. Only after backend parity is demonstrated, expose a Direct USB option in Music settings and allow the user to switch back to System output without losing the current track or queue.

## Acceptance criteria

- Normal PocketLink playback remains unchanged when direct USB is disabled or unsupported.
- USB permission is requested only after a user action.
- A physically connected DAC is never represented as the active output until the direct backend owns it and streaming has started.
- Negotiated format, transfer stability and errors are reported from the native backend, not inferred from Android capability lists.
- No per-buffer PCM copies cross the Flutter platform channel.
- Disconnect, pause, seek, stop and app shutdown drain/cancel transfers and release only interfaces acquired by PocketLink.
- Existing queue, background playback, MediaSession, notification, lyrics and mini-player behavior remains functional.
- No bit-perfect label is shown without verified active-stream evidence.

## Current implementation status

This audit does not add a direct USB writer or change the production playback engine. Those changes would be unsafe without the continuous integer-PCM decoder boundary and a buildable native host target. The existing Android route/mixer capability reporting remains a capability report only.
