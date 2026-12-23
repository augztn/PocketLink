package io.github.augztn.pocketlink.ssdbridge

import android.content.res.AssetFileDescriptor
import android.os.ParcelFileDescriptor
import java.io.Closeable
import java.nio.ByteBuffer

/**
 * JNI access to the PAC Rust decoder. Native code writes PCM directly into a
 * direct buffer; the caller owns that buffer and passes it to AudioTrack.
 *
 * Sources may be local paths or seekable Android file descriptors. Descriptor
 * ownership transfers to PAC after detachFd(); AssetFileDescriptor ranges are
 * preserved and cannot read bytes outside their declared slice.
 */
internal class PacNativeDecoder private constructor(
    private val bridge: PacNativeBridge,
    initialHandle: Long,
    override val isDopCarrier: Boolean,
) : PacPlaybackDecoder {
    private var handle: Long = initialHandle.also {
        check(it != 0L) { "PAC could not open the selected audio source." }
    }

    constructor(path: String) : this(PacNativeBridge(), path, false)

    internal constructor(path: String, dop: Boolean) : this(PacNativeBridge(), path, dop)

    private constructor(bridge: PacNativeBridge, path: String, dop: Boolean) :
        this(bridge, if (dop) bridge.nativeOpenDop(path) else bridge.nativeOpen(path), dop)

    private constructor(
        bridge: PacNativeBridge,
        fd: Int,
        offset: Long,
        length: Long,
        dop: Boolean,
    ) : this(
        bridge,
        if (dop) bridge.nativeOpenDopFd(fd, offset, length)
        else bridge.nativeOpenFd(fd, offset, length),
        dop
    )

    // Source-rate frames remain the seek coordinate system.
    override val sampleRateHz: Int
        get() = withHandle { bridge.nativeSampleRate(it) }

    override val channelCount: Int
        get() = withHandle { bridge.nativeChannelCount(it) }

    override val encodingCode: Int
        get() = withHandle { bridge.nativeEncoding(it) }

    override val outputSampleRateHz: Int
        get() = withHandle { bridge.nativeOutputSampleRate(it) }

    override val outputChannelCount: Int
        get() = withHandle { bridge.nativeOutputChannelCount(it) }

    override val outputEncodingCode: Int
        get() = withHandle { bridge.nativeOutputEncoding(it) }

    override val durationFrames: Long
        get() = withHandle { bridge.nativeDurationFrames(it) }

    override val hasKnownDuration: Boolean
        get() = withHandle { bridge.nativeHasKnownDuration(it) }

    @Synchronized
    override fun readInto(buffer: ByteBuffer): Int {
        check(buffer.isDirect) { "PAC requires a direct PCM buffer." }
        val activeHandle = requireOpenHandle()
        buffer.clear()
        val bytesRead = bridge.nativeRead(activeHandle, buffer, buffer.remaining())
        check(bytesRead >= 0) { "PAC returned an invalid PCM block length." }
        buffer.position(0)
        buffer.limit(bytesRead)
        return bytesRead
    }

    @Synchronized
    override fun setDspPreset(preset: Int) {
        require(preset in 0..3) { "PAC DSP preset must be between 0 and 3." }
        check(bridge.nativeSetDspPreset(requireOpenHandle(), preset)) {
            "PAC could not apply the requested DSP preset."
        }
    }

    @Synchronized
    override fun setDspSettings(
        gainsDb: List<Double>,
        crossfeedMix: Double,
        stereoWidth: Double,
    ) {
        val spatialGain = (1.0 + crossfeedMix * 0.5) * maxOf(1.0, stereoWidth)
        val requiredHeadroom = gainsDb.filter { it > 0.0 }.sum() +
            20.0 * kotlin.math.log10(spatialGain)
        require(gainsDb.size == 10 && gainsDb.all { it.isFinite() && it in -12.0..12.0 } &&
            crossfeedMix.isFinite() && crossfeedMix in 0.0..1.0 &&
            stereoWidth.isFinite() && stereoWidth in 0.0..1.6 &&
            requiredHeadroom.isFinite() && requiredHeadroom <= 18.0) {
            "PAC DSP requires 10 finite EQ gains between -12 and +12 dB, at most 18 dB combined EQ/spatial headroom, crossfeed from 0 to 1, and stereo width from 0 to 1.6."
        }
        val encoded = (gainsDb + crossfeedMix + stereoWidth).joinToString(",") { it.toString() }
        check(bridge.nativeSetDspSettings(requireOpenHandle(), encoded)) {
            "PAC could not apply the custom EQ settings."
        }
    }

    @Synchronized
    override fun seekToFrame(frame: Long) {
        require(frame >= 0) { "PAC seek position must be non-negative." }
        check(bridge.nativeSeek(requireOpenHandle(), frame)) {
            "PAC could not seek to the requested audio frame."
        }
    }

    @Synchronized
    override fun close() {
        val activeHandle = handle
        if (activeHandle == 0L) return
        handle = 0L
        bridge.nativeClose(activeHandle)
    }

    @Synchronized
    private fun requireOpenHandle(): Long {
        check(handle != 0L) { "PAC decoder is closed." }
        return handle
    }

    private inline fun <T> withHandle(operation: (Long) -> T): T =
        synchronized(this) { operation(requireOpenHandle()) }

    companion object {
        /**
         * Detaches the descriptor and transfers its ownership to native PAC.
         * Pass AssetFileDescriptor.startOffset/length to preserve provider slices.
         */
        fun fromAssetFileDescriptor(
            source: AssetFileDescriptor,
            dop: Boolean = false,
        ): PacNativeDecoder {
            val offset = source.startOffset
            val length = source.length
            val fd = source.parcelFileDescriptor.detachFd()
            runCatching { source.close() }
            return PacNativeDecoder(PacNativeBridge(), fd, offset, length, dop)
        }

        /** Takes ownership of [source] and uses the entire seekable descriptor. */
        fun fromParcelFileDescriptor(
            source: ParcelFileDescriptor,
            dop: Boolean = false,
        ): PacNativeDecoder {
            val fd = source.detachFd()
            return PacNativeDecoder(PacNativeBridge(), fd, 0L, -1L, dop)
        }
    }
}

private class PacNativeBridge {
    companion object {
        init {
            System.loadLibrary("pocketlink_audio_core")
        }
    }

    external fun nativeOpen(path: String): Long
    external fun nativeOpenDop(path: String): Long
    external fun nativeOpenFd(fd: Int, offset: Long, length: Long): Long
    external fun nativeOpenDopFd(fd: Int, offset: Long, length: Long): Long
    external fun nativeSampleRate(handle: Long): Int
    external fun nativeChannelCount(handle: Long): Int
    external fun nativeEncoding(handle: Long): Int
    external fun nativeOutputSampleRate(handle: Long): Int
    external fun nativeOutputChannelCount(handle: Long): Int
    external fun nativeOutputEncoding(handle: Long): Int
    external fun nativeDurationFrames(handle: Long): Long
    external fun nativeHasKnownDuration(handle: Long): Boolean
    external fun nativeRead(handle: Long, buffer: ByteBuffer, maxBytes: Int): Int
    external fun nativeSeek(handle: Long, frame: Long): Boolean
    external fun nativeSetDspPreset(handle: Long, preset: Int): Boolean
    external fun nativeSetDspSettings(handle: Long, settings: String): Boolean
    external fun nativeClose(handle: Long)
}
