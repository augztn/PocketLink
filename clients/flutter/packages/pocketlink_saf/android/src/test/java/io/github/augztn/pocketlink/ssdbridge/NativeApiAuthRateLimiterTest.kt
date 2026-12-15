package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeApiAuthRateLimiterTest {
    @Test
    fun blocksOnlyThePeerThatExceedsTheFailureThreshold() {
        val limiter = PeerAuthRateLimiter(maxFailures = 2, cooldownMillis = 10_000)

        limiter.recordFailure("100.64.0.2")
        assertFalse(limiter.isBlocked("100.64.0.2"))
        limiter.recordFailure("100.64.0.2")

        assertTrue(limiter.isBlocked("100.64.0.2"))
        assertFalse(limiter.isBlocked("100.64.0.3"))
        assertEquals(10_000L, limiter.remainingCooldownMillis("100.64.0.2"))
    }

    @Test
    fun successfulPasswordAuthenticationClearsPeerFailures() {
        val limiter = PeerAuthRateLimiter(maxFailures = 2)

        limiter.recordFailure("127.0.0.1")
        limiter.recordSuccess("127.0.0.1")
        limiter.recordFailure("127.0.0.1")

        assertFalse(limiter.isBlocked("127.0.0.1"))
    }

    @Test
    fun expiredLockoutAllowsNewAttempts() {
        var now = 1_000L
        val limiter = PeerAuthRateLimiter(
            nowMillis = { now },
            maxFailures = 1,
            cooldownMillis = 5_000
        )

        limiter.recordFailure("127.0.0.1")
        assertTrue(limiter.isBlocked("127.0.0.1"))
        now += 5_001

        assertFalse(limiter.isBlocked("127.0.0.1"))
        limiter.recordFailure("127.0.0.1")
        assertTrue(limiter.isBlocked("127.0.0.1"))
    }
}
