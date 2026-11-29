# Audio output capabilities

PocketLink reports Android output-device capabilities separately from the route and format used by the active media_kit playback session.

## Device capability discovery

- Android output devices are enumerated and a USB output is selected as a candidate for USB mixer configuration.
- Each selected device's sample rates, PCM encodings, integer PCM bit depths and channel counts are read from AudioDeviceInfo.
- Android 14+ bit-perfect mixer profiles are read from AudioManager.getSupportedMixerAttributes, including sample rate, encoding and channel count.
- The current preferred mixer attributes are reported separately from supported profiles.
- The system mixer rate is only a system reference value.

A connected USB device is not proof that media_kit is routed to it. Android 13+ can report the expected route for media AudioAttributes, but that is still a routing-policy prediction rather than the active AudioTrack route. The active route and post-HAL DAC format are not exposed by the current media_kit/libmpv integration. PocketLink reads mpv's `current-ao` and `audio-out-params/*` properties to report the PCM format emitted by the engine before Android's audio HAL.

## Android bit-perfect mixer preference

On Android 14+, PocketLink can request a supported bit-perfect mixer profile for the media usage and a connected USB device. The request is enabled only when the known lossless source format, decoder PCM format, sample rate and channel count match an advertised profile.

Android's API accepts a preference for the app UID and device. It does not force media_kit to route to that device, and the API's accepted preference is not proof that the active track uses that profile. The UI therefore reports the preference separately and never marks bit-perfect delivery as confirmed.

The default mixer preference can be restored from Track Details. Device removal, unsupported profiles, unsupported Android versions and failed requests leave normal playback available.

## Not implemented by the current backend

The player remains media_kit/libmpv using its standard Android output backend. The following require a playback engine that owns the PCM sink and can expose its active route and negotiated format:

- Exclusive USB AudioTrack output with per-track route selection.
- Native Direct USB transport using USB host permissions, interface/alternate-setting negotiation, isochronous packet scheduling and DAC clock handling.
- Verified active-route, negotiated-DAC-format and end-to-end bit-perfect confirmation.

Android's public USB audio stack normally handles USB Audio Class routing automatically. A native direct USB backend must explicitly handle device-specific UAC descriptors, permission, detach/reconnect, sample-rate/format negotiation, power constraints and safe fallback. It must not be represented as complete merely because a USB DAC is connected.

## Verification requirements

A successful future output backend must report source codec/container and precision, decoder PCM format, selected output route, negotiated sink format and actual backend mode. Bit-perfect may be confirmed only when the backend can verify the exact PCM format delivered to a bit-perfect-capable route and no resampling, gain, DSP, channel remapping or other sample modification occurred.
