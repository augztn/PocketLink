package io.github.augztn.pocketlink.ssdbridge

/**
 * Temporarily backs off a Player API client after consecutive unusable responses.
 * A later attempt is always allowed after the cooldown expires.
 */
internal class ResolverClientCooldown(
    private val failureThreshold: Int = 2,
    private val cooldownMs: Long = 30_000L,
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L }
) {
    init {
        require(failureThreshold > 0) { "failureThreshold must be positive." }
        require(cooldownMs > 0L) { "cooldownMs must be positive." }
    }

    private data class State(
        var consecutiveFailures: Int = 0,
        var retryAfterMs: Long = 0L
    )

    private val states = mutableMapOf<String, State>()

    @Synchronized
    fun shouldSkip(clientId: String): Boolean {
        val state = states[clientId] ?: return false
        if (state.retryAfterMs == 0L) return false
        if (nowMs() < state.retryAfterMs) return true
        state.retryAfterMs = 0L
        state.consecutiveFailures = 0
        return false
    }

    @Synchronized
    fun recordFailure(clientId: String) {
        val state = states.getOrPut(clientId) { State() }
        state.consecutiveFailures += 1
        if (state.consecutiveFailures >= failureThreshold) {
            state.retryAfterMs = nowMs() + cooldownMs
        }
    }

    @Synchronized
    fun recordSuccess(clientId: String) {
        states.remove(clientId)
    }
}
