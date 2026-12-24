package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger

class SingleFlightGateTest {
    @Test
    fun rejectsOverlappingWorkAndAllowsNextAfterRelease() {
        val gate = SingleFlightGate()

        assertTrue(gate.tryAcquire())
        assertFalse(gate.tryAcquire())

        gate.release()

        assertTrue(gate.tryAcquire())
        gate.release()
    }

    @Test
    fun concurrentCallersCanAcquireOnlyOneSlot() {
        val gate = SingleFlightGate()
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

        assertEquals(1, acquired.get())
        gate.release()
    }
}
