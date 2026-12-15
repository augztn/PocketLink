package io.github.augztn.pocketlink.ssdbridge

/**
 * Bounded in-memory lockout for repeated invalid credentials from one peer.
 * Attempts are reserved before password verification so concurrent requests
 * cannot all pass the threshold check. Only peer addresses are retained.
 */
internal class PeerAuthRateLimiter(
    private val nowMillis: () -> Long = System::currentTimeMillis,
    private val maxFailures: Int = DEFAULT_MAX_FAILURES,
    private val cooldownMillis: Long = DEFAULT_COOLDOWN_MILLIS,
    private val maxPeers: Int = DEFAULT_MAX_PEERS
) {
    private data class State(
        var failures: Int = 0,
        var inFlight: Int = 0,
        var blockedUntil: Long = 0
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
        val state = peers[key] ?: State()
        if (state.blockedUntil > now) return false
        if (state.blockedUntil != 0L) {
            state.blockedUntil = 0
            state.failures = 0
        }
        if (state.failures + state.inFlight >= maxFailures) {
            peers[key] = state
            return false
        }
        state.inFlight += 1
        peers[key] = state
        trim()
        return true
    }

    @Synchronized
    fun isBlocked(peer: String): Boolean {
        val state = peers[normalizePeer(peer)] ?: return false
        val now = nowMillis()
        if (state.blockedUntil != 0L && state.blockedUntil <= now) {
            state.blockedUntil = 0
            state.failures = 0
        }
        return state.blockedUntil > now ||
            state.failures + state.inFlight >= maxFailures
    }

    @Synchronized
    fun remainingCooldownMillis(peer: String): Long {
        val state = peers[normalizePeer(peer)] ?: return 0
        val now = nowMillis()
        if (state.blockedUntil > now) return state.blockedUntil - now
        if (state.blockedUntil != 0L) return 0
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
        val state = peers[key] ?: State()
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
        if (state.failures >= maxFailures) {
            state.failures = 0
            state.blockedUntil = now + cooldownMillis
        }
        peers[key] = state
        trim()
    }

    @Synchronized
    fun recordSuccess(peer: String) {
        peers.remove(normalizePeer(peer))
    }

    private fun normalizePeer(peer: String): String =
        peer.trim().takeIf { it.isNotEmpty() && it.length <= 128 } ?: "unknown"

    private fun trim() {
        while (peers.size > maxPeers) {
            val oldest = peers.keys.firstOrNull() ?: break
            peers.remove(oldest)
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
