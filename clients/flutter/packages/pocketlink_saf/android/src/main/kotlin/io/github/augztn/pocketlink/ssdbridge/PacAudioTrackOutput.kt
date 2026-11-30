package io.github.augztn.pocketlink.ssdbridge

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicLong

/**
 * Android PCM output boundary for PAC.
 *
 * The backend preserves the decoder's signed little-endian S16, packed S24 or
 * S32 output. Packed S24 and S32 require Android 12 (API 31) or newer.
 */
internal class PacAudioTrackOutput : PacPlaybackOutput {
    @Volatile
    private var audioTrack: AudioTrack? = null

    @Volatile
    private var playing = false

    @Volatile
    private var activeFrameBytes = 0

    private val generation = AtomicLong(0)

    @Synchronized
    override fun prepare(sampleRateHz: Int, channelCount: Int, encodingCode: Int) {
        stop()
        val config = PacAudioTrackFormat.resolve(
            sampleRateHz = sampleRateHz,
            channelCount = channelCount,
            encodingCode = encodingCode,
            androidApi = Build.VERSION.SDK_INT
        )
        val minimumBytes = AudioTrack.getMinBufferSize(
            config.sampleRateHz,
            config.channelMask,
            config.encoding
        )
        check(minimumBytes > 0) {
            "Android AudioTrack rejected the PAC PCM output format ($minimumBytes)."
        }

        val outputFrameBytes = config.bytesPerFrame
        val minimumAligned = ((minimumBytes + outputFrameBytes - 1) / outputFrameBytes) * outputFrameBytes
        val latencyBufferBytes = config.sampleRateHz / 10 * outputFrameBytes
        val bufferBytes = maxOf(minimumAligned * 2, latencyBufferBytes)

        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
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
        audioTrack = track
        activeFrameBytes = outputFrameBytes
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
        val outputFrameBytes = activeFrameBytes
        check(outputFrameBytes > 0) { "PAC AudioTrack has no active PCM frame format." }
        require(pcm.remaining() % outputFrameBytes == 0) {
            "PAC PCM block is not aligned to complete output frames."
        }

        val token = generation.get()
        val initialBytes = pcm.remaining()
        while (pcm.hasRemaining()) {
            if (generation.get() != token || audioTrack !== track || !playing) {
                throw InterruptedException("PAC AudioTrack write was cancelled by an output state change.")
            }
            val written = track.write(pcm, pcm.remaining(), AudioTrack.WRITE_NON_BLOCKING)
            when {
                written < 0 -> error("PAC AudioTrack write failed with status $written.")
                written == 0 -> Thread.sleep(2)
            }
        }
        return initialBytes
    }

    @Synchronized
    fun flush() {
        val track = audioTrack ?: return
        playing = false
        generation.incrementAndGet()
        track.pause()
        track.flush()
    }

    @Synchronized
    override fun stop() {
        playing = false
        generation.incrementAndGet()
        val track = audioTrack
        audioTrack = null
        activeFrameBytes = 0
        if (track != null) {
            runCatching { track.pause() }
            runCatching { track.flush() }
            runCatching { track.stop() }
            track.release()
        }
    }

    override fun close() = stop()
}

internal data class PacAudioTrackConfig(
    val sampleRateHz: Int,
    val channelCount: Int,
    val channelMask: Int,
    val encoding: Int,
    val bytesPerSample: Int
) {
    val bytesPerFrame: Int
        get() = channelCount * bytesPerSample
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
        require(channelCount == 1 || channelCount == 2) {
            "PAC AudioTrack currently supports mono and stereo output only."
        }
        val (encoding, bytesPerSample, minimumApi, encodingName) = when (encodingCode) {
            2 -> Quadruple(AudioFormat.ENCODING_PCM_16BIT, 2, 1, "16-bit PCM")
            3 -> Quadruple(AudioFormat.ENCODING_PCM_24BIT_PACKED, 3, 31, "packed 24-bit PCM")
            4 -> Quadruple(AudioFormat.ENCODING_PCM_32BIT, 4, 31, "32-bit PCM")
            else -> throw IllegalArgumentException("PAC does not support PCM encoding code $encodingCode.")
        }
        check(androidApi >= minimumApi) {
            "PAC $encodingName output requires Android API $minimumApi or newer."
        }
        return PacAudioTrackConfig(
            sampleRateHz = sampleRateHz,
            channelCount = channelCount,
            channelMask = if (channelCount == 1) {
                AudioFormat.CHANNEL_OUT_MONO
            } else {
                AudioFormat.CHANNEL_OUT_STEREO
            },
            encoding = encoding,
            bytesPerSample = bytesPerSample
        )
    }
}
