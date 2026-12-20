package io.github.augztn.pocketlink.ssdbridge

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import java.nio.ByteBuffer

/**
 * PocketLink Audio Core (PAC) PCM output foundation.
 *
 * Developed by Augztn.
 *
 * PCM contract shared by PAC decoders and output backends.
 *
 * Samples are signed little-endian interleaved PCM. This class deliberately
 * describes the PCM presented to Android, not the format ultimately delivered
 * by the hardware or a USB DAC.
 */
data class PacPcmFormat(
    val sampleRateHz: Int,
    val channelCount: Int,
    val encoding: Encoding,
) {
    enum class Encoding(val bytesPerSample: Int) {
        PCM_S16_LE(2),
        PCM_S24_LE_PACKED(3),
        PCM_S32_LE(4),
    }

    init {
        require(sampleRateHz in 8_000..384_000) { "Unsupported PCM sample rate." }
        require(channelCount in setOf(1, 2, 6, 8)) { "Unsupported PCM channel layout." }
    }

    val bytesPerFrame: Int
        get() = Math.multiplyExact(encoding.bytesPerSample, channelCount)

    fun validateBuffer(buffer: ByteBuffer) {
        require(buffer.remaining() % bytesPerFrame == 0) {
            "PCM buffer must contain complete interleaved frames."
        }
    }

    internal fun androidEncoding(): Int = when (encoding) {
        Encoding.PCM_S16_LE -> AudioFormat.ENCODING_PCM_16BIT
        Encoding.PCM_S24_LE_PACKED -> {
            check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                "Packed 24-bit PCM requires Android 12 (API 31) or later for AudioTrack."
            }
            AudioFormat.ENCODING_PCM_24BIT_PACKED
        }
        Encoding.PCM_S32_LE -> {
            check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                "32-bit integer PCM requires Android 12 (API 31) or later for AudioTrack."
            }
            AudioFormat.ENCODING_PCM_32BIT
        }
    }

    internal fun androidChannelMask(): Int = when (channelCount) {
        1 -> AudioFormat.CHANNEL_OUT_MONO
        2 -> AudioFormat.CHANNEL_OUT_STEREO
        6 -> AudioFormat.CHANNEL_OUT_5POINT1
        8 -> AudioFormat.CHANNEL_OUT_7POINT1_SURROUND
        else -> error("Unsupported PCM channel layout.")
    }
}

enum class PacAudioEngineState {
    STOPPED,
    READY,
    PLAYING,
    PAUSED,
}

/**
 * Native PCM output boundary for PAC. Decoder and transport implementations
 * feed complete PCM frames directly to this interface; Flutter never carries
 * PCM buffers over a platform channel.
 */
interface PacPcmOutputBackend {
    val backendName: String
    val activeFormat: PacPcmFormat?

    fun start(format: PacPcmFormat)
    fun write(buffer: ByteBuffer)
    fun play()
    fun pause()
    fun flush()
    fun stop()
}

/**
 * Android-managed AudioTrack output. This is not direct USB/UAC output and
 * does not prove the post-HAL DAC format. Direct USB will implement the same
 * backend contract with its own USB host/isochronous transport.
 */
class PacAndroidAudioTrackBackend : PacPcmOutputBackend {
    override val backendName: String = "android-audiotrack"

    @Volatile
    private var track: AudioTrack? = null

    @Volatile
    override var activeFormat: PacPcmFormat? = null
        private set

    @Synchronized
    override fun start(format: PacPcmFormat) {
        stop()
        val encoding = format.androidEncoding()
        val channelMask = format.androidChannelMask()
        val minimumBytes = AudioTrack.getMinBufferSize(
            format.sampleRateHz,
            channelMask,
            encoding,
        )
        check(minimumBytes > 0) {
            "Android AudioTrack does not support the requested PCM format."
        }
        val alignedMinimum = ((minimumBytes + format.bytesPerFrame - 1) /
            format.bytesPerFrame) * format.bytesPerFrame
        val bufferBytes = maxOf(alignedMinimum, format.bytesPerFrame * 256)
        val audioFormat = AudioFormat.Builder()
            .setSampleRate(format.sampleRateHz)
            .setChannelMask(channelMask)
            .setEncoding(encoding)
            .build()
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val created = AudioTrack.Builder()
            .setAudioAttributes(attributes)
            .setAudioFormat(audioFormat)
            .setBufferSizeInBytes(bufferBytes)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        check(created.state == AudioTrack.STATE_INITIALIZED) {
            created.release()
            "Android could not initialize the requested AudioTrack."
        }
        track = created
        activeFormat = format
    }

    @Synchronized
    override fun write(buffer: ByteBuffer) {
        val current = checkNotNull(track) { "PAC output has not been started." }
        val format = checkNotNull(activeFormat)
        require(buffer.isDirect) { "PAC PCM output requires a direct ByteBuffer." }
        format.validateBuffer(buffer)
        while (buffer.hasRemaining()) {
            val written = current.write(
                buffer,
                buffer.remaining(),
                AudioTrack.WRITE_BLOCKING,
            )
            check(written > 0) {
                "AudioTrack PCM write failed (status $written)."
            }
            check(written % format.bytesPerFrame == 0) {
                "AudioTrack returned a partial PCM frame."
            }
        }
    }

    @Synchronized
    override fun play() {
        checkNotNull(track) { "PAC output has not been started." }.play()
    }

    @Synchronized
    override fun pause() {
        track?.pause()
    }

    @Synchronized
    override fun flush() {
        track?.let {
            it.pause()
            it.flush()
        }
    }

    @Synchronized
    override fun stop() {
        val previous = track
        track = null
        activeFormat = null
        if (previous != null) {
            try {
                if (previous.state == AudioTrack.STATE_INITIALIZED) {
                    previous.pause()
                    previous.flush()
                    previous.stop()
                }
            } catch (_: IllegalStateException) {
                // Release is still required when the platform has already stopped the track.
            } finally {
                previous.release()
            }
        }
    }
}

/**
 * Small stateful owner for a PAC PCM sink. Higher layers own decoding,
 * queueing and source resolution; this class owns output lifecycle only.
 */
class PacAudioCore(
    private val output: PacPcmOutputBackend,
) {
    var state: PacAudioEngineState = PacAudioEngineState.STOPPED
        private set

    val activeFormat: PacPcmFormat?
        get() = output.activeFormat

    val backendName: String
        get() = output.backendName

    @Synchronized
    fun prepare(format: PacPcmFormat) {
        state = PacAudioEngineState.STOPPED
        try {
            output.start(format)
            state = PacAudioEngineState.READY
        } catch (failure: Exception) {
            recordFailure("prepare", failure, format)
            // A backend may fail after partially acquiring its output resources.
            // Always return it to a known stopped state before propagating failure.
            try {
                output.stop()
            } catch (cleanupFailure: Exception) {
                failure.addSuppressed(cleanupFailure)
            }
            throw failure
        }
    }

    @Synchronized
    fun writePcm(buffer: ByteBuffer) {
        check(state == PacAudioEngineState.READY ||
            state == PacAudioEngineState.PLAYING) {
            "PAC must be prepared before PCM is written."
        }
        checkNotNull(activeFormat).validateBuffer(buffer)
        try {
            output.write(buffer)
        } catch (failure: Exception) {
            failClosed("write", failure)
            throw failure
        }
    }

    @Synchronized
    fun play() {
        check(state == PacAudioEngineState.READY ||
            state == PacAudioEngineState.PAUSED) {
            "PAC is not ready to play."
        }
        try {
            output.play()
            state = PacAudioEngineState.PLAYING
        } catch (failure: Exception) {
            failClosed("play", failure)
            throw failure
        }
    }

    @Synchronized
    fun pause() {
        if (state != PacAudioEngineState.PLAYING) return
        try {
            output.pause()
            state = PacAudioEngineState.PAUSED
        } catch (failure: Exception) {
            failClosed("pause", failure)
            throw failure
        }
    }

    @Synchronized
    fun flush() {
        if (state == PacAudioEngineState.STOPPED) return
        try {
            output.flush()
            state = PacAudioEngineState.READY
        } catch (failure: Exception) {
            failClosed("flush", failure)
            throw failure
        }
    }

    /**
     * An output error makes the current session unusable. Release backend
     * resources and invalidate state before propagating the original failure
     * to the owner, which can activate its fallback engine.
     */
    private fun failClosed(stage: String, failure: Exception) {
        recordFailure(stage, failure, activeFormat)
        try {
            output.stop()
        } catch (cleanupFailure: Exception) {
            failure.addSuppressed(cleanupFailure)
        } finally {
            state = PacAudioEngineState.STOPPED
        }
    }

    @Synchronized
    fun stop() {
        // Invalidate the logical session even when the platform backend reports
        // a teardown error. Callers must never observe PLAYING after stop fails.
        try {
            output.stop()
        } catch (failure: Exception) {
            recordFailure("stop", failure, activeFormat)
            throw failure
        } finally {
            state = PacAudioEngineState.STOPPED
        }
    }

    private fun recordFailure(stage: String, failure: Exception, format: PacPcmFormat?) {
        NativeDiagnostics.record(
            level = "ERROR",
            category = "audio",
            component = "pac_engine",
            message = "PAC output operation failed; session invalidated",
            fields = mapOf(
                "stage" to stage,
                "backend" to backendName,
                "sample_rate_hz" to format?.sampleRateHz,
                "channel_count" to format?.channelCount,
                "encoding" to format?.encoding?.name,
            ),
            error = failure,
        )
    }
}
