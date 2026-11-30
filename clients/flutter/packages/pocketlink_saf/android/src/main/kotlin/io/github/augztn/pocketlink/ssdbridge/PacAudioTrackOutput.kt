package io.github.augztn.pocketlink.ssdbridge

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicLong

/**
 * Android PCM output boundary for PAC.
 *
 * PAC's current Symphonia adapter emits signed 32-bit little-endian PCM.
 * AudioTrack PCM_32BIT is available from API 31; older devices must continue
 * using the existing MPV fallback until PAC has a tested conversion policy.
 */
internal class PacAudioTrackOutput : PacPlaybackOutput {
    @Volatile
    private var audioTrack: AudioTrack? = null

    @Volatile
    private var playing = false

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

        val frameBytes = config.channelCount * 4
        val minimumAligned = ((minimumBytes + frameBytes - 1) / frameBytes) * frameBytes
        val latencyBufferBytes = config.sampleRateHz / 10 * frameBytes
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
        val frameBytes = (track.channelCount.coerceAtLeast(1)) * 4
        require(pcm.remaining() % frameBytes == 0) {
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
    val encoding: Int
)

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
        require(encodingCode == 4) {
            "PAC AudioTrack currently expects signed 32-bit PCM from the native decoder."
        }
        check(androidApi >= 31) {
            "PAC 32-bit PCM output requires Android 12 or newer; use the MPV fallback."
        }
        return PacAudioTrackConfig(
            sampleRateHz = sampleRateHz,
            channelCount = channelCount,
            channelMask = if (channelCount == 1) {
                AudioFormat.CHANNEL_OUT_MONO
            } else {
                AudioFormat.CHANNEL_OUT_STEREO
            },
            encoding = AudioFormat.ENCODING_PCM_32BIT
        )
    }
}
