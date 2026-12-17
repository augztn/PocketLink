package io.github.augztn.pocketlink.ssdbridge

/** Monotonic process-relative time for in-memory deadlines. Never persist these values. */
internal object MonotonicClock {
    fun nowMillis(): Long = System.nanoTime() / 1_000_000L
}
