package io.github.augztn.pocketlink.ssdbridge

import java.security.SecureRandom
import java.util.Base64

/**
 * Short-lived, revocable same-origin browser sessions.
 *
 * The opaque identifier is delivered only as an HttpOnly cookie so native
 * media elements can issue authenticated Range requests without credentials
 * in URLs or JavaScript-readable storage.
 */
internal class NativeBrowserSessions(
    private val nowMillis: () -> Long = MonotonicClock::nowMillis,
    private val random: SecureRandom = SecureRandom(),
    private val lifetimeMillis: Long = DEFAULT_LIFETIME_MILLIS,
    private val maxSessions: Int = DEFAULT_MAX_SESSIONS
) {
    private val sessions = LinkedHashMap<String, Long>()

    init {
        require(lifetimeMillis > 0)
        require(maxSessions in 1..MAX_SESSIONS)
    }

    @Synchronized
    fun create(): String {
        purgeExpired()
        val bytes = ByteArray(TOKEN_BYTES).also(random::nextBytes)
        val token = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        while (sessions.size >= maxSessions) {
            sessions.keys.firstOrNull()?.let(sessions::remove) ?: break
        }
        sessions[token] = nowMillis() + lifetimeMillis
        return token
    }

    @Synchronized
    fun isValid(cookieHeader: String?): Boolean {
        val token = tokenFromCookie(cookieHeader) ?: return false
        val expiresAt = sessions[token] ?: return false
        if (expiresAt <= nowMillis()) {
            sessions.remove(token)
            return false
        }
        return true
    }

    @Synchronized
    fun revoke(cookieHeader: String?) {
        tokenFromCookie(cookieHeader)?.let(sessions::remove)
    }

    private fun tokenFromCookie(cookieHeader: String?): String? {
        if (cookieHeader.isNullOrBlank()) return null
        return cookieHeader.split(';').asSequence()
            .map { it.trim() }
            .firstOrNull { it.startsWith("$COOKIE_NAME=") }
            ?.substringAfter('=', "")
            ?.takeIf { it.isNotBlank() && it.length <= MAX_TOKEN_LENGTH }
    }

    private fun purgeExpired() {
        val now = nowMillis()
        sessions.entries.removeAll { it.value <= now }
    }

    companion object {
        const val COOKIE_NAME = "PocketLinkSession"
        const val COOKIE_MAX_AGE_SECONDS = 43_200
        private const val DEFAULT_LIFETIME_MILLIS = COOKIE_MAX_AGE_SECONDS * 1000L
        private const val TOKEN_BYTES = 32
        private const val MAX_TOKEN_LENGTH = 128
        const val DEFAULT_MAX_SESSIONS = 256
        private const val MAX_SESSIONS = 4096
    }
}


/**
 * Browser Fetch Metadata policy shared by the native HTTP entry point and tests.
 * Native PocketLink clients do not send Sec-Fetch-Site and remain unaffected.
 */
internal object NativeBrowserRequestPolicy {
    fun isUntrustedBrowserRequest(headers: Map<String, String>): Boolean {
        val origin = headers.entries.firstOrNull { it.key.equals("origin", ignoreCase = true) }
            ?.value?.trim()
        if (origin.equals("null", ignoreCase = true)) return true

        return headers.entries.firstOrNull { it.key.equals("sec-fetch-site", ignoreCase = true) }
            ?.value?.trim()?.lowercase()?.let { it == "cross-site" || it == "same-site" } == true
    }
}
