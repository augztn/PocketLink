# Audio Output Engine Investigation

Status: architecture investigation; no production playback-engine change.

## Decision

Do not feed `usbdac` from `mpv_audio_kit`'s public PCM stream. That stream is an analysis/visualization tap, not a lossless real-time decoder-to-output interface. Do not replace PocketLink's current MPV engine until a separate playback-engine prototype proves the required behavior.

The next viable proof-of-concept is an isolated Android Media3/ExoPlayer music backend using `usbdac-media3`, while MPV remains the production engine and fallback. This is a prototype direction, not approval to migrate the app.

## MPV integration findings

PocketLink currently uses `mpv_audio_kit: ^0.8.1` through `MpvAudioEngineAdapter`. Its exposed output controls configure libmpv audio-output drivers such as Android `audiotrack` and `aaudio`; they do not expose a native PCM writer callback.

The package's public `Player.stream.pcm` is unsuitable as the `usbdac` writer input:

- It emits `Float32List` samples, not the source's original integer PCM representation.
- It captures samples after the effects chain and volume, so the samples may already be modified.
- It is backed by the `pcm-tap-frame` analysis property and is polled at a configurable visualization interval (default approximately 33 ms; minimum 8 ms).
- Frames contain up to 4096 samples per channel and overlap; they are not consecutive non-overlapping audio blocks.
- The package documents this stream for meters, oscilloscopes and analysis, not for driving an audio device.

Consequently, it cannot guarantee complete, ordered, backpressure-aware PCM delivery. Using it to feed a DAC would risk dropped/duplicated samples, precision loss, latency and inaccurate playback position.

The package's Android output documentation also identifies limitations in its normal output drivers: AudioTrack converts unsupported integer formats to 16-bit (float32 is the documented workaround for preserving 24-bit source information), while AAudio accepts 32-bit integer PCM from Android 12/API 31. These facts reinforce the need for an independent output engine if PocketLink requires verified direct USB.

A custom MPV audio-output driver could theoretically preserve MPV's decoder and queue, but this would require a native libmpv audio-output implementation and rebuilding/replacing the bundled libmpv binaries for supported Android ABIs. It is not achievable by selecting a Dart property or forwarding the visualization PCM stream. This is a substantially larger maintenance and licensing/build pipeline commitment.

## usbdac integration findings

The `usbdac` SDK supplies a `PcmOutput` writer interface and a Media3 AudioSink integration. Its documented Media3 sink supports integer 16/24/32-bit PCM, unsigned 8-bit and float32 in mono/stereo, and describes gapless trimming, seek/flush, backpressure and output lifecycle handling.

Its Media3 integration is a much more direct path than trying to bridge MPV's visualization tap. However:

- The published SDK requires Android API 26 or later; PocketLink's supported app and `pocketlink_saf` plugin baseline is Android 11 (API 30). The SDK's API 26 floor is therefore below PocketLink's supported platform floor; API 26-29 compatibility is not a PocketLink release requirement.
- The documented Media3 integration depends on Media3 1.11.1. Dependency alignment with the versions already present in PocketLink and `mpv_audio_kit` must be checked before adding it.
- The repository does not track a generated `clients/flutter/android` app Gradle scaffold; CI creates it with `flutter create` and explicitly sets the app `minSdk` to 30. The `pocketlink_saf` plugin also declares `minSdk 30`. Any direct-USB prototype must build and run on API 30+, with API 31+ requirements for specific Android-managed PCM paths retained as separate capability checks. The resolved Media3 dependency graph still needs checking in the generated build.
- The published Maven package is hosted on GitHub Packages and its documented setup requires `read:packages` credentials. A release AAR is documented as an alternative, but its transitive dependencies and reproducible update process must be validated.
- The SDK documentation reports some direct USB playback on named devices, but explicitly says the selector, Android-managed output and AAudio paths have automated coverage only and require app/device acceptance testing. PocketLink must not label output bit-perfect merely because the SDK selected a backend.
- Direct USB claims the DAC from Android while active. Permission, other-app/system-sound interruption, audio focus, volume safety, detach handling and user-visible fallback policy must be designed.
- The SDK does not decode media. The app remains responsible for source-format inspection and handing unprocessed PCM to the sink.

## Proposed compatibility spike

Keep this isolated from `PersistentAudioPlayer` and the production queue.

1. Inspect the app-level Android Gradle configuration and all resolved Media3 versions.
2. Add a small native-only test harness or isolated prototype for Media3 + `usbdac-media3`; do not route PocketLink production tracks to it.
3. Verify dependency resolution without committing credentials or tokens.
4. Enumerate USB DACs, request permission from a foreground activity, and expose the SDK's selection decision.
5. Play generated PCM first, then local seekable media, through the SDK sink.
6. Exercise 16-, 24- and 32-bit integer PCM at multiple sample rates; record requested, selected and verified output separately.
7. Test pause/resume, seek, format changes, gapless transitions, USB detach/reconnect, audio focus, hardware volume startup/restore and process/background lifecycle.
8. Only after the native prototype passes, assess a PocketLink adapter that can preserve the existing queue contract and media-session behavior. If not, keep direct USB as a separately selected playback mode with explicit limitations rather than silently switching engines.

## Acceptance gates

No production engine migration until all of these are demonstrated:

- No interruption or queue loss when switching between normal playback and the new backend.
- Accurate position and lyrics synchronization through seek and gapless transitions.
- Correct background playback and media notification/lock-screen controls.
- Safe DAC volume behavior, including a bounded startup level and restoration of the prior hardware level.
- Unplug pauses playback and does not unexpectedly redirect audio to the phone speaker.
- Source precision, conversion and actual output verification are distinct in diagnostics.
- Tests cover the supported API 30+ baseline, API 31+ platform-specific PCM paths, and graceful fallback when a device or DAC cannot provide the requested direct-output capability.
- Hardware validation on multiple USB DAC implementations, not just the SDK's sample devices.

## References inspected

- `mpv_audio_kit` 0.8.1: `doc/output.md`, `doc/analysis.md`, `lib/src/models/pcm_frame.dart`, `lib/src/dsp/spectrum_pipeline.dart`, Android plugin entry point.
- `usbdac` 0.2.2: getting-started, automatic-output, integration, player-engine, Kotlin Media3 integration and app/service guides.
- PocketLink: `persistent_audio_player.dart`, `audio_engine_adapter.dart`, `pocketlink_saf/android/build.gradle`, `pubspec.yaml`.

This document records source-level findings only. No Android build, Flutter test, USB hardware test or SDK dependency resolution was run for this investigation.
