# PocketLink Audio Core (PAC)

**Engine:** PocketLink Audio Core (PAC Engine)  
**Developer credit:** Augztn

PAC is the native decoding and output path for eligible local audio queues on Android. Flutter owns application interaction, queue metadata and media-session presentation. Rust owns codec/container decoding and DSD conversion; JNI transfers PCM through direct buffers; Kotlin owns the Android AudioTrack render lifecycle.

## Implemented

### Decoder coverage

- Symphonia 0.6.1 formats/codecs enabled by the crate, including WAV/AIFF demuxing, FLAC, ALAC, AAC, ADPCM, MPEG audio, Vorbis, Opus, CAF, ISO/MP4, Matroska/WebM and Ogg.
- Dedicated WAV and AIFF readers preserve supported 16-, packed 24- and 32-bit integer PCM.
- Monkey's Audio (APE) streaming decode with integer PCM output and sample seeking.
- WavPack integer PCM streaming decode, source-depth-aware S16/S24/S32 output, and seeking. Hybrid files without their correction stream fail closed rather than silently playing lossy base data.
- WavPack DSD-flagged input is decoded through the PAC DSD-to-PCM path. This is not native DSD output.
- DSF and DSDIFF/DFF parsing and bounded streaming for uncompressed DSD.
- DSDIFF DST frame indexing, frame decoding and optional DSTC CRC verification.
- Streaming DSD-to-PCM FIR conversion for DSF, uncompressed DSDIFF and DST-backed DSDIFF.

Codec support means the source implementation exists; it does not imply every codec profile, channel layout, sample depth or damaged-file variant has been validated. The Android DSD PCM bridge currently accepts mono and stereo. CI downloads the CC0 synthetic DST feature corpus, extracts stereo and six-channel compressed DSDIFF tracks, and creates independent uncompressed DSDIFF references with the GPL-2.0-or-later pysacd utility in a temporary test-only virtual environment. PAC decodes every DST frame and compares the resulting PCM sample-for-sample with the independent DSD reference; embedded DSTC CRCs are also checked wherever the extracted track contains them. The GPL utility is not a Cargo dependency, is not linked or packaged, and is not used at runtime. These are synthetic conformance signals, not recordings from a commercial disc.

### Android/JNI playback

- JNI opens local paths and seekable SAF file descriptors. Native code owns file I/O and decoding.
- Decoded PCM is written into caller-owned direct ByteBuffers; PCM sample buffers do not pass through Flutter platform channels.
- Kotlin streams the decoder output to Android AudioTrack with bounded buffers, cancellation-aware non-blocking writes, pause/resume, flush, stop, seek and session teardown.
- Android 12+ can request packed S24 and integer S32 AudioTrack output. On Android 11, unsupported integer formats use PCM_FLOAT conversion. S16 remains native; packed S24 is exactly representable in float32, while S32-to-float has at most 24 significant bits and therefore cannot preserve all 32 integer bits.
- The Android PAC bridge is built for API 30 (Android 11) in CI.

### Flutter production integration

- The app-scoped PersistentAudioPlayer selects PAC for Android music queues whose items all resolve to local paths and when the configured output is Android's system output at normal playback speed.
- Flutter routes play, pause, seek, stop, track changes and media-session controls through the PAC adapter.
- MPV remains the queue/position shadow and automatic fallback. A PAC failure restores MPV output at the current position.
- Server-hosted and Discover network streams, mixed queues, non-Android targets, AAudio mode and non-unit playback speed remain on MPV.

## DoP status

- Stateless DoP pack/unpack helpers validate alternating 0x05/0xFA markers and packed S24 framing.
- A stateful, allocation-free streaming DoP encoder now preserves marker phase across caller-sized blocks.
- A dedicated DoP carrier-format type describes packed-S24 rates for DSD64 through DSD1024 without incorrectly applying the ordinary PCM 384 kHz ceiling.
- DoP bytes are not yet routed to a physical output backend. Android AudioTrack is not treated as a bit-perfect DoP transport: the system mixer may alter the carrier, and Android 11's float fallback would destroy DoP marker framing.

## Not implemented / not verified

- Direct USB UAC1/UAC2/UAC3 output, USB permission/ownership, descriptor and clock negotiation, isochronous transfer scheduling, feedback pacing, detach recovery and DAC hardware volume.
- Native DSD output and physical DAC verification.
- DoP transport to a direct USB backend.
- A genuine, redistribution-cleared compressed DST test fixture and reference-output comparison.
- A genuine external WavPack DSD fixture/reference comparison.
- Multichannel DSF/DSDIFF DSD playback through the current Android JNI output path.
- Seeking within DSF/DSDIFF DSD streams; the current DSD PCM stream path is sequential.
- PAC's Rust format-planning/DSP/resampling pipeline is not yet connected to the production JNI-to-AudioTrack path. The current production path emits the decoder's negotiated PCM directly.
- PAC-owned gapless transitions and a PAC-native queue clock. MPV currently supplies queue timing and track transitions.
- Physical-device validation of long playback, background recovery, DAC detach/reconnect, USB DAC formats, DoP or native DSD.

## Direct USB architecture and licensing

Direct USB must be a separate backend from AudioTrack. USB Audio Class playback uses isochronous transfers and asynchronous devices may require feedback-paced scheduling; a device list or Android mixer capability report is not evidence of direct USB ownership or bit-perfect delivery. Android's USB Audio documentation describes the class transport and its isochronous behavior: https://source.android.com/docs/core/audio/usb.

AAudio is a separate Android-managed output candidate, not a direct USB driver. The NDK supports exclusive sharing mode and packed 24-bit PCM; an opened stream must be queried for its actual sharing mode, format, sample rate, channel count and routed device. Hardware-format and hardware-sample-rate queries are only available from API 34, so Android 11 cannot prove the hardware endpoint is consuming the requested DoP carrier unchanged. AAudio exclusive mode can be investigated for low-latency PCM and, on API 34+, guarded DoP experiments; it is not evidence of bit-perfect output and does not provide native DSD. See https://developer.android.com/ndk/guides/audio/aaudio/aaudio and https://developer.android.com/ndk/reference/group/audio.

The recently researched `usbdac-core` project exposes PCM, DoP and native DSD over usbfs, but its workspace manifest declares GPL-3.0-only. It is therefore not a dependency candidate for this MIT PAC crate without an explicit project licensing decision. PAC must use a separately licensed implementation or a clean-room transport built from the USB Audio Class specifications. Do not copy upstream source into PAC under the guise of reference use.

## Release gates

1. Keep MPV fallback available until PAC local playback is repeatedly validated on Android 11 and later.
2. Preserve source sample values and source precision where the selected output can represent them; report any platform conversion accurately.
3. Never label Android-managed AudioTrack as bit-perfect or direct USB.
4. Do not expose DoP/native DSD as working playback modes until a direct USB backend negotiates the actual DAC format and streams verified payloads.
5. Run Rust tests, Flutter analysis/tests, Android APK/ABI builds and physical-device tests. A green CI build is not a substitute for DAC hardware validation.
