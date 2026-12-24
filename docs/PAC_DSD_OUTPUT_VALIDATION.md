# PAC DSD Output and Hardware Validation

**Engine:** PocketLink Audio Core (PAC)  
**Developer:** Augztn  
**Status:** DoP implementation present; native DSD and physical DAC validation remain outstanding.

## Current output paths

PAC has two distinct DSD output modes:

1. **DSD-to-PCM:** DSF, DSDIFF/DFF, DST and DSD-flagged WavPack are decoded to DSD bytes and converted by PAC's streaming FIR path to signed integer PCM. This uses the ordinary Android AudioTrack output path.
2. **DoP over PCM:** PAC frames DSD bits into 24-bit PCM carrier samples. The current Android path attempts this only when Android 14+ exposes a matching USB `BIT_PERFECT` mixer profile, PocketLink selects that profile, the USB DAC is the expected media route, and the exact sample rate/channel/encoding match. The carrier is then sent through Android AudioTrack.

DoP is not native DSD. It transports DSD payload bits inside a PCM-shaped carrier. A DAC must recognize the DoP marker sequence and switch to DSD decoding. A successful AudioTrack write or Android mixer-profile selection does not prove that the DAC received or decoded DSD.

Current DoP coverage is limited to stereo/mono DSD64 and DSD128 carrier rates supported by the configured Android USB profile. DSD256 and higher DoP carrier rates are not enabled by the current Android output contract. DSD multichannel output is not enabled in the production playback session.

## Native DSD investigation result

The production output implementation is Android AudioTrack, whose input contract is PCM. It cannot accept PAC's raw DSD bitstream as a native DSD transport. Android's API 34 bit-perfect mixer profile is still a PCM format profile; using it for DoP does not create a native DSD endpoint.

A native DSD backend therefore requires a separate direct USB Audio Class implementation. At minimum it must:

- Obtain and release Android USB-device permission and interface ownership safely.
- Parse UAC descriptors and identify the DAC's DSD-capable streaming alternate settings and endpoint formats.
- Negotiate the device's clock source, sample rate, channel count, DSD packing/byte order and endpoint service interval.
- Schedule isochronous USB transfers with bounded buffers and correct packet sizing.
- Handle asynchronous completion, clock drift, underruns, suspend/resume, device reset, detach and permission revocation.
- Prove the DAC is in native DSD mode rather than PCM or DoP mode.

No direct-USB DSD transport is currently implemented. The PAC code must not label AudioTrack PCM or DoP as native DSD. A custom UAC backend is a separate engineering milestone, not a setting that can be enabled on the existing AudioTrack path.

## Physical DoP validation procedure

Run this only with a real USB DAC that explicitly documents DoP support. CI, emulators and Android's advertised mixer profiles are insufficient.

### Test setup

Record the following before testing:

| Field | Record |
|---|---|
| Phone model and Android build | Exact model/build |
| Android API level | Must be 34 or newer for this path |
| DAC model and firmware | Exact model/firmware |
| USB connection | Adapter, cable and power arrangement |
| DAC DoP support | DSD64 / DSD128 as documented |
| Android selected media route | Must identify the connected DAC |
| Preferred mixer profile | Exact sample rate, channel count and packed-S24 encoding |
| PAC source | File container, DSD rate, channel count and duration |

### DoP checks

1. Connect the DAC and confirm Android reports it as the selected media route, not merely as a connected USB device.
2. In PocketLink's audio output settings, select an advertised bit-perfect profile matching the intended DoP carrier. Confirm Android accepts and reports the preferred profile.
3. Play a known-good stereo DSD64 test file. The expected DoP carrier is 176.4 kHz, 24-bit packed PCM, two channels.
4. Confirm the DAC itself reports DSD64/DoP. An Android profile label alone is not sufficient.
5. Repeat with a known-good DSD128 file. The expected carrier is 352.8 kHz, 24-bit packed PCM, two channels. Skip this test if the DAC does not advertise that exact profile.
6. Repeat with DSF, uncompressed DSDIFF/DFF, DST-compressed DSDIFF and DSD-flagged WavPack where matching test files are available.
7. Verify the DAC returns to ordinary PCM mode after stopping DoP playback and that ordinary PCM playback remains functional.
8. Unplug the DAC during playback. PAC must stop the failed DoP session cleanly and must not continue claiming that DoP is active. Reconnect and verify a fresh route/profile negotiation.
9. Repeat play, pause, resume, stop and rapid track replacement. Record audible glitches, disconnect recovery, unexpected mode changes and any false format report.

### Evidence required for sign-off

A DoP test passes only when the DAC's own display/telemetry or an independent USB protocol capture confirms the expected DSD mode and carrier format. Record the test file's known source rate and checksum, the Android profile, the DAC-reported mode, and any capture evidence.

A native DSD test cannot pass until a direct USB native-DSD backend exists. It then requires the same device/firmware matrix plus evidence that the USB stream uses the DAC's native DSD interface mode and is not DoP.

## Current verification boundary

- Software tests can verify DSD container parsing, DST frame decoding, CRC handling, FIR output, DoP marker framing, JNI dispatch and Android output negotiation logic.
- Android CI can build the native library and run emulator/unit tests, but cannot establish the physical USB signal path.
- No physical DAC was connected for this implementation pass. DoP hardware delivery and native DSD remain unverified.
