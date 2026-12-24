package io.github.augztn.pocketlink.ssdbridge

import java.util.concurrent.atomic.AtomicBoolean

/** Small admission gate for operations that must never queue concurrently. */
internal class SingleFlightGate {
    private val active = AtomicBoolean(false)

    fun tryAcquire(): Boolean = active.compareAndSet(false, true)

    fun release() {
        active.set(false)
    }
}
