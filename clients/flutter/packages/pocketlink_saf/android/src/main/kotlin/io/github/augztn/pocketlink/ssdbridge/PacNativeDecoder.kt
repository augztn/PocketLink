package io.github.augztn.pocketlink.ssdbridge

import java.io.Closeable
import java.nio.ByteBuffer

/**
 * JNI access to the PAC Rust decoder. Native code writes PCM directly into a
 * direct buffer; the caller owns that buffer and passes it to AudioTrack.
 *
 * Initial source adapter: readable local filesystem paths. SAF descriptors
 * and authenticated network sources require separate native source adapters.
 */
internal class PacNativeDecoder(path: String) : PacPlaybackDecoder {
    private val bridge = PacNativeBridge()
    private var handle: Long = bridge.nativeOpen(path)

    override val sampleRateHz: Int
        get() = withHandle { bridge.nativeSampleRate(it) }

    override val channelCount: Int
        get() = withHandle { bridge.nativeChannelCount(it) }

    override val encodingCode: Int
        get() = withHandle { bridge.nativeEncoding(it) }

    val durationFrames: Long
        get() = withHandle { bridge.nativeDurationFrames(it) }

    val hasKnownDuration: Boolean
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
}

private class PacNativeBridge {
    companion object {
        init {
            System.loadLibrary("pocketlink_audio_core")
        }
    }

    external fun nativeOpen(path: String): Long
    external fun nativeSampleRate(handle: Long): Int
    external fun nativeChannelCount(handle: Long): Int
    external fun nativeEncoding(handle: Long): Int
    external fun nativeDurationFrames(handle: Long): Long
    external fun nativeHasKnownDuration(handle: Long): Boolean
    external fun nativeRead(handle: Long, buffer: ByteBuffer, maxBytes: Int): Int
    external fun nativeSeek(handle: Long, frame: Long): Boolean
    external fun nativeClose(handle: Long)
}
