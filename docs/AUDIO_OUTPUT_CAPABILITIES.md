# Audio output capabilities

PocketLink reports Android output-device capabilities separately from the route and format used by the active music engine. Music uses mpv_audio_kit/libmpv; video remains on media_kit.

## Android platform baseline

PocketLink's Android native plugin now declares Android 8.0 (API 26) as its minimum platform. This is required by the candidate `usbdac` Android SDK. The Flutter host application must also use `minSdk 26`; Android builds that still declare a lower application minimum must fail manifest merging rather than silently package an incompatible SDK. API 26+ is only the platform floor: it does not guarantee that a particular phone, USB host controller or DAC supports direct USB playback.

The `mpv_audio_kit` 0.8.1 API was inspected. Its `PlayerStream.pcm` is a visualization tap that emits overlapping Float32 windows at the configured spectrum interval (about 30 Hz by default), after the player's DSP; it is not a continuous, source-precision PCM sink. Its `PcmSource` API feeds PCM *into* libmpv and does not expose decoded file/stream PCM out. Neither API is suitable for a lossless direct-USB writer loop. PocketLink must therefore use a decoder/output integration that supplies continuous integer PCM, or add a native libmpv audio-output module; passing the visualization tap into the DAC would silently lose precision and samples.

The `usbdac` SDK is under compatibility evaluation and is not yet a production dependency. Its Android AAR is distributed through GitHub Packages, which requires build-time package access; the release AAR distribution and a reproducible, credential-safe build path must be established before adding it. PocketLink's current MPV integration has not yet demonstrated a decoded-PCM handoff to the SDK. Existing MPV playback therefore remains the active music path.

## Direct USB SDK compatibility findings

The candidate `usbdac` release 0.2.2 supports Android API 26+ and provides two Android artifacts: the base `dev.usbdac:usbdac` SDK and the optional `dev.usbdac:usbdac-media3` sink integration. The Media3 artifact targets Media3 1.11.1 and supplies a dedicated `UsbDacAudioSink`; it must be installed through a custom `DefaultRenderersFactory.buildAudioSink`. It deliberately bypasses Media3's normal audio processor chain so integer PCM is not silently converted to float or 16-bit before USB output.

The SDK's direct USB path can carry signed 16-, 24- and 32-bit PCM, but the decoder must supply continuous integer PCM in the expected interleaved layout. The SDK does not decode FLAC, ALAC, WAV or network media itself. The Android-managed 24-/32-bit PCM paths have additional platform requirements (the SDK documents Android API 31+ for these formats); API 26 is the SDK's installation floor, not a promise that every Android output mode supports every precision.

PocketLink currently owns a long-lived libmpv player for music and a separate media_kit player for video. The existing Flutter `mpv_audio_kit` API does not expose the continuous decoded integer PCM required by `UsbDacAudioSink`. Its visualization PCM tap is unsuitable for playback. Therefore the Media3 sink cannot be attached to the current MPV player by changing only the Android output driver.

A safe integration requires a dedicated Media3/ExoPlayer music backend behind the existing queue/playback contract, or a custom native libmpv audio-output module. The Media3 option must preserve queue ordering, enqueue/move/remove, gapless transitions and encoder delay/padding, seek, server/local stream sources and headers, playback speed, audio focus/interruption handling, background service ownership, MediaSession commands, notification/lock-screen metadata, and PocketLink's Flutter state/lyrics/mini-player synchronization. Video remains on media_kit. The first prototype must be isolated from production playback and prove direct USB plus managed fallback, unplug/error handling, and queue/session parity before any engine switch.

The SDK integration guide specifically recommends keeping the USB writer loop in Kotlin/native code for Flutter apps and sending transport commands across the platform channel rather than PCM buffers. This is important for PocketLink: the Flutter bridge should send play/pause/seek/volume and receive output/position/error events; audio PCM must remain native to avoid per-buffer bridge copies and scheduling jitter. The SDK's Media3 sink is an ExoPlayer `AudioSink`, not a drop-in output for libmpv. A Media3 migration would therefore require a native ExoPlayer owner and a Flutter command/state adapter, plus an explicit migration of PocketLink's queue and source-resolution behavior.

The tracked repository currently contains the Flutter client and the `pocketlink_saf` Android library, but no tracked Flutter host `android/app` Gradle project or `settings.gradle(.kts)`. The library's `minSdk 26` is therefore verifiable, but the consuming app's effective `minSdk` and Maven repository configuration are not represented in this repository. The consuming host must be checked before claiming the entire app's Android baseline has been raised.

The SDK is not yet a production dependency. GitHub Packages installation requires credentials; the release AAR path is an alternative, but its transitive dependencies and reproducible artifact verification still need to be pinned. Do not add the dependency to the production plugin until the host Gradle project, dependency delivery, and Media3 prototype are verified.

## Device capability discovery

- Android output devices are enumerated separately from Android's expected media route.
- A physically enumerated USB output is reported as an available USB DAC candidate, not as the selected media route. On API levels below 33, Android does not expose the media-route prediction used here, so the UI explicitly reports that the DAC is detected but the active route is unconfirmed.
- Only the expected media route supplies the selected-route capability fields and Android 14+ mixer-profile lookup. Each selected device's sample rates, PCM encodings, integer PCM bit depths and channel counts are read from AudioDeviceInfo.
- Android 14+ bit-perfect mixer profiles are read from AudioManager.getSupportedMixerAttributes, including sample rate, encoding and channel count.
- The current preferred mixer attributes are reported separately from supported profiles.
- The system mixer rate is only a system reference value.

A connected USB device is not proof that the music engine is routed to it. Android 13+ can report the expected route for media AudioAttributes, but that is still a routing-policy prediction rather than the active hardware route. PocketLink reads the music engine's `current-ao` and `audio-out-params` state to report the driver and PCM format emitted before Android's audio HAL. The active physical route and post-HAL DAC format remain unavailable.

## Source-aware format recommendation

Track Details now computes a conservative recommendation from the current source bit depth, sample rate and channel count plus Android's advertised output capabilities. It prefers an exact source match, avoids unnecessary sample-rate upconversion, and can use 32-bit float as a container for sources up to 24-bit when the reported integer formats would otherwise reduce precision.

This is a capability estimate, not an applied engine format. Android reports sample rates, encodings and channel counts as separate device properties; those lists do not prove every combination is supported simultaneously. The recommendation therefore must not be described as a negotiated DAC format. The active mpv output PCM remains reported separately, and the post-HAL format remains unverified.

The native monitor prefers Android's media-route prediction over a merely connected USB device when identifying the expected output. It also recognizes Bluetooth A2DP, SCO and BLE headset/speaker device types. Bluetooth output remains Android-managed and codec-limited; it is not treated as a direct USB or bit-perfect PCM path.

## Android bit-perfect mixer preference

On Android 14+, PocketLink can request a supported bit-perfect mixer profile for the media usage and a connected USB device. The request is enabled only when the known lossless source format, decoder PCM format, sample rate and channel count match an advertised profile.

Android's API accepts a preference for the app UID and device. It does not force the engine to route to that device, and acceptance is not proof that the active track uses that profile. This preference targets the Android AudioTrack path and is not applied while AAudio is active. The UI therefore reports the preference separately and never marks bit-perfect delivery as confirmed.

The default mixer preference can be restored from Track Details. Device removal, unsupported profiles, unsupported Android versions and failed requests leave normal playback available.

## Music output drivers

- **System output** is the default. On Android it uses the standard AudioTrack driver. On Linux, mpv selects an available platform output driver automatically (for example PipeWire, PulseAudio or ALSA, depending on the packaged build and host).
- **AAudio low-latency** is an optional Android mode (API 26+). PocketLink requests AAudio's low-latency performance mode. It requests exclusive access only from API 27+, and Android/device support determines whether that request is honored.
- If AAudio does not become the active mpv output driver when a track opens, PocketLink switches back to Android AudioTrack. The selected driver and the active current-ao driver are reported separately.
- AAudio does not imply a bit-perfect path. On Android, AAudio's supported sample formats vary by OS version; the mpv output parameters remain the authoritative report of the engine's PCM output.

## Now Playing Back behavior

The Now Playing More playback options menu is a root-navigator popup, so Android Back dismisses that menu first. Back then closes any open in-player surface in priority order: cast/audio pipeline picker, Audio output panel, queue panel, and lyrics. A subsequent Back collapses Now Playing to the mini-player without stopping the active playback session.

## Not implemented

- Native Direct USB transport using USB host permissions, UAC interface/alternate-setting negotiation, isochronous packet scheduling and DAC clock handling.
- Verified active physical route, negotiated post-HAL DAC format and end-to-end bit-perfect confirmation.

Android's public USB audio stack normally handles USB Audio Class routing automatically. A native direct USB backend must explicitly handle device-specific UAC descriptors, permission, detach/reconnect, sample-rate/format negotiation, power constraints and safe fallback. It must not be represented as complete merely because a USB DAC is connected.

## Verification requirements

A verified output path must report source codec/container and precision, decoder PCM format, selected output route, negotiated sink format and actual backend mode. Bit-perfect may be confirmed only when the backend can verify the exact PCM format delivered to a bit-perfect-capable route and no resampling, gain, DSP, channel remapping or other sample modification occurred.
