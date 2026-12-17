package io.github.augztn.pocketlink.ssdbridge

/**
 * Bounded in-memory lockout for repeated invalid credentials from one peer.
 * Attempts are reserved before password verification so concurrent requests
 * cannot all pass the threshold check. Active lockouts and in-flight attempts
 * are never evicted to make room for a new peer.
 */
internal class PeerAuthRateLimiter(
    private val nowMillis: () -> Long = MonotonicClock::nowMillis,
    private val maxFailures: Int = DEFAULT_MAX_FAILURES,
    private val cooldownMillis: Long = DEFAULT_COOLDOWN_MILLIS,
    private val maxPeers: Int = DEFAULT_MAX_PEERS
) {
    private data class State(
        var failures: Int = 0,
        var inFlight: Int = 0,
        var blockedUntil: Long = 0,
        var lastFailureAt: Long = 0
    )

    private val peers = LinkedHashMap<String, State>()

    init {
        require(maxFailures in 1..100)
        require(cooldownMillis in 1..MAX_COOLDOWN_MILLIS)
        require(maxPeers in 1..4096)
    }

    /** The caller must finish a successful reservation with recordFailure or recordSuccess. */
    @Synchronized
    fun tryBeginAttempt(peer: String): Boolean {
        val key = normalizePeer(peer)
        val now = nowMillis()
        pruneExpired(now)
        val existing = peers[key]
        if (existing == null && peers.size >= maxPeers) return false
        val state = existing ?: State()
        if (state.blockedUntil > now) return false
        if (state.blockedUntil != 0L) {
            state.blockedUntil = 0
            state.failures = 0
            state.lastFailureAt = 0
        }
        if (state.failures > 0 && now - state.lastFailureAt >= cooldownMillis) {
            state.failures = 0
            state.lastFailureAt = 0
        }
        if (state.failures + state.inFlight >= maxFailures) {
            peers[key] = state
            return false
        }
        state.inFlight += 1
        peers[key] = state
        return true
    }

    @Synchronized
    fun isBlocked(peer: String): Boolean {
        val now = nowMillis()
        pruneExpired(now)
        val state = peers[normalizePeer(peer)] ?: return false
        return state.blockedUntil > now ||
            state.failures + state.inFlight >= maxFailures
    }

    @Synchronized
    fun remainingCooldownMillis(peer: String): Long {
        val now = nowMillis()
        pruneExpired(now)
        val state = peers[normalizePeer(peer)] ?: return if (peers.size >= maxPeers) {
            PENDING_RETRY_AFTER_MILLIS
        } else {
            0
        }
        if (state.blockedUntil > now) return state.blockedUntil - now
        return if (state.failures + state.inFlight >= maxFailures) {
            PENDING_RETRY_AFTER_MILLIS
        } else {
            0
        }
    }

    @Synchronized
    fun recordFailure(peer: String) {
        val key = normalizePeer(peer)
        val now = nowMillis()
        pruneExpired(now)
        val state = peers[key] ?: if (peers.size < maxPeers) State() else return
        if (state.inFlight > 0) state.inFlight -= 1
        if (state.blockedUntil > now) {
            peers[key] = state
            return
        }
        if (state.blockedUntil != 0L) {
            state.blockedUntil = 0
            state.failures = 0
        }
        state.failures += 1
        state.lastFailureAt = now
        if (state.failures >= maxFailures) {
            state.failures = 0
            state.blockedUntil = now + cooldownMillis
            state.lastFailureAt = 0
        }
        peers[key] = state
    }

    @Synchronized
    fun recordSuccess(peer: String) {
        val key = normalizePeer(peer)
        val state = peers[key] ?: return

        // A successful request clears prior failures, but must release only its
        // own reservation. Other concurrent verifications still consume budget.
        if (state.inFlight > 0) state.inFlight -= 1
        state.failures = 0
        state.blockedUntil = 0
        state.lastFailureAt = 0

        if (state.inFlight == 0) {
            peers.remove(key)
        } else {
            peers[key] = state
        }
    }

    private fun normalizePeer(peer: String): String =
        peer.trim().takeIf { it.isNotEmpty() && it.length <= 128 } ?: "unknown"

    /**
     * Expire stale failure history and completed lockouts. Never evict an active
     * lockout or a peer with a password verification currently in flight.
     */
    private fun pruneExpired(now: Long) {
        val iterator = peers.entries.iterator()
        while (iterator.hasNext()) {
            val state = iterator.next().value
            if (state.inFlight != 0) continue
            val lockoutExpired = state.blockedUntil != 0L && state.blockedUntil <= now
            val failuresExpired = state.blockedUntil == 0L &&
                state.failures > 0 &&
                now - state.lastFailureAt >= cooldownMillis
            if (lockoutExpired || failuresExpired) iterator.remove()
        }
    }

    companion object {
        const val DEFAULT_MAX_FAILURES = 5
        const val DEFAULT_COOLDOWN_MILLIS = 15 * 60 * 1000L
        const val MAX_COOLDOWN_MILLIS = 60 * 60 * 1000L
        const val DEFAULT_MAX_PEERS = 256
        const val PENDING_RETRY_AFTER_MILLIS = 1_000L
    }
}

/** Keeps the MCP endpoint's existing internal type name while sharing the peer limiter. */
internal typealias McpAuthRateLimiter = PeerAuthRateLimiter
