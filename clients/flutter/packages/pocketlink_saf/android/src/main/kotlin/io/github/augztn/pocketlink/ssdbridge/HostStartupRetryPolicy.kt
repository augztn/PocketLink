package io.github.augztn.pocketlink.ssdbridge

/**
 * Bounded exponential backoff for transient host-listener startup failures.
 * Retry numbers are one-based; invalid or exhausted attempts return null.
 */
internal object HostStartupRetryPolicy {
    const val MAX_RETRIES = 3
    private const val INITIAL_DELAY_MS = 2_000L

    fun delayForRetry(retryNumber: Int): Long? {
        if (retryNumber !in 1..MAX_RETRIES) return null
        return INITIAL_DELAY_MS shl (retryNumber - 1)
    }
}
