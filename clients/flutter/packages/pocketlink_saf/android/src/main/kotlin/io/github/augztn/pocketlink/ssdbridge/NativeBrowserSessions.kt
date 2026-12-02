package io.github.augztn.pocketlink.ssdbridge

import android.util.Base64
import java.security.SecureRandom

/**
 * Short-lived, revocable same-origin browser sessions.
 *
 * The opaque identifier is delivered only as an HttpOnly cookie so native
 * media elements can issue authenticated Range requests without credentials
 * in URLs or JavaScript-readable storage.
 */
internal class NativeBrowserSessions(
    private val nowMillis: () -> Long = System::currentTimeMillis,
    private val random: SecureRandom = SecureRandom(),
    private val lifetimeMillis: Long = DEFAULT_LIFETIME_MILLIS
) {
    private val sessions = mutableMapOf<String, Long>()

    @Synchronized
    fun create(): String {
        purgeExpired()
        val bytes = ByteArray(TOKEN_BYTES).also(random::nextBytes)
        val token = Base64.encodeToString(
            bytes,
            Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING
        )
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
    }
}
