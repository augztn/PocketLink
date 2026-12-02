package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HostStartupRetryPolicyTest {
    @Test
    fun usesBoundedExponentialBackoff() {
        assertEquals(2_000L, HostStartupRetryPolicy.delayForRetry(1))
        assertEquals(4_000L, HostStartupRetryPolicy.delayForRetry(2))
        assertEquals(8_000L, HostStartupRetryPolicy.delayForRetry(3))
        assertNull(HostStartupRetryPolicy.delayForRetry(0))
        assertNull(HostStartupRetryPolicy.delayForRetry(4))
    }
}
