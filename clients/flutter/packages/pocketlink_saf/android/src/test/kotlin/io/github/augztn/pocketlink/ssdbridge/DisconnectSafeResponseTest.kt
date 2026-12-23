package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.OutputStream
import java.net.SocketException
import java.util.concurrent.atomic.AtomicInteger

class DisconnectSafeResponseTest {
    @Test
    fun peerDisconnectStopsWritesAndRunsAbortOnce() {
        val aborts = AtomicInteger()
        val target = object : OutputStream() {
            override fun write(value: Int) {
                throw SocketException("Broken pipe")
            }
        }
        val output = DisconnectAwareOutputStream(target) { aborts.incrementAndGet() }

        output.write(1)
        output.write(byteArrayOf(1, 2, 3))
        output.flush()

        assertTrue(output.peerDisconnected)
        assertEquals(1, aborts.get())
    }

    @Test
    fun wrappedConnectionResetIsTreatedAsPeerDisconnect() {
        val aborts = AtomicInteger()
        val target = object : OutputStream() {
            override fun write(value: Int) {
                throw IOException("write failed", SocketException("Connection reset by peer"))
            }
        }
        val output = DisconnectAwareOutputStream(target) { aborts.incrementAndGet() }

        output.write(1)

        assertTrue(output.peerDisconnected)
        assertEquals(1, aborts.get())
    }

    @Test
    fun unrelatedIoFailureIsNotSuppressed() {
        val target = object : OutputStream() {
            override fun write(value: Int) {
                throw IOException("disk-backed response source failed")
            }
        }
        val output = DisconnectAwareOutputStream(target) {}

        try {
            output.write(1)
            throw AssertionError("Expected IOException")
        } catch (error: IOException) {
            assertEquals("disk-backed response source failed", error.message)
        }
        assertFalse(output.peerDisconnected)
    }

    @Test
    fun abortableSourceClosesOnlyOnceAndStopsReads() {
        val closes = AtomicInteger()
        val source = object : ByteArrayInputStream(byteArrayOf(1, 2, 3)) {
            override fun close() {
                closes.incrementAndGet()
                super.close()
            }
        }
        val wrapped = CloseOnceInputStream(source)

        wrapped.abort()
        wrapped.close()

        assertEquals(1, closes.get())
        assertEquals(-1, wrapped.read())
        assertEquals(0, wrapped.available())
    }

    @Test
    fun disconnectClassifierDoesNotTreatGenericIoAsPeerCancellation() {
        assertTrue(DisconnectAwareOutputStream.isPeerDisconnect(SocketException("reset")))
        assertTrue(DisconnectAwareOutputStream.isPeerDisconnect(IOException("Broken pipe")))
        assertFalse(DisconnectAwareOutputStream.isPeerDisconnect(IOException("permission denied")))
    }
}
