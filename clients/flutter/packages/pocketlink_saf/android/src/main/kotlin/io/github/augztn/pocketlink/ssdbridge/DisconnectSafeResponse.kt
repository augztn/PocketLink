package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.SocketException
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Streams a response while treating a peer-closed socket as normal cancellation.
 * Other I/O failures still propagate so genuine server-side faults are not hidden.
 */
internal class DisconnectSafeResponse private constructor(
    status: NanoHTTPD.Response.IStatus,
    mimeType: String?,
    private val stream: CloseOnceInputStream?,
    contentLength: Long
) : NanoHTTPD.Response(
    status,
    mimeType,
    stream,
    contentLength
) {
    @Volatile private var peerDisconnected = false

    public override fun send(outputStream: OutputStream) {
        val guarded = DisconnectAwareOutputStream(outputStream) {
            peerDisconnected = true
            closeConnection(true)
            setKeepAlive(false)
            stream?.close()
        }
        try {
            super.send(guarded)
        } finally {
            if (guarded.peerDisconnected) {
                peerDisconnected = true
                closeConnection(true)
                setKeepAlive(false)
            }
            // NanoHTTPD logs and swallows body-read IOExceptions before reaching its
            // normal close path, so release the source on every response exit.
            stream?.close()
        }
    }

    override fun isCloseConnection(): Boolean = peerDisconnected || super.isCloseConnection()

    companion object {
        fun fixedLength(
            status: NanoHTTPD.Response.IStatus,
            mimeType: String?,
            source: InputStream?,
            contentLength: Long
        ): DisconnectSafeResponse =
            DisconnectSafeResponse(status, mimeType, source?.let(::CloseOnceInputStream), contentLength)

        fun fixedLength(
            status: NanoHTTPD.Response.IStatus,
            mimeType: String?,
            text: String
        ): DisconnectSafeResponse {
            val bytes = text.toByteArray(Charsets.UTF_8)
            return fixedLength(status, mimeType, ByteArrayInputStream(bytes), bytes.size.toLong())
        }

        fun headOnly(
            status: NanoHTTPD.Response.IStatus,
            mimeType: String?,
            contentLength: Long
        ): DisconnectSafeResponse =
            DisconnectSafeResponse(status, mimeType, null, 0L).apply {
                addHeader("Content-Length", contentLength.coerceAtLeast(0L).toString())
            }

        fun chunked(
            status: NanoHTTPD.Response.IStatus,
            mimeType: String?,
            source: InputStream?
        ): DisconnectSafeResponse =
            DisconnectSafeResponse(status, mimeType, source?.let(::CloseOnceInputStream), -1L)
    }
}

internal class CloseOnceInputStream(
    private val source: InputStream
) : InputStream() {
    private val closed = AtomicBoolean(false)

    fun abort() = close()

    override fun read(): Int {
        if (closed.get()) return -1
        return try {
            source.read()
        } catch (error: IOException) {
            if (closed.get()) -1 else throw error
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (closed.get()) return -1
        return try {
            source.read(buffer, offset, length)
        } catch (error: IOException) {
            if (closed.get()) -1 else throw error
        }
    }

    override fun available(): Int =
        if (closed.get()) 0 else runCatching { source.available() }.getOrDefault(0)

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            runCatching { source.close() }
        }
    }
}

internal class DisconnectAwareOutputStream(
    private val target: OutputStream,
    private val onPeerDisconnect: () -> Unit
) : OutputStream() {
    @Volatile var peerDisconnected: Boolean = false
        private set

    override fun write(value: Int) {
        if (peerDisconnected) return
        try {
            target.write(value)
        } catch (error: IOException) {
            handle(error)
        }
    }

    override fun write(buffer: ByteArray, offset: Int, length: Int) {
        if (peerDisconnected) return
        try {
            target.write(buffer, offset, length)
        } catch (error: IOException) {
            handle(error)
        }
    }

    override fun flush() {
        if (peerDisconnected) return
        try {
            target.flush()
        } catch (error: IOException) {
            handle(error)
        }
    }

    override fun close() {
        runCatching { target.close() }
    }

    private fun handle(error: IOException) {
        if (!isPeerDisconnect(error)) throw error
        if (!peerDisconnected) {
            peerDisconnected = true
            onPeerDisconnect()
        }
    }

    companion object {
        internal fun isPeerDisconnect(error: Throwable?): Boolean {
            var current = error
            while (current != null) {
                if (current is SocketException) return true
                val message = current.message?.lowercase(Locale.ROOT).orEmpty()
                if (
                    message.contains("broken pipe") ||
                    message.contains("connection reset") ||
                    message.contains("socket closed") ||
                    message.contains("epipe") ||
                    message.contains("econnreset") ||
                    message.contains("connection abort")
                ) return true
                current = current.cause
            }
            return false
        }
    }
}
