package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test

class McpAuthRateLimiterTest {
    @Test fun blocksAfterFiveFailuresAndExpiresAfterCooldown() {
        var now = 1_000L
        val limiter = McpAuthRateLimiter(
            nowMillis = { now },
            maxFailures = 5,
            cooldownMillis = 10_000,
            maxPeers = 4
        )
        repeat(4) { limiter.recordFailure("127.0.0.1") }
        assertFalse(limiter.isBlocked("127.0.0.1"))
        limiter.recordFailure("127.0.0.1")
        assertTrue(limiter.isBlocked("127.0.0.1"))
        assertEquals(10_000L, limiter.remainingCooldownMillis("127.0.0.1"))
        now += 10_001
        assertFalse(limiter.isBlocked("127.0.0.1"))
    }

    @Test fun successfulAuthenticationClearsFailureCount() {
        val limiter = McpAuthRateLimiter(maxFailures = 2)
        limiter.recordFailure("peer")
        limiter.recordSuccess("peer")
        limiter.recordFailure("peer")
        assertFalse(limiter.isBlocked("peer"))
    }

    @Test fun peerTableRejectsNewPeersWithoutEvictingActiveLockouts() {
        val limiter = McpAuthRateLimiter(maxFailures = 1, maxPeers = 2)
        assertTrue(limiter.tryBeginAttempt("one"))
        limiter.recordFailure("one")
        assertTrue(limiter.tryBeginAttempt("two"))
        limiter.recordFailure("two")

        assertTrue(limiter.isBlocked("one"))
        assertTrue(limiter.isBlocked("two"))
        assertFalse(limiter.tryBeginAttempt("three"))
        assertEquals(
            PeerAuthRateLimiter.PENDING_RETRY_AFTER_MILLIS,
            limiter.remainingCooldownMillis("three")
        )
        assertTrue(limiter.isBlocked("one"))
        assertTrue(limiter.isBlocked("two"))
    }
}
