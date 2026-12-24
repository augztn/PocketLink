# PocketLink Audio Core (PAC)

**Engine:** PocketLink Audio Core (PAC Engine)  
**Developer credit:** Augztn

PAC is the native decoding and output path for eligible local audio queues on Android. Flutter owns application interaction, queue metadata and media-session presentation. Rust owns codec/container decoding and DSD conversion; JNI transfers PCM through direct buffers; Kotlin owns the Android AudioTrack render lifecycle.

## Implemented

### Decoder coverage

- Symphonia 0.6.1 formats/codecs enabled by the crate, including WAV/AIFF demuxing, FLAC, ALAC, AAC, ADPCM, MPEG audio, Vorbis, Opus, CAF, ISO/MP4, Matroska/WebM and Ogg.
- Dedicated WAV and AIFF readers preserve supported 16-, packed 24- and 32-bit integer PCM.
- Monkey's Audio (APE) streaming decode with integer PCM output and sample seeking.
- WavPack integer PCM streaming decode, source-depth-aware S16/S24/S32 output, and seeking. Mono/stereo/5.1/7.1 channel layouts are wired through the production Android AudioTrack session. Hybrid files without their correction stream fail closed rather than silently playing lossy base data.
- WavPack DSD-flagged input is decoded through the PAC DSD-to-PCM path. This is not native DSD output.
- DSF and DSDIFF/DFF parsing and bounded streaming for uncompressed DSD.
- DSDIFF DST frame indexing, frame decoding and optional DSTC CRC verification.
- Streaming DSD-to-PCM FIR conversion for DSF, uncompressed DSDIFF and DST-backed DSDIFF.

Codec support means the source implementation exists; it does not imply every codec profile, channel layout, sample depth or damaged-file variant has been validated. The Android DSD PCM bridge currently accepts mono and stereo; multichannel WavPack integer PCM is supported for 5.1 and 7.1 output. CI downloads the CC0 synthetic DST feature corpus, extracts stereo and six-channel compressed DSDIFF tracks, and creates independent uncompressed DSDIFF references with the GPL-2.0-or-later pysacd utility in a temporary test-only virtual environment. PAC decodes every DST frame and compares the resulting PCM sample-for-sample with the independent DSD reference; embedded DSTC CRCs are also checked wherever the extracted track contains them. The GPL utility is not a Cargo dependency, is not linked or packaged, and is not used at runtime. These are synthetic conformance signals, not recordings from a commercial disc.

### Native DSP processing

- A bounded Rust DSP stage is available in the PAC PCM pipeline. It is opt-in and runs after source decoding and any resampling, before final PCM encoding.
- The processing core includes 10 parametric biquad bands, low/high shelves, preamp, stereo crossfeed, mid/side width, a soft-knee compressor and an optional peak-control stage. Filter state is retained across bounded PCM blocks; processing reuses preallocated state and does not allocate in the sample loop.
- Android can change the active PAC session between Off, Bass, Vocal and Warm profiles, or apply custom 10-band peaking EQ (31 Hz–16 kHz, ±12 dB per band), bass/treble shelves (±12 dB), headphone crossfeed (0–100%), stereo width (0–160%), and compressor/soft peak-control settings through JNI. Custom settings are persisted by Flutter and restored on the next eligible PCM session. ReplayGain is opt-in and is applied in the PAC PCM pipeline for Symphonia, custom WAV/AIFF, and WavPack PCM sources. Symphonia reads standard ReplayGain metadata; custom WAV/AIFF readers inspect ID3v2.3/v2.4 TXXX frames in ID3 chunks; WavPack reads its text metadata tags. Track gain takes precedence over album gain, and only the matching track/album peak is paired with the selected gain. Positive ReplayGain is capped using the matching linear sample-peak metadata with a 1 dB sample-peak margin; if the selected gain has no valid peak, positive gain is capped at 0 dB. This is a metadata-based sample-peak ceiling, not measured peak analysis, lookahead limiting, or EBU true-peak limiting, and it provides no inter-sample clipping guarantee. The resulting gain is combined with the current DSP preamp and clamped to the supported preamp range. Untagged sources retain the RAW byte-exact path; DoP is always excluded.
- Custom DSP reserves preamp headroom for positive EQ and shelf gains plus the crossfeed/stereo-width gain, with an 18 dB combined processing-headroom ceiling. Compressor threshold/ratio/knee and soft peak-control are PCM-only. The filter state remains native and stateful across PCM blocks; slider updates are sent when the user releases a control rather than for every drag event.
- DSP defaults to Off. Off retains the existing byte-exact RAW path when no format transform is required. Enabling DSP uses a processed PCM plan and necessarily changes sample values; it must not be described as bit-perfect.
- DoP carrier sessions reject non-Off DSP settings. DoP is not decoded into ordinary PCM for this control and its carrier bytes are not modified.
- The current Audio Lab exposes the four built-in profiles, editable EQ and tone shelves, crossfeed, stereo width, compressor threshold/ratio/knee/attack/release, and soft peak-control. ReplayGain metadata is supported by Symphonia, custom WAV/AIFF ID3 chunks, and WavPack PCM text tags. Unsupported or malformed ID3 variants are ignored without failing audio decoding. APE and specialized DSD readers do not currently expose ReplayGain tags. User-named presets and named BS2B crossfeed presets are not yet exposed. The peak-control stage is a bounded soft saturator, not a lookahead or true-peak limiter. The limiter and compressor require additional objective audio-quality validation before they should be treated as mastering-grade processors.

### Android/JNI playback

- JNI opens local paths and seekable SAF file descriptors. Native code owns file I/O and decoding.
- Decoded PCM is written into caller-owned direct ByteBuffers; PCM sample buffers do not pass through Flutter platform channels.
- Kotlin streams the decoder output to Android AudioTrack with bounded buffers, cancellation-aware non-blocking writes, pause/resume, flush, stop, seek and session teardown. A timed-out renderer join defers decoder release until any in-flight native read returns and the renderer exits, avoiding concurrent JNI close/read and leaked descriptors.
- Android 12+ can request packed S24 and integer S32 AudioTrack output. On Android 11, unsupported integer formats use PCM_FLOAT conversion. S16 remains native; packed S24 is exactly representable in float32, while S32-to-float has at most 24 significant bits and therefore cannot preserve all 32 integer bits.
- The Android PAC bridge is built for API 30 (Android 11) in CI.

### Flutter production integration

- The app-scoped PersistentAudioPlayer selects PAC for Android music queues whose items all resolve to local paths and when the configured output is Android's system output at normal playback speed.
- Flutter routes play, pause, seek, stop, track changes and media-session controls through the PAC adapter.
- Android serializes PAC start, pause, resume, seek and stop commands on a dedicated single-thread control executor. Decoder opening, AudioTrack preparation and renderer shutdown therefore do not block the platform method-call thread, while command order remains deterministic across track replacement. Method-channel results are returned on Android's main executor.
- PAC startup emits `pac.startup.completed` or `PAC startup failed` diagnostics with total duration, optional output-profile detection duration, PAC start method-channel round-trip duration, DoP request/activation state and queue index. These timings distinguish output-profile inspection from decoder/AudioTrack startup without logging media paths or other source identifiers.
- MPV remains the queue/position shadow and automatic fallback. A PAC failure restores MPV output at the current position.

### Now Playing output switcher and pipeline inspector

- The Now Playing output sheet uses the shared GlassTheme/GlassSurface material with a translucent frosted surface, compact route rows, a slim, knobless media-volume track with low- and high-volume icons aligned to the progress scrubber's 24 dp horizontal inset and a connected vertical Audio Pipeline timeline. Device hot-plug updates arrive through the existing AudioDeviceCallback stream; the route snapshot is refreshed when the app resumes from Android's output switcher.
- Android output enumeration is filtered to user-selectable speaker, wired, USB, HDMI and Bluetooth sinks. Internal sinks such as `TYPE_REMOTE_SUBMIX` are excluded; duplicate rows with the same route and normalized device name are collapsed. The built-in output is always labelled **This phone**, not the handset model name.
- Tapping a local output row opens only Android's media-output switcher intent. PocketLink no longer falls back to the generic volume panel or Bluetooth settings, which are not output pickers. The System UI action remains OEM-dependent; unsupported builds receive an in-app error instead of being redirected to Sound and vibration.
- The Cast row starts Google Cast Framework discovery and displays discovered routes in PocketLink's own frosted scanner modal. Selecting a route asks AndroidX MediaRouter to select it. The SDK dependency is `play-services-cast-framework:23.0.0`; Cast discovery requires compatible Google Play services and network visibility of the receiver. On Android 17 (API 37) when targeting SDK 37+, PocketLink requests `ACCESS_LOCAL_NETWORK` only after the user taps Cast. Android's system output switcher is the privacy-preserving alternative that avoids broad local-network access.
- Cast route discovery and session selection are implemented; the active Cast session is reported separately from Android's actual audio route. **Current-track media handoff and remote transport-control synchronization are not yet implemented.** Selecting a Cast route therefore establishes a Cast session but does not transfer PocketLink's current MPV/PAC stream to the receiver; the output panel explicitly keeps the phone route visible.
- The sheet includes the live Android system media-volume control (not merely MPV player gain) and Audio Pipeline drill-down. The full Audio Lab remains available from Settings and retains output-driver selection, Android USB mixer profiles, USB descriptor details, playback rate, engine diagnostics and refresh controls. Its floating mini-player is suppressed while Audio Lab is visible so it cannot cover Quick setup.
- The Audio Pipeline inspector uses a vertical signal-path timeline for track/source metadata, decoder, resampler, DSP and output device. Missing telemetry is shown as a concise em dash. Player volume is displayed on its native 0–100 scale; active renderer telemetry is kept separate from the configured output driver. Bit-exact delivery and physical DAC output are never claimed from capability metadata alone.
### Now Playing output diagnostics

- The Now Playing morph interpolates the cover from the measured mini-player thumbnail rectangle to the full-width hero rectangle; the title marquee and horizontal track-swipe pager remain idle until the player is fully expanded. Discover hero artwork now fades to exact black at its bottom edge, and hero pages are not scaled during horizontal paging (which previously exposed the dark PageView viewport as a vertical seam).
- The Now Playing Audio Output panel and its Cast/Audio Pipeline sub-modals are rendered in the same expanded-player overlay stack. Opening either sub-modal does not push a root-Navigator route, dismiss the output sheet or collapse Now Playing; Done, outside-tap and Android Back close only the top sub-modal and return to the still-open output sheet. Cast discovery is guarded against repeated taps while startup is pending. The compact output summary below the player controls reflects the active renderer and PCM format instead of a fixed placeholder. The Up next queue is also rendered in that expanded-player stack rather than pushed onto the root Navigator, so opening or dismissing Queue cannot collapse Now Playing or pop the underlying Discover/Connect route; Android Back closes Queue first, and selecting a track closes the panel before jumping within the existing queue.
- The panel identifies the current queue item's title and artist, the original source codec, bitrate, bit depth (only when the host or media source reports it), sample rate, channel count and container, the active renderer (PAC or MPV), PAC's active AudioTrack output encoding/sample rate/channel count and live `AudioTrack.routedDevice` when PAC owns output, and Android's reported route/device capabilities. Source metadata is reloaded when the queue track changes while the panel is open. Server-backed source metadata is also requested for cached copies when their original server path remains available; decoder/source fields are not inferred from the Android output format. Android 11's S24/S32-to-Float32 conversion is reported as Float32 rather than the decoder's source encoding. For MPV, Android's detected route is a system report/estimate, not a per-stream route measurement. The panel's refresh control re-reads the active renderer parameters and route snapshot while keeping Now Playing open, which is useful after changing tracks or waiting for Android route selection to settle.
- When PAC is active, MPV is only the queue/timeline shadow; its `audioOutParams` must not be presented as the PCM format reaching Android AudioTrack. When PAC is inactive, the panel reads MPV's active output parameters.
- Android-reported device capabilities and route names are not proof of the physical DAC's negotiated format or bit-perfect delivery.
- Server-hosted and Discover network streams, mixed queues, non-Android targets, AAudio mode and non-unit playback speed remain on MPV.

## DoP status

- Stateless DoP pack/unpack helpers validate alternating 0x05/0xFA markers and packed S24 framing.
- A stateful, allocation-free streaming DoP encoder now preserves marker phase across caller-sized blocks.
- Dedicated streaming DoP sources now cover DSD-flagged WavPack, DSF, and DSDIFF/DFF in both uncompressed DSD and DST-compressed forms. DSF LSB-first bytes are bit-reversed; DSDIFF and decoded DST bytes remain MSB-first. Marker phase is retained across bounded reads.
- Android 14+ DoP output uses the Android-managed USB AudioTrack route only when the user has configured an exact USB `AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT` profile matching carrier sample rate, channel mask, channel count and packed-S24 encoding. PAC only attempts DoP for a matching configured profile; unsupported containers, mismatched profiles and unsupported carrier rates fall back to the ordinary PAC decoder path (DSD-to-PCM for DSD sources).
- The current Android output ceiling supports DSD64 and DSD128 DoP carriers (176.4 kHz and 352.8 kHz). Higher-rate DoP carriers are rejected by the current AudioTrack format contract.
- Android documents BIT_PERFECT as bypassing mixing, volume adjustment and audio effects and sending data unchanged to the HAL/USB device. This is a framework-level contract, not physical DAC verification: https://developer.android.com/media/platform/improve-audio-playback.

## Not implemented / not verified

- Direct USB UAC1/UAC2/UAC3 output, USB permission/ownership, descriptor and clock negotiation, isochronous transfer scheduling, feedback pacing, detach recovery and DAC hardware volume.
- Native DSD output and physical DAC verification.
- Native DSD transport. Android's documented BIT_PERFECT path supports DSD-over-PCM; it does not implement native DSD.
- A redistribution-cleared WavPack DSD recording/reference fixture. The current WavPack DSD/DoP tests use generated fixtures.
- Multichannel DSF/DSDIFF DSD playback through the current Android JNI output path.
- Seeking within DSF/DSDIFF DSD streams; the current DSD PCM stream path is sequential.
- The production JNI decoder handle now executes a validated RAW `FormatPlan` through `PcmProcessingPipeline`, preserving source PCM bytes. Adaptive/Custom resampling and encoding conversion are not yet selected from Android output capabilities or exposed as playback settings. The separate Rust SPSC producer-worker scheduler remains a tested primitive rather than the production scheduler.
- PAC-owned gapless transitions and a PAC-native queue clock. MPV currently supplies queue timing and track transitions.
- Physical-device validation of long playback, background recovery, DAC detach/reconnect, USB DAC formats, DoP or native DSD.

## Direct USB architecture and licensing

Android 14+ provides an Android-managed DoP-over-PCM route through `AudioMixerAttributes`. When an app's AudioTrack format matches the preferred USB mixer profile, Android attaches playback to that output stream. With `BIT_PERFECT`, Android documents that no mixing, volume adjustment or audio effect is applied and the data is sent as-is to the HAL and USB device. This is not a custom direct-USB backend and does not provide native DSD. See https://developer.android.com/media/platform/improve-audio-playback.

A separate direct USB backend remains necessary for native DSD or transports not supported by Android's managed mixer path. USB Audio Class playback uses isochronous transfers and asynchronous devices may require feedback-paced scheduling; a device list or Android mixer capability report is not evidence of direct USB ownership. Android's USB Audio documentation describes the class transport and its isochronous behavior: https://source.android.com/docs/core/audio/usb.

AAudio remains a separate Android-managed output candidate for low-latency PCM, not a direct USB driver and not the current DoP path. The NDK supports exclusive sharing mode and packed 24-bit PCM; an opened stream must be queried for its actual sharing mode, format, sample rate, channel count and routed device. AAudio does not provide native DSD. See https://developer.android.com/ndk/guides/audio/aaudio/aaudio and https://developer.android.com/ndk/reference/group/audio.

The recently researched `usbdac-core` project exposes PCM, DoP and native DSD over usbfs, but its workspace manifest declares GPL-3.0-only. Its GPL-3.0-only licence is compatible in principle with PAC's GPL-3.0-only choice. Before adopting it, review the exact source revision, notices, build dependencies and whether integration creates a combined work; do not copy upstream source until that review and the technical integration plan are complete. PAC must still use a separately licensed implementation or a clean-room transport built from the USB Audio Class specifications. Do not copy upstream source into PAC under the guise of reference use.

## Release gates

1. Keep MPV fallback available until PAC local playback is repeatedly validated on Android 11 and later.
2. Preserve source sample values and source precision where the selected output can represent them; report any platform conversion accurately.
3. Describe DoP only as an Android-managed USB BIT_PERFECT mixer route when the exact configured profile is accepted; do not call it a custom direct-USB backend or claim physical DAC verification.
4. Keep native DSD unavailable. It requires a separately implemented and physically validated transport; DoP support does not imply native DSD support.
5. Run Rust tests, Flutter analysis/tests, Android APK/ABI builds and physical-device tests. A green CI build is not a substitute for DAC hardware validation.


## Track actions and Now Playing navigation

Music-library track actions include **Open in Now Playing** alongside Play next, Add to queue, Download, Delete, and Favorite. Opening the currently active local track reveals the existing global player overlay without creating a second playback session. Selecting a different local track opens it through the existing persistent queue and then reveals that same overlay.

Discover track actions include **Open in Now Playing** alongside Play, Speed Dial, Radio, and Lyrics. If the selected Discover track is already active or still resolving, the action reveals the existing overlay; otherwise it starts that track through the existing Discover playback resolver. The Play action remains unchanged.

Android Back is handled by the global media overlay and the active Now Playing screen. A modal menu/dialog gets first dismissal through its own route. Within Now Playing, Back closes the cast/audio-pipeline subpanel, then Audio Output, then Queue, then Lyrics; a subsequent Back collapses Now Playing to the underlying screen. Collapsing the overlay does not stop audio or discard the queue.
