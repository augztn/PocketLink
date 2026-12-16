package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger

class UploadAdmissionGateTest {
    @Test
    fun rejectsBeyondConfiguredCapacityAndReopensAfterRelease() {
        val gate = UploadAdmissionGate(maxConcurrentUploads = 2)

        assertTrue(gate.tryAcquire())
        assertTrue(gate.tryAcquire())
        assertFalse(gate.tryAcquire())

        gate.release()

        assertTrue(gate.tryAcquire())
        gate.release()
        gate.release()
    }

    @Test
    fun concurrentCallersNeverExceedCapacity() {
        val capacity = 2
        val gate = UploadAdmissionGate(capacity)
        val ready = CountDownLatch(24)
        val start = CountDownLatch(1)
        val acquired = AtomicInteger()

        val threads = List(24) {
            Thread {
                ready.countDown()
                start.await()
                if (gate.tryAcquire()) acquired.incrementAndGet()
            }.apply { start() }
        }

        ready.await()
        start.countDown()
        threads.forEach { it.join() }

        assertTrue(acquired.get() in 1..capacity)
        repeat(acquired.get()) { gate.release() }
    }
}
