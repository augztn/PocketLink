package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ResolverClientCooldownTest {
    @Test
    fun backsOffAfterConsecutiveFailuresAndRetriesAfterExpiry() {
        var now = 1_000L
        val cooldown = ResolverClientCooldown(
            failureThreshold = 2,
            cooldownMs = 30_000L,
            nowMs = { now }
        )

        assertFalse(cooldown.shouldSkip("ANDROID_VR"))
        cooldown.recordFailure("ANDROID_VR")
        assertFalse(cooldown.shouldSkip("ANDROID_VR"))
        cooldown.recordFailure("ANDROID_VR")
        assertTrue(cooldown.shouldSkip("ANDROID_VR"))

        now += 29_999L
        assertTrue(cooldown.shouldSkip("ANDROID_VR"))
        now += 1L
        assertFalse(cooldown.shouldSkip("ANDROID_VR"))
    }

    @Test
    fun successfulResponseClearsFailureHistory() {
        val cooldown = ResolverClientCooldown(failureThreshold = 2)
        cooldown.recordFailure("IOS")
        cooldown.recordSuccess("IOS")
        cooldown.recordFailure("IOS")
        assertFalse(cooldown.shouldSkip("IOS"))
    }

    @Test
    fun cooldownsAreIsolatedPerClient() {
        val cooldown = ResolverClientCooldown(failureThreshold = 1)
        cooldown.recordFailure("ANDROID_VR")
        assertTrue(cooldown.shouldSkip("ANDROID_VR"))
        assertFalse(cooldown.shouldSkip("IOS"))
    }
}
