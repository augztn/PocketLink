# Audio output capabilities

PocketLink reads Android audio-output capabilities through the native SAF plugin and exposes the snapshot in the Music track-details sheet.

## What is reported

- The first available output selected by a USB-first preference order, its Android device name/type, and whether Android identifies it as USB audio.
- Sample rates and PCM encodings advertised by that `AudioDeviceInfo`.
- PCM bit depths derived only from Android-reported encodings.
- Android 14+ mixer profiles explicitly marked `MIXER_BEHAVIOR_BIT_PERFECT` for a detected USB output.
- Android's native music output sample rate as a system reference value.

The snapshot is refreshed when Track details is opened. The native monitor also observes output-device add/remove callbacks and sends an update over the media method channel.

## Important semantics

These values describe connected-device capabilities, not the output format of the current PocketLink playback session. Android's device list is not proof that a particular device is the active route. The system mixer rate is a reference value, not the measured rate sent to a DAC.

A reported bit-perfect mixer profile means Android advertises that profile for the device. It does not mean PocketLink has opened an output using that profile.

PocketLink's current player remains `media_kit`/libmpv using its standard Android audio path. This change does not add exclusive USB access, direct USB PCM transport, sample-rate switching, or a verified bit-perfect signal path. Do not advertise those capabilities as implemented.

## Follow-up architecture

A genuine direct/bit-perfect path requires a playback-engine integration that owns decoded PCM and the output sink. It must negotiate a supported format, open the direct or bit-perfect route, handle USB detach/reconnect and focus changes, preserve seeking and queue transitions, and expose the actual sink format and route. It must also fall back cleanly to the existing media_kit path when the device or format is unsupported.
