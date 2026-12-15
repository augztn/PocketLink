package io.github.augztn.pocketlink.ssdbridge

/**
 * Bounded in-memory lockout for repeated invalid credentials from one peer.
 * Only peer addresses are retained; credentials and tokens are never stored.
 */
internal class PeerAuthRateLimiter(
    private val nowMillis: () -> Long = System::currentTimeMillis,
    private val maxFailures: Int = DEFAULT_MAX_FAILURES,
    private val cooldownMillis: Long = DEFAULT_COOLDOWN_MILLIS,
    private val maxPeers: Int = DEFAULT_MAX_PEERS
) {
    private data class State(var failures: Int, var blockedUntil: Long)

    private val peers = LinkedHashMap<String, State>()

    init {
        require(maxFailures in 1..100)
        require(cooldownMillis in 1..MAX_COOLDOWN_MILLIS)
        require(maxPeers in 1..4096)
    }

    @Synchronized
    fun isBlocked(peer: String): Boolean {
        val key = normalizePeer(peer)
        val state = peers[key] ?: return false
        // A zero deadline represents accumulated failures, not an expired lockout.
        if (state.blockedUntil == 0L) return false
        if (state.blockedUntil <= nowMillis()) {
            peers.remove(key)
            return false
        }
        return true
    }

    @Synchronized
    fun remainingCooldownMillis(peer: String): Long {
        val state = peers[normalizePeer(peer)] ?: return 0
        if (state.blockedUntil == 0L) return 0
        return (state.blockedUntil - nowMillis()).coerceAtLeast(0)
    }

    @Synchronized
    fun recordFailure(peer: String) {
        val key = normalizePeer(peer)
        val now = nowMillis()
        val state = peers[key]
        if (state != null && state.blockedUntil > now) return
        val failures = (state?.failures ?: 0) + 1
        if (failures >= maxFailures) {
            peers[key] = State(0, now + cooldownMillis)
        } else {
            peers[key] = State(failures, 0)
        }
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
    }
}

/** Keeps the MCP endpoint's existing internal type name while sharing the peer limiter. */
internal typealias McpAuthRateLimiter = PeerAuthRateLimiter
