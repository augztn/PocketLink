package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioMixerAttributes
import android.media.AudioTrack
import android.os.Build
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicLong

/**
 * Android PCM output boundary for PAC.
 *
 * The backend preserves the decoder's signed little-endian S16, packed S24 or
 * S32 output. Android 11 uses PCM_FLOAT conversion when packed S24/S32
 * AudioTrack encodings are unavailable; Android 12+ keeps native integer PCM.
 */
internal class PacAudioTrackOutput(
    private val context: Context? = null,
) : PacPlaybackOutput {
    @Volatile
    private var audioTrack: AudioTrack? = null

    @Volatile
    private var playing = false

    @Volatile
    private var activeFrameBytes = 0

    @Volatile
    private var activeConfig: PacAudioTrackConfig? = null

    @Volatile
    private var expectedDopDevice: AudioDeviceInfo? = null

    @Volatile
    private var dopRouteVerified = false

    private var floatScratch: ByteBuffer? = null

    @Volatile
    private var pendingFloatSource: ByteBuffer? = null

    @Volatile
    private var pendingFloatGeneration = -1L

    private val generation = AtomicLong(0)

    override val routedDeviceName: String?
        get() {
            val device = audioTrack?.routedDevice ?: return null
            return device.productName.toString().trim().takeIf { it.isNotEmpty() }
                ?: when (device.type) {
                    AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Phone speaker"
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> "Wired headphones"
                    AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired headset"
                    AudioDeviceInfo.TYPE_USB_DEVICE,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                    AudioDeviceInfo.TYPE_USB_ACCESSORY -> "USB audio device"
                    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "Bluetooth audio"
                    AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "Bluetooth headset"
                    AudioDeviceInfo.TYPE_HDMI -> "HDMI audio"
                    else -> "Android audio output"
                }
        }

    override val routedDeviceType: Int?
        get() = audioTrack?.routedDevice?.type

    override fun prepare(sampleRateHz: Int, channelCount: Int, encodingCode: Int) =
        prepare(sampleRateHz, channelCount, encodingCode, false)

    @Synchronized
    override fun prepare(
        sampleRateHz: Int,
        channelCount: Int,
        encodingCode: Int,
        isDopCarrier: Boolean,
    ) {
        stop()
        val config = PacAudioTrackFormat.resolve(
            sampleRateHz = sampleRateHz,
            channelCount = channelCount,
            encodingCode = encodingCode,
            androidApi = Build.VERSION.SDK_INT
        )
        val dopDevice = if (isDopCarrier) {
            check(Build.VERSION.SDK_INT >= 34) {
                "DoP requires Android 14 or newer for USB BIT_PERFECT mixer attributes."
            }
            requireBitPerfectUsbRoute(config)
        } else {
            null
        }
        val reportedMinimumBytes = AudioTrack.getMinBufferSize(
            config.sampleRateHz,
            config.channelMask,
            config.encoding
        )
        val minimumBytes = if (reportedMinimumBytes > 0) {
            reportedMinimumBytes
        } else if (isDopCarrier) {
            // Some Android audio HALs do not report high-rate USB formats
            // through the default-device query even when the selected USB
            // BIT_PERFECT mixer profile explicitly advertises the format.
            config.outputBytesPerFrame * 4096
        } else {
            error("Android AudioTrack rejected the PAC PCM output format ($reportedMinimumBytes).")
        }

        val outputFrameBytes = config.outputBytesPerFrame
        val minimumAligned = ((minimumBytes + outputFrameBytes - 1) / outputFrameBytes) * outputFrameBytes
        val latencyBufferBytes = config.sampleRateHz / 10 * outputFrameBytes
        val bufferBytes = maxOf(minimumAligned * 2, latencyBufferBytes)

        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(config.sampleRateHz)
                    .setChannelMask(config.channelMask)
                    .setEncoding(config.encoding)
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(bufferBytes)
            .build()

        check(track.state == AudioTrack.STATE_INITIALIZED) {
            track.release()
            "Android could not initialize the PAC AudioTrack output."
        }
        if (dopDevice != null) {
            check(track.setPreferredDevice(dopDevice)) {
                track.release()
                "Android rejected the USB route required for DoP output."
            }
        }
        audioTrack = track
        activeFrameBytes = config.bytesPerFrame
        activeConfig = config
        expectedDopDevice = dopDevice
        dopRouteVerified = dopDevice == null
        playing = false
        generation.incrementAndGet()
    }

    @Synchronized
    override fun play() {
        val track = checkNotNull(audioTrack) { "PAC AudioTrack is not prepared." }
        track.play()
        playing = true
    }

    @Synchronized
    override fun pause() {
        val track = audioTrack ?: return
        playing = false
        track.pause()
    }

    /**
     * Writes one complete PCM block. Uses non-blocking writes so pause/stop
     * can invalidate a pending write instead of waiting on a paused sink.
     */
    override fun write(pcm: ByteBuffer): Int {
        require(pcm.isDirect) { "PAC AudioTrack requires a direct PCM buffer." }
        val track = checkNotNull(audioTrack) { "PAC AudioTrack is not prepared." }
        if (!playing) {
            throw InterruptedException("PAC AudioTrack write paused before output.")
        }
        val inputFrameBytes = activeFrameBytes
        check(inputFrameBytes > 0) { "PAC AudioTrack has no active PCM frame format." }
        require(pcm.remaining() % inputFrameBytes == 0) {
            "PAC PCM block is not aligned to complete output frames."
        }

        val token = generation.get()
        val initialBytes = pcm.remaining()
        val config = checkNotNull(activeConfig) { "PAC AudioTrack format is unavailable." }
        verifyDoPRouteBeforeCarrierWrite(track)
        val output = if (config.requiresFloatConversion) {
            val pending = floatScratch
            if (pendingFloatSource === pcm && pendingFloatGeneration == token &&
                pending?.hasRemaining() == true
            ) {
                pending
            } else {
                check(pendingFloatSource == null || pendingFloatGeneration != token) {
                    "PAC received a new PCM block before the previous converted block finished."
                }
                convertToFloat(pcm, config).also {
                    pendingFloatSource = pcm
                    pendingFloatGeneration = token
                }
            }
        } else {
            pcm
        }
        while (output.hasRemaining()) {
            if (generation.get() != token || audioTrack !== track || !playing) {
                throw InterruptedException("PAC AudioTrack write was cancelled by an output state change.")
            }
            val written = track.write(output, output.remaining(), AudioTrack.WRITE_NON_BLOCKING)
            when {
                written < 0 -> error("PAC AudioTrack write failed with status $written.")
                written == 0 -> Thread.sleep(2)
            }
        }
        if (config.requiresFloatConversion) {
            // Keep the converted block and its position across pause/resume.
            // The source buffer is consumed only after the whole float block
            // reaches AudioTrack, so a paused partial write cannot drop frames.
            pcm.position(pcm.limit())
            pendingFloatSource = null
            pendingFloatGeneration = -1L
        }
        return initialBytes
    }

    @Synchronized
    override fun flush() {
        val track = audioTrack ?: return
        playing = false
        generation.incrementAndGet()
        pendingFloatSource = null
        pendingFloatGeneration = -1L
        track.pause()
        track.flush()
    }

    @Synchronized
    override fun stop() {
        playing = false
        generation.incrementAndGet()
        pendingFloatSource = null
        pendingFloatGeneration = -1L
        val track = audioTrack
        audioTrack = null
        activeFrameBytes = 0
        activeConfig = null
        expectedDopDevice = null
        dopRouteVerified = false
        if (track != null) {
            runCatching { track.pause() }
            runCatching { track.flush() }
            runCatching { track.stop() }
            track.release()
        }
    }

    /**
     * A preferred device is only a routing request. Do not send a DoP carrier
     * until AudioTrack reports that the stream is actually routed to that DAC.
     */
    private fun verifyDoPRouteBeforeCarrierWrite(track: AudioTrack) {
        if (dopRouteVerified) return
        check(Build.VERSION.SDK_INT >= 23) {
            "DoP route verification requires Android audio-device routing support."
        }
        val expected = checkNotNull(expectedDopDevice) {
            "DoP output has no selected USB DAC."
        }
        val deadline = System.nanoTime() + DOP_ROUTE_TIMEOUT_NANOS
        var routed = track.routedDevice
        while (routed?.id != expected.id && System.nanoTime() < deadline) {
            if (!playing || audioTrack !== track) {
                throw InterruptedException("DoP route verification was cancelled.")
            }
            Thread.sleep(DOP_ROUTE_POLL_MILLIS)
            routed = track.routedDevice
        }
        check(isExpectedDoPRoute(expected.id, routed?.id)) {
            "Android did not route the DoP AudioTrack to the selected USB DAC; carrier output was blocked."
        }
        dopRouteVerified = true
    }

    @androidx.annotation.RequiresApi(34)
    private fun requireBitPerfectUsbRoute(config: PacAudioTrackConfig): AudioDeviceInfo {
        require(config.encoding == AudioFormat.ENCODING_PCM_24BIT_PACKED) {
            "DoP requires packed 24-bit PCM carrier output."
        }
        val appContext = checkNotNull(context) {
            "DoP output requires the Android audio service context."
        }
        val manager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build()
        val usbTypes = setOf(
            AudioDeviceInfo.TYPE_USB_DEVICE,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_USB_ACCESSORY
        )
        val device = manager.getAudioDevicesForAttributes(attributes)
            .firstOrNull { it.isSink && it.type in usbTypes }
            ?: error("DoP requires Android media routing to an attached USB DAC.")
        val preferred = manager.getPreferredMixerAttributes(attributes, device)
            ?: error("Configure a USB BIT_PERFECT mixer profile before DoP playback.")
        val format = preferred.format
        check(preferred.mixerBehavior == AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT) {
            "The selected USB mixer profile is not BIT_PERFECT."
        }
        check(
            format.sampleRate == config.sampleRateHz &&
                format.channelCount == config.channelCount &&
                format.channelMask == config.channelMask &&
                format.encoding == AudioFormat.ENCODING_PCM_24BIT_PACKED
        ) {
            "The configured USB BIT_PERFECT profile does not match the DoP carrier format."
        }
        check(manager.getSupportedMixerAttributes(device).any { candidate ->
            candidate.mixerBehavior == AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT &&
                candidate.format.sampleRate == config.sampleRateHz &&
                candidate.format.channelCount == config.channelCount &&
                candidate.format.channelMask == config.channelMask &&
                candidate.format.encoding == AudioFormat.ENCODING_PCM_24BIT_PACKED
        }) {
            "The USB DAC no longer advertises the configured BIT_PERFECT profile."
        }
        return device
    }

    private fun convertToFloat(source: ByteBuffer, config: PacAudioTrackConfig): ByteBuffer {
        val sampleCount = source.remaining() / config.bytesPerSample
        val outputBytes = Math.multiplyExact(sampleCount, Float.SIZE_BYTES)
        var target = floatScratch
        if (target == null || target.capacity() < outputBytes) {
            target = ByteBuffer.allocateDirect(outputBytes).order(ByteOrder.LITTLE_ENDIAN)
            floatScratch = target
        }
        target.clear()
        target.limit(outputBytes)
        val input = source.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        when (config.sourceEncodingCode) {
            3 -> while (input.hasRemaining()) {
                var sample = (input.get().toInt() and 0xff) or
                    ((input.get().toInt() and 0xff) shl 8) or
                    ((input.get().toInt() and 0xff) shl 16)
                if ((sample and 0x800000) != 0) sample = sample or -0x1000000
                target.putFloat(sample / 8_388_608f)
            }
            4 -> while (input.hasRemaining()) {
                target.putFloat(input.int / 2_147_483_648f)
            }
            else -> error("PAC float conversion received an unsupported source encoding.")
        }
        target.flip()
        return target
    }

    override fun close() = stop()

    private companion object {
        const val DOP_ROUTE_TIMEOUT_NANOS = 1_000_000_000L
        const val DOP_ROUTE_POLL_MILLIS = 10L
    }

}

internal fun isExpectedDoPRoute(expectedDeviceId: Int, routedDeviceId: Int?): Boolean =
    routedDeviceId == expectedDeviceId

internal data class PacAudioTrackConfig(
    val sampleRateHz: Int,
    val channelCount: Int,
    val channelMask: Int,
    val encoding: Int,
    val bytesPerSample: Int,
    val sourceEncodingCode: Int,
    val requiresFloatConversion: Boolean,
) {
    val bytesPerFrame: Int
        get() = channelCount * bytesPerSample

    val outputBytesPerSample: Int
        get() = if (requiresFloatConversion) Float.SIZE_BYTES else bytesPerSample

    val outputBytesPerFrame: Int
        get() = channelCount * outputBytesPerSample
}

internal object PacAudioTrackFormat {
    fun resolve(
        sampleRateHz: Int,
        channelCount: Int,
        encodingCode: Int,
        androidApi: Int
    ): PacAudioTrackConfig {
        require(sampleRateHz in 8_000..384_000) {
            "PAC output sample rate is outside the supported range."
        }
        require(channelCount == 1 || channelCount == 2 || channelCount == 6 || channelCount == 8) {
            "PAC AudioTrack supports mono, stereo, 5.1 and 7.1 output only."
        }
        val (encoding, bytesPerSample, requiresFloatConversion) = when (encodingCode) {
            2 -> Triple(AudioFormat.ENCODING_PCM_16BIT, 2, false)
            3 -> if (androidApi >= 31) {
                Triple(AudioFormat.ENCODING_PCM_24BIT_PACKED, 3, false)
            } else {
                Triple(AudioFormat.ENCODING_PCM_FLOAT, 3, true)
            }
            4 -> if (androidApi >= 31) {
                Triple(AudioFormat.ENCODING_PCM_32BIT, 4, false)
            } else {
                Triple(AudioFormat.ENCODING_PCM_FLOAT, 4, true)
            }
            else -> throw IllegalArgumentException("PAC does not support PCM encoding code $encodingCode.")
        }
        return PacAudioTrackConfig(
            sampleRateHz = sampleRateHz,
            channelCount = channelCount,
            channelMask = when (channelCount) {
                1 -> AudioFormat.CHANNEL_OUT_MONO
                2 -> AudioFormat.CHANNEL_OUT_STEREO
                6 -> AudioFormat.CHANNEL_OUT_5POINT1
                8 -> AudioFormat.CHANNEL_OUT_7POINT1_SURROUND
                else -> error("Unsupported PAC channel layout.")
            },
            encoding = encoding,
            bytesPerSample = bytesPerSample,
            sourceEncodingCode = encodingCode,
            requiresFloatConversion = requiresFloatConversion,
        )
    }
}
