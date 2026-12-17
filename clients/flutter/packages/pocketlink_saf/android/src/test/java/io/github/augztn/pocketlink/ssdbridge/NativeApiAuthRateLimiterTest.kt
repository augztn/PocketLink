package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class NativeApiAuthRateLimiterTest {
    @Test
    fun blocksOnlyThePeerThatExceedsTheFailureThreshold() {
        val limiter = PeerAuthRateLimiter(maxFailures = 2, cooldownMillis = 10_000)

        assertTrue(limiter.tryBeginAttempt("100.64.0.2"))
        limiter.recordFailure("100.64.0.2")
        assertFalse(limiter.isBlocked("100.64.0.2"))
        assertTrue(limiter.tryBeginAttempt("100.64.0.2"))
        limiter.recordFailure("100.64.0.2")

        assertTrue(limiter.isBlocked("100.64.0.2"))
        assertFalse(limiter.isBlocked("100.64.0.3"))
        assertEquals(10_000L, limiter.remainingCooldownMillis("100.64.0.2"))
    }

    @Test
    fun successfulPasswordAuthenticationClearsPeerFailures() {
        val limiter = PeerAuthRateLimiter(maxFailures = 2)

        assertTrue(limiter.tryBeginAttempt("127.0.0.1"))
        limiter.recordFailure("127.0.0.1")
        assertTrue(limiter.tryBeginAttempt("127.0.0.1"))
        limiter.recordSuccess("127.0.0.1")

        assertFalse(limiter.isBlocked("127.0.0.1"))
        assertTrue(limiter.tryBeginAttempt("127.0.0.1"))
        limiter.recordSuccess("127.0.0.1")
    }

    @Test
    fun expiredLockoutAllowsNewAttempts() {
        var now = 1_000L
        val limiter = PeerAuthRateLimiter(
            nowMillis = { now },
            maxFailures = 1,
            cooldownMillis = 5_000
        )

        assertTrue(limiter.tryBeginAttempt("127.0.0.1"))
        limiter.recordFailure("127.0.0.1")
        assertTrue(limiter.isBlocked("127.0.0.1"))
        now += 5_001

        assertFalse(limiter.isBlocked("127.0.0.1"))
        assertTrue(limiter.tryBeginAttempt("127.0.0.1"))
        limiter.recordFailure("127.0.0.1")
        assertTrue(limiter.isBlocked("127.0.0.1"))
    }

    @Test
    fun pendingReservationUsesShortRetryHintAndSuccessReleasesPeer() {
        val limiter = PeerAuthRateLimiter(maxFailures = 1)

        assertTrue(limiter.tryBeginAttempt("100.64.0.10"))
        assertTrue(limiter.isBlocked("100.64.0.10"))
        assertEquals(
            PeerAuthRateLimiter.PENDING_RETRY_AFTER_MILLIS,
            limiter.remainingCooldownMillis("100.64.0.10")
        )

        limiter.recordSuccess("100.64.0.10")
        assertFalse(limiter.isBlocked("100.64.0.10"))
    }

    @Test
    fun concurrentAttemptsCannotReserveMoreThanTheFailureBudget() {
        val maxFailures = 5
        val workers = 24
        val limiter = PeerAuthRateLimiter(maxFailures = maxFailures)
        val ready = CountDownLatch(workers)
        val start = CountDownLatch(1)
        val finished = CountDownLatch(workers)
        val accepted = AtomicInteger()

        repeat(workers) {
            Thread {
                ready.countDown()
                start.await()
                if (limiter.tryBeginAttempt("100.64.0.9")) accepted.incrementAndGet()
                finished.countDown()
            }.start()
        }

        assertTrue(ready.await(5, TimeUnit.SECONDS))
        start.countDown()
        assertTrue(finished.await(5, TimeUnit.SECONDS))
        assertEquals(maxFailures, accepted.get())
        assertTrue(limiter.isBlocked("100.64.0.9"))

        repeat(maxFailures) { limiter.recordFailure("100.64.0.9") }
        assertTrue(limiter.isBlocked("100.64.0.9"))
    }

    @Test
    fun successfulAuthenticationReleasesOnlyItsOwnConcurrentReservation() {
        val limiter = PeerAuthRateLimiter(maxFailures = 2)

        assertTrue(limiter.tryBeginAttempt("peer"))
        assertTrue(limiter.tryBeginAttempt("peer"))

        // One of the two password checks succeeds. The other is still running.
        limiter.recordSuccess("peer")

        assertTrue(limiter.tryBeginAttempt("peer"))
        assertFalse(limiter.tryBeginAttempt("peer"))

        // Both remaining reservations can still report their outcomes.
        limiter.recordFailure("peer")
        assertTrue(limiter.tryBeginAttempt("peer"))
        limiter.recordFailure("peer")
        assertTrue(limiter.isBlocked("peer"))
    }

    @Test
    fun capacitySaturationDoesNotEvictAnActiveLockout() {
        val limiter = PeerAuthRateLimiter(maxFailures = 1, cooldownMillis = 10_000, maxPeers = 2)

        assertTrue(limiter.tryBeginAttempt("peer-a"))
        limiter.recordFailure("peer-a")
        assertTrue(limiter.isBlocked("peer-a"))

        assertTrue(limiter.tryBeginAttempt("peer-b"))
        limiter.recordFailure("peer-b")
        assertTrue(limiter.isBlocked("peer-b"))

        assertFalse(limiter.tryBeginAttempt("peer-c"))
        assertEquals(
            PeerAuthRateLimiter.PENDING_RETRY_AFTER_MILLIS,
            limiter.remainingCooldownMillis("peer-c")
        )
        assertTrue(limiter.isBlocked("peer-a"))
        assertTrue(limiter.isBlocked("peer-b"))
    }

    @Test
    fun staleFailureHistoryIsReclaimedWithoutEvictingActiveLockouts() {
        var now = 1_000L
        val limiter = PeerAuthRateLimiter(
            nowMillis = { now },
            maxFailures = 3,
            cooldownMillis = 5_000,
            maxPeers = 1
        )

        assertTrue(limiter.tryBeginAttempt("peer-a"))
        limiter.recordFailure("peer-a")
        assertFalse(limiter.tryBeginAttempt("peer-b"))

        now += 5_001
        assertTrue(limiter.tryBeginAttempt("peer-b"))
        limiter.recordSuccess("peer-b")
    }

    @Test
    fun inFlightReservationsAreNotEvictedWhenCapacityIsReached() {
        val limiter = PeerAuthRateLimiter(maxFailures = 2, maxPeers = 1)

        assertTrue(limiter.tryBeginAttempt("peer-a"))
        assertFalse(limiter.tryBeginAttempt("peer-b"))
        limiter.recordSuccess("peer-a")

        assertTrue(limiter.tryBeginAttempt("peer-b"))
        limiter.recordSuccess("peer-b")
    }
}
